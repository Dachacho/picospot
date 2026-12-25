//! PicoSpot Core — Rust staticlib exposing `core/include/picospot_core.h`.
//!
//! Ticket T1: C FFI contract (`specs/01-ffi-contract.md`) and embedded
//! `librespot` audio + Spotify Connect engine (`specs/02-rust-engine.md`).

use std::ffi::{c_char, c_void, CStr};
use std::panic::AssertUnwindSafe;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Once};
use std::time::{Duration, Instant};

use tokio::sync::mpsc;
use tokio::sync::oneshot;

struct StderrLogger {
    verbose: bool,
}

impl log::Log for StderrLogger {
    fn enabled(&self, metadata: &log::Metadata) -> bool {
        if self.verbose {
            metadata.level() <= log::Level::Debug
        } else {
            metadata.level() <= log::Level::Warn
        }
    }

    fn log(&self, record: &log::Record) {
        if self.enabled(record.metadata()) {
            eprintln!("[librespot {} {}] {}", record.level(), record.target(), record.args());
        }
    }

    fn flush(&self) {}
}

fn init_logger() {
    static INIT: Once = Once::new();
    INIT.call_once(|| {
        let verbose = std::env::var("PICOSPOT_LOG").is_ok();
        let logger: &'static StderrLogger = Box::leak(Box::new(StderrLogger { verbose }));
        if log::set_logger(logger).is_ok() {
            log::set_max_level(if verbose {
                log::LevelFilter::Debug
            } else {
                log::LevelFilter::Warn
            });
        }
    });
}

mod commands;
mod coreaudio_sink;
mod events;
mod ffi_types;
mod runtime;

pub use ffi_types::*;

use commands::EngineCommand;
use events::Emitter;
use runtime::{ActorHandles, EngineConfig};

/// Opaque handle returned to Swift as `PicoSpotEngine *`.
pub struct PicoSpotEngine {
    cmd_tx: mpsc::Sender<EngineCommand>,
    shutdown_tx: Option<oneshot::Sender<()>>,
    shutdown_ack: Option<std::sync::mpsc::Receiver<()>>,
    runtime: Option<tokio::runtime::Runtime>,
    connected: Arc<AtomicBool>,
    emitter: Arc<Emitter>,
}

const DESTROY_BUDGET: Duration = Duration::from_millis(1500);

impl PicoSpotEngine {
    fn shutdown_once(&mut self) {
        let started = Instant::now();
        let remaining = || DESTROY_BUDGET.saturating_sub(started.elapsed());

        // Reject new events first, then tear the runtime down and wait for any
        // in-flight callback to return, all within the hard 1.5 s budget.
        self.emitter.close();

        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(rx) = self.shutdown_ack.take() {
            let budget = remaining();
            if !budget.is_zero() {
                let _ = rx.recv_timeout(budget.min(Duration::from_millis(1000)));
            }
        }
        if let Some(rt) = self.runtime.take() {
            let budget = remaining();
            if budget.is_zero() {
                rt.shutdown_background();
            } else {
                rt.shutdown_timeout(budget.min(Duration::from_millis(400)));
            }
        }
        let budget = remaining();
        if !budget.is_zero() {
            self.emitter.wait_idle(budget);
        }
        self.connected.store(false, Ordering::Release);
    }
}

impl Drop for PicoSpotEngine {
    fn drop(&mut self) {
        self.shutdown_once();
    }
}

fn ffi_guard<T>(fallback: T, f: impl FnOnce() -> T) -> T {
    match std::panic::catch_unwind(AssertUnwindSafe(f)) {
        Ok(value) => value,
        Err(_) => fallback,
    }
}

unsafe fn copy_c_string(ptr: *const c_char) -> Result<String, PicoSpotResult> {
    if ptr.is_null() {
        return Err(PicoSpotResult::ErrNullPtr);
    }
    CStr::from_ptr(ptr)
        .to_str()
        .map(|s| s.to_owned())
        .map_err(|_| PicoSpotResult::ErrInvalidUtf8)
}

unsafe fn copy_optional_c_string(ptr: *const c_char) -> Result<Option<String>, PicoSpotResult> {
    if ptr.is_null() {
        return Ok(None);
    }
    CStr::from_ptr(ptr)
        .to_str()
        .map(|s| Some(s.to_owned()))
        .map_err(|_| PicoSpotResult::ErrInvalidUtf8)
}

fn send_command(
    engine: &PicoSpotEngine,
    command: EngineCommand,
    require_connected: bool,
) -> PicoSpotResult {
    if require_connected && !engine.connected.load(Ordering::Acquire) {
        return PicoSpotResult::ErrNotConnected;
    }
    match engine.cmd_tx.try_send(command) {
        Ok(()) => PicoSpotResult::Ok,
        Err(mpsc::error::TrySendError::Closed(_)) => PicoSpotResult::ErrChannelClosed,
        Err(mpsc::error::TrySendError::Full(_)) => PicoSpotResult::ErrInternal,
    }
}

/* ------------------------------------------------------------------------- */
/* Lifecycle                                                                 */
/* ------------------------------------------------------------------------- */

#[no_mangle]
pub unsafe extern "C" fn picospot_create(
    config: *const PicoSpotConfig,
    callback: PicoSpotEventCallback,
    user_data: *mut c_void,
) -> *mut PicoSpotEngine {
    ffi_guard(std::ptr::null_mut(), || {
        init_logger();
        if config.is_null() {
            return std::ptr::null_mut();
        }
        let cfg = &*config;
        let device_name = match copy_c_string(cfg.device_name) {
            Ok(name) if !name.is_empty() => name,
            _ => return std::ptr::null_mut(),
        };
        let cache_dir = match copy_optional_c_string(cfg.cache_dir) {
            Ok(dir) => dir,
            Err(_) => return std::ptr::null_mut(),
        };
        let engine_config = EngineConfig {
            device_name,
            cache_dir,
            initial_volume: cfg.initial_volume,
        };

        let runtime = match tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .max_blocking_threads(2)
            .enable_all()
            .thread_name("picospot-rt")
            .build()
        {
            Ok(rt) => rt,
            Err(_) => return std::ptr::null_mut(),
        };

        let emitter = Arc::new(Emitter::new(callback, user_data));
        let connected = Arc::new(AtomicBool::new(false));

        let (cmd_tx, cmd_rx) = mpsc::channel::<EngineCommand>(64);
        let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
        let (connect_tx, connect_rx) = mpsc::channel::<runtime::ConnectOutcome>(2);
        let (spirc_end_tx, spirc_end_rx) = mpsc::unbounded_channel::<u64>();
        let (ack_tx, ack_rx) = std::sync::mpsc::channel::<()>();

        let handles = ActorHandles {
            cmd_rx,
            shutdown_rx,
            connect_rx,
            spirc_end_rx,
            ack_tx,
        };

        let actor = runtime::run_actor(
            engine_config,
            emitter.clone(),
            connected.clone(),
            handles,
            connect_tx,
            spirc_end_tx,
        );
        runtime.spawn(actor);

        let engine = Box::new(PicoSpotEngine {
            cmd_tx,
            shutdown_tx: Some(shutdown_tx),
            shutdown_ack: Some(ack_rx),
            runtime: Some(runtime),
            connected,
            emitter,
        });
        Box::into_raw(engine)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_destroy(engine: *mut PicoSpotEngine) {
    ffi_guard((), || {
        if engine.is_null() {
            return;
        }
        // Dropping the boxed engine runs `Drop`, which sends shutdown, waits
        // for the actor and shuts the Tokio runtime down with a bounded timeout.
        drop(Box::from_raw(engine));
    });
}

/* ------------------------------------------------------------------------- */
/* Session / Auth                                                            */
/* ------------------------------------------------------------------------- */

#[no_mangle]
pub unsafe extern "C" fn picospot_connect_with_token(
    engine: *mut PicoSpotEngine,
    access_token: *const c_char,
) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() || access_token.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        let token = match copy_c_string(access_token) {
            Ok(token) => token,
            Err(err) => return err,
        };
        send_command(&*engine, EngineCommand::Connect(token), false)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_disconnect(engine: *mut PicoSpotEngine) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::Disconnect, false)
    })
}

/* ------------------------------------------------------------------------- */
/* Playback & Connect Controls (non-blocking)                                */
/* ------------------------------------------------------------------------- */

#[no_mangle]
pub unsafe extern "C" fn picospot_play_uri(
    engine: *mut PicoSpotEngine,
    spotify_uri: *const c_char,
) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() || spotify_uri.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        let uri = match copy_c_string(spotify_uri) {
            Ok(uri) => uri,
            Err(err) => return err,
        };
        if librespot_core::SpotifyUri::from_uri(&uri).is_err() {
            return PicoSpotResult::ErrInvalidArg;
        }
        send_command(&*engine, EngineCommand::PlayUri(uri), true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_play(engine: *mut PicoSpotEngine) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::Play, true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_pause(engine: *mut PicoSpotEngine) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::Pause, true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_play_pause(engine: *mut PicoSpotEngine) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::PlayPause, true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_next(engine: *mut PicoSpotEngine) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::Next, true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_previous(engine: *mut PicoSpotEngine) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::Previous, true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_seek(
    engine: *mut PicoSpotEngine,
    position_ms: u32,
) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::Seek(position_ms), true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_set_volume(
    engine: *mut PicoSpotEngine,
    volume: u16,
) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::SetVolume(volume), true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_set_shuffle(
    engine: *mut PicoSpotEngine,
    enabled: bool,
) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::SetShuffle(enabled), true)
    })
}

#[no_mangle]
pub unsafe extern "C" fn picospot_set_repeat(
    engine: *mut PicoSpotEngine,
    mode: PicoSpotRepeatMode,
) -> PicoSpotResult {
    ffi_guard(PicoSpotResult::ErrInternal, || {
        if engine.is_null() {
            return PicoSpotResult::ErrNullPtr;
        }
        send_command(&*engine, EngineCommand::SetRepeat(mode), true)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;
    use std::time::Instant;

    static CALLBACK_COUNT: std::sync::atomic::AtomicUsize =
        std::sync::atomic::AtomicUsize::new(0);

    extern "C" fn test_callback(_event: *const PicoSpotEvent, _user_data: *mut c_void) {
        CALLBACK_COUNT.fetch_add(1, Ordering::SeqCst);
    }

    fn make_config() -> (CString, PicoSpotConfig) {
        let name = CString::new("PicoSpotTest").unwrap();
        let cfg = PicoSpotConfig {
            device_name: name.as_ptr(),
            cache_dir: std::ptr::null(),
            initial_volume: 32768,
        };
        (name, cfg)
    }

    #[test]
    fn null_pointer_safety() {
        unsafe {
            assert_eq!(
                picospot_connect_with_token(std::ptr::null_mut(), std::ptr::null()),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(
                picospot_disconnect(std::ptr::null_mut()),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(
                picospot_play_uri(std::ptr::null_mut(), std::ptr::null()),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(picospot_play(std::ptr::null_mut()), PicoSpotResult::ErrNullPtr);
            assert_eq!(
                picospot_pause(std::ptr::null_mut()),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(
                picospot_play_pause(std::ptr::null_mut()),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(picospot_next(std::ptr::null_mut()), PicoSpotResult::ErrNullPtr);
            assert_eq!(
                picospot_previous(std::ptr::null_mut()),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(
                picospot_seek(std::ptr::null_mut(), 1000),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(
                picospot_set_volume(std::ptr::null_mut(), 100),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(
                picospot_set_shuffle(std::ptr::null_mut(), true),
                PicoSpotResult::ErrNullPtr
            );
            assert_eq!(
                picospot_set_repeat(std::ptr::null_mut(), PicoSpotRepeatMode::Off),
                PicoSpotResult::ErrNullPtr
            );
            // destroy(null) is a no-op and must not panic.
            picospot_destroy(std::ptr::null_mut());
            // create(null) returns null.
            assert!(picospot_create(
                std::ptr::null(),
                Some(test_callback),
                std::ptr::null_mut()
            )
            .is_null());
        }
    }

    #[test]
    fn create_destroy_lifecycle_is_fast_and_idempotent() {
        let (_name, cfg) = make_config();
        unsafe {
            let engine = picospot_create(&cfg, Some(test_callback), 0x1 as *mut c_void);
            assert!(!engine.is_null());

            // Commands before connecting report NOT_CONNECTED (non-blocking).
            let started = Instant::now();
            assert_eq!(picospot_play_pause(engine), PicoSpotResult::ErrNotConnected);
            assert_eq!(picospot_disconnect(engine), PicoSpotResult::Ok);
            assert!(started.elapsed() < Duration::from_millis(50));

            let destroy_started = Instant::now();
            picospot_destroy(engine);
            assert!(destroy_started.elapsed() < Duration::from_millis(1500));
        }
    }

    #[test]
    fn invalid_arguments_are_rejected() {
        let (_name, cfg) = make_config();
        unsafe {
            let engine = picospot_create(&cfg, Some(test_callback), 0x2 as *mut c_void);
            assert!(!engine.is_null());

            let bad_uri = CString::new("not-a-spotify-uri").unwrap();
            assert_eq!(
                picospot_play_uri(engine, bad_uri.as_ptr()),
                PicoSpotResult::ErrInvalidArg
            );

            let invalid_utf8 = [0xffu8, 0xfe, 0x00];
            assert_eq!(
                picospot_connect_with_token(engine, invalid_utf8.as_ptr() as *const c_char),
                PicoSpotResult::ErrInvalidUtf8
            );
            assert_eq!(
                picospot_connect_with_token(engine, std::ptr::null()),
                PicoSpotResult::ErrNullPtr
            );
            picospot_destroy(engine);
        }
    }

    #[test]
    fn create_with_null_callback_still_works() {
        let (_name, cfg) = make_config();
        unsafe {
            let engine = picospot_create(&cfg, None, std::ptr::null_mut());
            assert!(!engine.is_null());
            picospot_destroy(engine);
        }
    }
}
