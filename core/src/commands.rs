//! Internal command messages sent from FFI calls to the Tokio actor loop.

use crate::ffi_types::PicoSpotRepeatMode;

#[derive(Debug)]
pub enum EngineCommand {
    Connect(String),
    Disconnect,
    PlayUri(String),
    Play,
    Pause,
    PlayPause,
    Next,
    Previous,
    Seek(u32),
    SetVolume(u16),
    SetShuffle(bool),
    SetRepeat(PicoSpotRepeatMode),
}
