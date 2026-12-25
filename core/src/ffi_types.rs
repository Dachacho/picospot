//! `#[repr(C)]` types matching `core/include/picospot_core.h` exactly.
//!
//! This module is the Rust half of the frozen C ABI. Any change here must be
//! mirrored in the header (and vice versa) in the same commit.

use std::ffi::c_char;
use std::ffi::c_void;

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

/// C-compatible default event used while filling in fields.
impl PicoSpotEvent {
    pub fn blank(kind: PicoSpotEventKind) -> Self {
        Self {
            kind,
            connection_state: PicoSpotConnectionState::Disconnected,
            playback_state: PicoSpotPlaybackState::Stopped,
            repeat_mode: PicoSpotRepeatMode::Off,
            shuffle: false,
            volume: 0,
            position_ms: 0,
            duration_ms: 0,
            error_code: 0,
            track_uri: std::ptr::null(),
            title: std::ptr::null(),
            artist: std::ptr::null(),
            album: std::ptr::null(),
            artwork_url: std::ptr::null(),
            message: std::ptr::null(),
        }
    }
}

/// Size/layout sanity check for Swift/C interoperability.
pub fn layout_is_sane() -> bool {
    use std::mem::size_of;
    size_of::<PicoSpotResult>() == 4
        && size_of::<PicoSpotConnectionState>() == 4
        && size_of::<PicoSpotPlaybackState>() == 4
        && size_of::<PicoSpotRepeatMode>() == 4
        && size_of::<PicoSpotEventKind>() == 4
        && size_of::<PicoSpotConfig>() == 24
        && size_of::<PicoSpotEvent>() >= 80
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn enum_discriminants_match_header() {
        assert_eq!(PicoSpotResult::Ok as i32, 0);
        assert_eq!(PicoSpotResult::ErrNullPtr as i32, -1);
        assert_eq!(PicoSpotResult::ErrInvalidUtf8 as i32, -2);
        assert_eq!(PicoSpotResult::ErrNotConnected as i32, -3);
        assert_eq!(PicoSpotResult::ErrChannelClosed as i32, -4);
        assert_eq!(PicoSpotResult::ErrInvalidArg as i32, -5);
        assert_eq!(PicoSpotResult::ErrInternal as i32, -99);

        assert_eq!(PicoSpotConnectionState::Disconnected as i32, 0);
        assert_eq!(PicoSpotConnectionState::Connecting as i32, 1);
        assert_eq!(PicoSpotConnectionState::Connected as i32, 2);

        assert_eq!(PicoSpotPlaybackState::Stopped as i32, 0);
        assert_eq!(PicoSpotPlaybackState::Loading as i32, 1);
        assert_eq!(PicoSpotPlaybackState::Playing as i32, 2);
        assert_eq!(PicoSpotPlaybackState::Paused as i32, 3);

        assert_eq!(PicoSpotRepeatMode::Off as i32, 0);
        assert_eq!(PicoSpotRepeatMode::Context as i32, 1);
        assert_eq!(PicoSpotRepeatMode::Track as i32, 2);

        assert_eq!(PicoSpotEventKind::ConnectionChanged as i32, 1);
        assert_eq!(PicoSpotEventKind::PlaybackState as i32, 2);
        assert_eq!(PicoSpotEventKind::TrackChanged as i32, 3);
        assert_eq!(PicoSpotEventKind::PositionSync as i32, 4);
        assert_eq!(PicoSpotEventKind::VolumeChanged as i32, 5);
        assert_eq!(PicoSpotEventKind::ModesChanged as i32, 6);
        assert_eq!(PicoSpotEventKind::Error as i32, 7);
    }

    #[test]
    fn struct_layout_is_c_compatible() {
        assert!(layout_is_sane());
    }
}
