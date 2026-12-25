//! PicoSpot Core — Rust staticlib exposing `core/include/picospot_core.h`.
//!
//! Stub scaffold. Implement Ticket T1 per `specs/01-ffi-contract.md` and `specs/02-rust-engine.md`.

use std::ffi::c_char;
use std::ffi::c_void;

#[repr(C)]
pub struct PicoSpotEngine {
    _private: [u8; 0],
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PicoSpotResult {
    Ok = 0,
    ErrNullPtr = -1,
    ErrInvalidUtf8 = -2,
    ErrNotConnected = -3,
    ErrChannelClosed = -4,
    ErrInvalidArg = -5,
    ErrInternal = -99,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PicoSpotConnectionState {
    Disconnected = 0,
    Connecting = 1,
    Connected = 2,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PicoSpotPlaybackState {
    Stopped = 0,
    Loading = 1,
    Playing = 2,
    Paused = 3,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PicoSpotRepeatMode {
    Off = 0,
    Context = 1,
    Track = 2,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PicoSpotEventKind {
    ConnectionChanged = 1,
    PlaybackState = 2,
    TrackChanged = 3,
    PositionSync = 4,
    VolumeChanged = 5,
    ModesChanged = 6,
    Error = 7,
}

#[repr(C)]
pub struct PicoSpotConfig {
    pub device_name: *const c_char,
    pub cache_dir: *const c_char,
    pub initial_volume: u16,
}

#[repr(C)]
pub struct PicoSpotEvent {
    pub kind: PicoSpotEventKind,
    pub connection_state: PicoSpotConnectionState,
    pub playback_state: PicoSpotPlaybackState,
    pub repeat_mode: PicoSpotRepeatMode,
    pub shuffle: bool,
    pub volume: u16,
    pub position_ms: u32,
    pub duration_ms: u32,
    pub error_code: i32,
    pub track_uri: *const c_char,
    pub title: *const c_char,
    pub artist: *const c_char,
    pub album: *const c_char,
    pub artwork_url: *const c_char,
    pub message: *const c_char,
}

pub type PicoSpotEventCallback = Option<extern "C" fn(*const PicoSpotEvent, *mut c_void)>;

// TODO (T1): Implement all extern "C" functions declared in `core/include/picospot_core.h`.
