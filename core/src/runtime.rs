//! Tokio actor managing the `librespot` Session, Player, Spirc receiver and
//! event forwarding.
//!
//! All commands from Swift are processed here on the dedicated 2-thread Tokio
//! runtime. Network connection setup is spawned as a child task so the actor
//! stays responsive to `Disconnect`/`Shutdown` and further commands.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use librespot_connect::{ConnectConfig, LoadRequest, LoadRequestOptions, Spirc};
use librespot_core::authentication::Credentials;
use librespot_core::cache::Cache;
use librespot_core::config::DeviceType;
use librespot_core::{Session, SessionConfig, SpotifyUri};
use librespot_metadata::audio::{AudioItem, UniqueFields};
use librespot_playback::config::{Bitrate, PlayerConfig, VolumeCtrl};
use librespot_playback::mixer::softmixer::SoftMixer;
use librespot_playback::mixer::{Mixer, MixerConfig};
use librespot_playback::player::{Player, PlayerEvent, PlayerEventChannel};
use tokio::sync::{mpsc, oneshot, watch};
use tokio::task::JoinHandle;
use tokio::time::timeout;

use crate::commands::EngineCommand;
use crate::coreaudio_sink::CoreAudioSink;
use crate::events::{Emitter, OutEvent};
use crate::ffi_types::{
    PicoSpotConnectionState, PicoSpotPlaybackState, PicoSpotRepeatMode, PicoSpotResult,
};

const SESSION_CLEANUP_TIMEOUT: Duration = Duration::from_millis(300);
const TASK_JOIN_TIMEOUT: Duration = Duration::from_millis(120);

#[derive(Debug, Clone)]
pub struct EngineConfig {
    pub device_name: String,
    pub cache_dir: Option<String>,
    pub initial_volume: u16,
}

pub struct ConnectOutcome {
    pub generation: u64,
    pub result: Result<ConnectedSession, String>,
}

/// Session produced by the background connect task, before the actor starts
/// its event-forwarding task.
pub struct ConnectedSession {
    pub generation: u64,
    pub device_id: String,
    pub spirc: Spirc,
    pub session: Session,
    pub player: Arc<Player>,
    pub events: PlayerEventChannel,
    pub spirc_task: JoinHandle<()>,
}

/// Session owned by the actor once connected.
struct ActiveSession {
    spirc: Spirc,
    session: Session,
    _player: Arc<Player>,
    event_shutdown: Option<watch::Sender<bool>>,
    event_task: Option<JoinHandle<()>>,
    spirc_task: JoinHandle<()>,
}

pub struct ActorHandles {
    pub cmd_rx: mpsc::Receiver<EngineCommand>,
    pub shutdown_rx: oneshot::Receiver<()>,
    pub connect_rx: mpsc::Receiver<ConnectOutcome>,
    pub spirc_end_rx: mpsc::UnboundedReceiver<u64>,
    pub ack_tx: std::sync::mpsc::Sender<()>,
}

pub async fn run_actor(
    config: EngineConfig,
    emitter: Arc<Emitter>,
    connected: Arc<AtomicBool>,
    mut handles: ActorHandles,
    connect_tx: mpsc::Sender<ConnectOutcome>,
    spirc_end_tx: mpsc::UnboundedSender<u64>,
) {
    let mut active: Option<ActiveSession> = None;
    let mut connect_task: Option<JoinHandle<()>> = None;
    let mut generation: u64 = 0;

    loop {
        tokio::select! {
            biased;
            _ = &mut handles.shutdown_rx => {
                break;
            }
            Some(outcome) = handles.connect_rx.recv() => {
                if outcome.generation != generation {
                    // Stale result from a cancelled connect attempt: tidy it up.
                    if let Ok(session) = outcome.result {
                        cleanup_connected(session).await;
                    }
                    continue;
                }
                match outcome.result {
                    Ok(session) => {
                        let device_id = session.device_id.clone();
                        active = Some(activate_session(
                            session,
                            emitter.clone(),
                            spirc_end_tx.clone(),
                        ));
                        connected.store(true, Ordering::Release);
                        emit_connection(
                            &emitter,
                            PicoSpotConnectionState::Connected,
                            Some(device_id),
                        );
                        emit_volume(&emitter, config.initial_volume);
                    }
                    Err(message) => {
                        connected.store(false, Ordering::Release);
                        emitter.emit(OutEvent::error(
                            PicoSpotResult::ErrNotConnected as i32,
                            message,
                        ));
                        emit_connection(
                            &emitter,
                            PicoSpotConnectionState::Disconnected,
                            None,
                        );
                    }
                }
            }
            Some(ended_generation) = handles.spirc_end_rx.recv() => {
                if ended_generation == generation {
                    if let Some(session) = active.take() {
                        cleanup_active(session).await;
                        connected.store(false, Ordering::Release);
                        emit_connection(&emitter, PicoSpotConnectionState::Disconnected, None);
                    }
                }
            }
            cmd = handles.cmd_rx.recv() => {
                match cmd {
                    Some(EngineCommand::Connect(token)) => {
                        // Tear down any existing session and pending attempt.
                        abort_connect_task(&mut connect_task).await;
                        if let Some(session) = active.take() {
                            cleanup_active(session).await;
                        }
                        generation = generation.wrapping_add(1);
                        connected.store(false, Ordering::Release);
                        emit_connection(&emitter, PicoSpotConnectionState::Connecting, None);

                        let cfg = config.clone();
                        let gen = generation;
                        let tx = connect_tx.clone();
                        let end_tx = spirc_end_tx.clone();
                        connect_task = Some(tokio::spawn(async move {
                            let result = build_session(cfg, token, gen, end_tx).await;
                            let _ = tx.send(ConnectOutcome {
                                generation: gen,
                                result,
                            }).await;
                        }));
                    }
                    Some(EngineCommand::Disconnect) => {
                        abort_connect_task(&mut connect_task).await;
                        if let Some(session) = active.take() {
                            cleanup_active(session).await;
                        }
                        generation = generation.wrapping_add(1);
                        connected.store(false, Ordering::Release);
                        emit_connection(&emitter, PicoSpotConnectionState::Disconnected, None);
                    }
                    Some(EngineCommand::PlayUri(uri)) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.activate() {
                                log::warn!("spirc.activate() before load failed: {err}");
                            }
                            match SpotifyUri::from_uri(&uri) {
                                Ok(SpotifyUri::Track { .. }) => {
                                    let request = LoadRequest::from_tracks(
                                        vec![uri],
                                        LoadRequestOptions {
                                            start_playing: true,
                                            ..Default::default()
                                        },
                                    );
                                    if let Err(err) = session.spirc.load(request) {
                                        emit_control_error(&emitter, err);
                                    }
                                }
                                Ok(_) => {
                                    let request = LoadRequest::from_context_uri(
                                        uri,
                                        LoadRequestOptions {
                                            start_playing: true,
                                            ..Default::default()
                                        },
                                    );
                                    if let Err(err) = session.spirc.load(request) {
                                        emit_control_error(&emitter, err);
                                    }
                                }
                                Err(err) => {
                                    emitter.emit(OutEvent::error(
                                        PicoSpotResult::ErrInvalidArg as i32,
                                        format!("Invalid Spotify URI: {err}"),
                                    ));
                                }
                            }
                        }
                    }
                    Some(EngineCommand::Play) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.play() {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    Some(EngineCommand::Pause) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.pause() {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    Some(EngineCommand::PlayPause) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.play_pause() {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    Some(EngineCommand::Next) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.next() {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    Some(EngineCommand::Previous) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.prev() {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    Some(EngineCommand::Seek(position_ms)) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.set_position_ms(position_ms) {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    Some(EngineCommand::SetVolume(volume)) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.set_volume(volume) {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    Some(EngineCommand::SetShuffle(enabled)) => {
                        if let Some(session) = active.as_ref() {
                            if let Err(err) = session.spirc.shuffle(enabled) {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    Some(EngineCommand::SetRepeat(mode)) => {
                        if let Some(session) = active.as_ref() {
                            let result = match mode {
                                PicoSpotRepeatMode::Off => {
                                    let a = session.spirc.repeat_track(false);
                                    let b = session.spirc.repeat(false);
                                    a.and(b)
                                }
                                PicoSpotRepeatMode::Context => {
                                    let a = session.spirc.repeat_track(false);
                                    let b = session.spirc.repeat(true);
                                    a.and(b)
                                }
                                PicoSpotRepeatMode::Track => {
                                    let a = session.spirc.repeat(false);
                                    let b = session.spirc.repeat_track(true);
                                    a.and(b)
                                }
                            };
                            if let Err(err) = result {
                                emit_control_error(&emitter, err);
                            }
                        }
                    }
                    None => break,
                }
            }
        }
    }

    // Stop all session work before acknowledging shutdown so no callbacks can
    // fire after `picospot_destroy` returns.
    abort_connect_task(&mut connect_task).await;
    if let Some(session) = active.take() {
        cleanup_active(session).await;
    }
    connected.store(false, Ordering::Release);
    let _ = handles.ack_tx.send(());
}

async fn abort_connect_task(connect_task: &mut Option<JoinHandle<()>>) {
    if let Some(task) = connect_task.take() {
        task.abort();
        let _ = timeout(TASK_JOIN_TIMEOUT, task).await;
    }
}

fn activate_session(
    session: ConnectedSession,
    emitter: Arc<Emitter>,
    spirc_end_tx: mpsc::UnboundedSender<u64>,
) -> ActiveSession {
    let (shutdown_tx, mut shutdown_rx) = watch::channel(false);
    let mut events = session.events;
    let generation = session.generation;
    let end_tx = spirc_end_tx;

    let event_task = tokio::spawn(async move {
        let mut state = TrackState::default();
        loop {
            tokio::select! {
                changed = shutdown_rx.changed() => {
                    if changed.is_err() || *shutdown_rx.borrow() {
                        break;
                    }
                }
                event = events.recv() => {
                    match event {
                        Some(PlayerEvent::SessionDisconnected { .. }) => {
                            // Let the actor tear down the active session and
                            // clear the connected flag before Swift reconnects.
                            let _ = end_tx.send(generation);
                        }
                        Some(event) => handle_player_event(event, &emitter, &mut state),
                        None => break,
                    }
                }
            }
        }
    });

    ActiveSession {
        spirc: session.spirc,
        session: session.session,
        _player: session.player,
        event_shutdown: Some(shutdown_tx),
        event_task: Some(event_task),
        spirc_task: session.spirc_task,
    }
}

async fn cleanup_active(session: ActiveSession) {
    if let Some(tx) = session.event_shutdown {
        let _ = tx.send(true);
    }
    if let Some(mut task) = session.event_task {
        if timeout(TASK_JOIN_TIMEOUT, &mut task).await.is_err() {
            task.abort();
            let _ = task.await;
        }
    }

    let _ = session.spirc.shutdown();
    session.session.shutdown();

    let mut task = session.spirc_task;
    if timeout(SESSION_CLEANUP_TIMEOUT, &mut task).await.is_err() {
        task.abort();
        let _ = timeout(Duration::from_millis(50), task).await;
    }
}

async fn cleanup_connected(session: ConnectedSession) {
    let _ = session.spirc.shutdown();
    session.session.shutdown();
    let mut task = session.spirc_task;
    if timeout(SESSION_CLEANUP_TIMEOUT, &mut task).await.is_err() {
        task.abort();
        let _ = timeout(Duration::from_millis(50), task).await;
    }
    let _ = session.generation;
}

async fn build_session(
    config: EngineConfig,
    token: String,
    generation: u64,
    spirc_end_tx: mpsc::UnboundedSender<u64>,
) -> Result<ConnectedSession, String> {
    let session_config = SessionConfig::default();
    let cache = match config.cache_dir.as_deref() {
        Some(dir) if !dir.is_empty() => {
            // Never persist reusable credentials on disk; token auth credentials
            // stay in Keychain. Bound any audio cache to 10 MB.
            Cache::new(None, Some(dir), Some(dir), Some(10 * 1024 * 1024))
                .map(Some)
                .map_err(|e| format!("Failed to open cache dir: {e}"))?
        }
        _ => None,
    };

    let session = Session::new(session_config, cache);
    let credentials = Credentials::with_access_token(token);

    let mixer_config = MixerConfig {
        volume_ctrl: VolumeCtrl::Log(35.0),
        ..Default::default()
    };
    let mixer: Arc<dyn Mixer> = Arc::new(
        SoftMixer::open(mixer_config).map_err(|e| format!("Mixer init failed: {e}"))?,
    );

    let player_config = PlayerConfig {
        bitrate: Bitrate::Bitrate320,
        normalisation: true,
        gapless: true,
        ditherer: None,
        position_update_interval: None,
        ..Default::default()
    };

    let player = Player::new(
        player_config,
        session.clone(),
        mixer.get_soft_volume(),
        move || Box::new(CoreAudioSink::new()),
    );

    // Subscribe before Spirc so no early player events are missed; Spirc adds
    // its own subscriber internally.
    let events = player.get_player_event_channel();

    let connect_config = ConnectConfig {
        name: config.device_name.clone(),
        device_type: DeviceType::Computer,
        initial_volume: config.initial_volume,
        ..Default::default()
    };

    let (spirc, spirc_future) = Spirc::new(
        connect_config,
        session.clone(),
        credentials,
        player.clone(),
        mixer,
    )
    .await
    .map_err(|e| format!("Spotify Connect session failed: {e}"))?;

    let device_id = session.device_id().to_string();

    let spirc_task = tokio::spawn(async move {
        spirc_future.await;
        let _ = spirc_end_tx.send(generation);
    });

    Ok(ConnectedSession {
        generation,
        device_id,
        spirc,
        session,
        player,
        events,
        spirc_task,
    })
}

fn emit_connection(emitter: &Emitter, state: PicoSpotConnectionState, device_id: Option<String>) {
    emitter.emit(OutEvent::connection(state, device_id));
}

fn emit_volume(emitter: &Emitter, volume: u16) {
    emitter.emit(OutEvent::volume(volume));
}

fn emit_control_error(emitter: &Emitter, err: librespot_core::Error) {
    emitter.emit(OutEvent::error(
        PicoSpotResult::ErrInternal as i32,
        format!("Playback command failed: {err}"),
    ));
}

#[derive(Default)]
struct TrackState {
    duration_ms: u32,
    shuffle: bool,
    repeat_mode: PicoSpotRepeatMode,
}

fn handle_player_event(event: PlayerEvent, emitter: &Emitter, state: &mut TrackState) {
    match event {
        PlayerEvent::TrackChanged { audio_item } => {
            let (uri, title, artist, album, artwork_url, duration_ms) =
                extract_track_metadata(&audio_item);
            state.duration_ms = duration_ms;
            emitter.emit(OutEvent::track(
                uri,
                title,
                artist,
                album,
                artwork_url,
                duration_ms,
            ));
        }
        PlayerEvent::Playing { position_ms, .. } => {
            emitter.emit(OutEvent::playback(
                PicoSpotPlaybackState::Playing,
                position_ms,
                state.duration_ms,
            ));
        }
        PlayerEvent::Loading { position_ms, .. } => {
            emitter.emit(OutEvent::playback(
                PicoSpotPlaybackState::Loading,
                position_ms,
                state.duration_ms,
            ));
        }
        PlayerEvent::Paused { position_ms, .. } => {
            emitter.emit(OutEvent::playback(
                PicoSpotPlaybackState::Paused,
                position_ms,
                state.duration_ms,
            ));
        }
        PlayerEvent::Stopped { .. } => {
            emitter.emit(OutEvent::playback(
                PicoSpotPlaybackState::Stopped,
                0,
                state.duration_ms,
            ));
        }
        PlayerEvent::PositionCorrection { position_ms, .. }
        | PlayerEvent::Seeked { position_ms, .. } => {
            emitter.emit(OutEvent::position(position_ms, state.duration_ms));
        }
        PlayerEvent::VolumeChanged { volume } => {
            emitter.emit(OutEvent::volume(volume));
        }
        PlayerEvent::ShuffleChanged { shuffle } => {
            state.shuffle = shuffle;
            emitter.emit(OutEvent::modes(state.shuffle, state.repeat_mode));
        }
        PlayerEvent::RepeatChanged { context, track } => {
            state.repeat_mode = if track {
                PicoSpotRepeatMode::Track
            } else if context {
                PicoSpotRepeatMode::Context
            } else {
                PicoSpotRepeatMode::Off
            };
            emitter.emit(OutEvent::modes(state.shuffle, state.repeat_mode));
        }
        PlayerEvent::Unavailable { .. } => {
            emitter.emit(OutEvent::error(
                PicoSpotResult::ErrInternal as i32,
                "Track is unavailable on Spotify".to_string(),
            ));
        }
        _ => {}
    }
}

fn extract_track_metadata(item: &AudioItem) -> (String, String, String, String, String, u32) {
    let uri = item.uri.clone();
    let title = item.name.clone();
    let duration_ms = item.duration_ms;

    let (artist, album) = match &item.unique_fields {
        UniqueFields::Track { artists, album, .. } => {
            let names: Vec<String> = artists.iter().map(|a| a.name.clone()).collect();
            (names.join(", "), album.clone())
        }
        UniqueFields::Episode { show_name, .. } => (show_name.clone(), String::new()),
        UniqueFields::Local { artists, album, .. } => (
            artists.clone().unwrap_or_default(),
            album.clone().unwrap_or_default(),
        ),
    };

    // Choose a ~300px cover URL when available (the Swift side downsamples to
    // 128px for Now Playing / 80px for list rows via ImageIO).
    let artwork_url = item
        .covers
        .iter()
        .filter(|c| c.width >= 300)
        .min_by_key(|c| c.width)
        .or_else(|| item.covers.iter().max_by_key(|c| c.width))
        .map(|c| c.url.clone())
        .unwrap_or_default();

    (uri, title, artist, album, artwork_url, duration_ms)
}
