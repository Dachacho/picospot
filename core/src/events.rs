//! Event construction and C callback dispatch.
//!
//! All `CString`s created here live only for the synchronous duration of the
//! registered C callback and are dropped immediately after it returns.

use std::ffi::{c_void, CString};
use std::ptr;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use crate::ffi_types::*;

/// Owned Rust-side representation of one event. Converted to temporary
/// `CString`s inside `Emitter::emit`.
#[derive(Debug, Default)]
pub struct OutEvent {
    pub kind_value: i32,
    pub connection_state: PicoSpotConnectionState,
    pub playback_state: PicoSpotPlaybackState,
    pub repeat_mode: PicoSpotRepeatMode,
    pub shuffle: bool,
    pub volume: u16,
    pub position_ms: u32,
    pub duration_ms: u32,
    pub error_code: i32,
    pub track_uri: Option<String>,
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub artwork_url: Option<String>,
    pub message: Option<String>,
}

impl Default for PicoSpotConnectionState {
    fn default() -> Self {
        Self::Disconnected
    }
}

impl Default for PicoSpotPlaybackState {
    fn default() -> Self {
        Self::Stopped
    }
}

impl Default for PicoSpotRepeatMode {
    fn default() -> Self {
        Self::Off
    }
}

impl OutEvent {
    fn base(kind: PicoSpotEventKind) -> Self {
        Self {
            kind_value: kind as i32,
            ..Self::default()
        }
    }

    pub fn connection(state: PicoSpotConnectionState, device_id: Option<String>) -> Self {
        let mut ev = Self::base(PicoSpotEventKind::ConnectionChanged);
        ev.connection_state = state;
        ev.message = device_id;
        ev
    }

    pub fn playback(state: PicoSpotPlaybackState, position_ms: u32, duration_ms: u32) -> Self {
        let mut ev = Self::base(PicoSpotEventKind::PlaybackState);
        ev.playback_state = state;
        ev.position_ms = position_ms;
        ev.duration_ms = duration_ms;
        ev
    }

    pub fn track(
        uri: String,
        title: String,
        artist: String,
        album: String,
        artwork_url: String,
        duration_ms: u32,
    ) -> Self {
        let mut ev = Self::base(PicoSpotEventKind::TrackChanged);
        ev.track_uri = Some(uri);
        ev.title = Some(title);
        ev.artist = Some(artist);
        ev.album = Some(album);
        ev.artwork_url = Some(artwork_url);
        ev.duration_ms = duration_ms;
        ev
    }

    pub fn position(position_ms: u32, duration_ms: u32) -> Self {
        let mut ev = Self::base(PicoSpotEventKind::PositionSync);
        ev.position_ms = position_ms;
        ev.duration_ms = duration_ms;
        ev
    }

    pub fn volume(volume: u16) -> Self {
        let mut ev = Self::base(PicoSpotEventKind::VolumeChanged);
        ev.volume = volume;
        ev
    }

    pub fn modes(shuffle: bool, repeat_mode: PicoSpotRepeatMode) -> Self {
        let mut ev = Self::base(PicoSpotEventKind::ModesChanged);
        ev.shuffle = shuffle;
        ev.repeat_mode = repeat_mode;
        ev
    }

    pub fn error(code: i32, message: String) -> Self {
        let mut ev = Self::base(PicoSpotEventKind::Error);
        ev.error_code = code;
        ev.message = Some(message);
        ev
    }
}

pub struct Emitter {
    callback: PicoSpotEventCallback,
    user_data: usize,
    closed: AtomicBool,
    in_flight: AtomicUsize,
}

impl Emitter {
    pub fn new(callback: PicoSpotEventCallback, user_data: *mut c_void) -> Self {
        Self {
            callback,
            user_data: user_data as usize,
            closed: AtomicBool::new(false),
            in_flight: AtomicUsize::new(0),
        }
    }

    /// Stop accepting new events. Any callback already executing may finish,
    /// and `wait_idle` waits for it before destroy returns.
    pub fn close(&self) {
        self.closed.store(true, Ordering::Release);
    }

    pub fn wait_idle(&self, timeout: Duration) {
        let start = Instant::now();
        while self.in_flight.load(Ordering::Acquire) != 0 {
            if start.elapsed() >= timeout {
                break;
            }
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    /// Build temporary `CString`s, invoke the C callback synchronously, then
    /// free all temporary strings before returning.
    pub fn emit(&self, ev: OutEvent) {
        let Some(callback) = self.callback else {
            return;
        };
        if self.closed.load(Ordering::Acquire) {
            return;
        }
        self.in_flight.fetch_add(1, Ordering::AcqRel);
        if self.closed.load(Ordering::Acquire) {
            self.in_flight.fetch_sub(1, Ordering::Release);
            return;
        }

        let track_uri = make_cstring(ev.track_uri.as_deref());
        let title = make_cstring(ev.title.as_deref());
        let artist = make_cstring(ev.artist.as_deref());
        let album = make_cstring(ev.album.as_deref());
        let artwork_url = make_cstring(ev.artwork_url.as_deref());
        let message = make_cstring(ev.message.as_deref());

        let event = PicoSpotEvent {
            kind: event_kind_from_i32(ev.kind_value),
            connection_state: ev.connection_state,
            playback_state: ev.playback_state,
            repeat_mode: ev.repeat_mode,
            shuffle: ev.shuffle,
            volume: ev.volume,
            position_ms: ev.position_ms,
            duration_ms: ev.duration_ms,
            error_code: ev.error_code,
            track_uri: cstr_ptr(&track_uri),
            title: cstr_ptr(&title),
            artist: cstr_ptr(&artist),
            album: cstr_ptr(&album),
            artwork_url: cstr_ptr(&artwork_url),
            message: cstr_ptr(&message),
        };

        callback(&event, self.user_data as *mut c_void);
        // `track_uri` .. `message` are dropped here, immediately after the
        // callback has returned.
        self.in_flight.fetch_sub(1, Ordering::Release);
    }
}

fn make_cstring(value: Option<&str>) -> Option<CString> {
    value.and_then(|s| CString::new(s).ok())
}

fn cstr_ptr(value: &Option<CString>) -> *const std::ffi::c_char {
    match value {
        Some(c) => c.as_ptr(),
        None => ptr::null(),
    }
}

fn event_kind_from_i32(value: i32) -> PicoSpotEventKind {
    match value {
        1 => PicoSpotEventKind::ConnectionChanged,
        2 => PicoSpotEventKind::PlaybackState,
        3 => PicoSpotEventKind::TrackChanged,
        4 => PicoSpotEventKind::PositionSync,
        5 => PicoSpotEventKind::VolumeChanged,
        6 => PicoSpotEventKind::ModesChanged,
        _ => PicoSpotEventKind::Error,
    }
}
