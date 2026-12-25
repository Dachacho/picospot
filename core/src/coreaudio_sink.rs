//! Native macOS AudioToolbox (`AudioQueue`) audio sink for `librespot-playback`.
//!
//! Replaces `rodio`/`cpal` (whose `cpal 0.16.0` CoreAudio backend triggers UB
//! and `SIGSEGV` at `0x1` under LTO/release builds on macOS). Uses Apple's
//! `AudioToolbox.framework` directly with fixed pre-allocated buffers for tiny
//! memory footprint, zero external audio crates, and automatic output-device
//! routing (speakers, headphones, AirPods).

use std::ffi::c_void;
use std::ptr;
use std::sync::mpsc::{self, Receiver, SyncSender};

use librespot_playback::audio_backend::{Sink, SinkError, SinkResult};
use librespot_playback::convert::Converter;
use librespot_playback::decoder::AudioPacket;
use librespot_playback::{NUM_CHANNELS, SAMPLE_RATE};

const NUM_BUFFERS: usize = 6;
const BUFFER_BYTE_SIZE: u32 = 16 * 1024; // ~93 ms of 44.1 kHz 16-bit stereo PCM

const K_AUDIO_FORMAT_LINEAR_PCM: u32 = u32::from_be_bytes(*b"lpcm");
const K_AUDIO_FORMAT_FLAG_IS_SIGNED_INTEGER: u32 = 1 << 2;
const K_AUDIO_FORMAT_FLAG_IS_PACKED: u32 = 1 << 3;

type OSStatus = i32;
type AudioQueueRef = *mut c_void;
type CFRunLoopRef = *mut c_void;
type CFStringRef = *const c_void;

#[repr(C)]
struct AudioStreamBasicDescription {
    m_sample_rate: f64,
    m_format_id: u32,
    m_format_flags: u32,
    m_bytes_per_packet: u32,
    m_frames_per_packet: u32,
    m_bytes_per_frame: u32,
    m_channels_per_frame: u32,
    m_bits_per_channel: u32,
    m_reserved: u32,
}

#[repr(C)]
struct AudioQueueBuffer {
    m_audio_data_bytes_capacity: u32,
    m_audio_data: *mut c_void,
    m_audio_data_byte_size: u32,
    m_user_data: *mut c_void,
    m_packet_description_capacity: u32,
    m_packet_descriptions: *mut c_void,
    m_packet_description_count: u32,
}

type AudioQueueBufferRef = *mut AudioQueueBuffer;
type AudioQueueOutputCallback =
    extern "C" fn(in_user_data: *mut c_void, in_aq: AudioQueueRef, in_buffer: AudioQueueBufferRef);

#[link(name = "AudioToolbox", kind = "framework")]
extern "C" {
    fn AudioQueueNewOutput(
        in_format: *const AudioStreamBasicDescription,
        in_callback_proc: AudioQueueOutputCallback,
        in_user_data: *mut c_void,
        in_callback_run_loop: CFRunLoopRef,
        in_callback_run_loop_mode: CFStringRef,
        in_flags: u32,
        out_aq: *mut AudioQueueRef,
    ) -> OSStatus;

    fn AudioQueueAllocateBuffer(
        in_aq: AudioQueueRef,
        in_buffer_byte_size: u32,
        out_buffer: *mut AudioQueueBufferRef,
    ) -> OSStatus;

    fn AudioQueueEnqueueBuffer(
        in_aq: AudioQueueRef,
        in_buffer: AudioQueueBufferRef,
        in_num_packet_descs: u32,
        in_packet_descs: *const c_void,
    ) -> OSStatus;

    fn AudioQueueStart(in_aq: AudioQueueRef, in_start_time: *const c_void) -> OSStatus;
    fn AudioQueueStop(in_aq: AudioQueueRef, in_immediate: u8) -> OSStatus;
    fn AudioQueueDispose(in_aq: AudioQueueRef, in_immediate: u8) -> OSStatus;
}

/// Wrapper so raw `AudioQueueBufferRef` pointers can travel over `mpsc`.
#[derive(Clone, Copy)]
struct BufferPtr(AudioQueueBufferRef);
unsafe impl Send for BufferPtr {}

extern "C" fn audio_queue_callback(
    in_user_data: *mut c_void,
    _in_aq: AudioQueueRef,
    in_buffer: AudioQueueBufferRef,
) {
    if in_user_data.is_null() || in_buffer.is_null() {
        return;
    }
    unsafe {
        let tx = &*(in_user_data as *const SyncSender<BufferPtr>);
        let _ = tx.try_send(BufferPtr(in_buffer));
    }
}

struct ActiveQueue {
    queue: AudioQueueRef,
    free_rx: Receiver<BufferPtr>,
    /// Boxed sender passed as `in_user_data` to `AudioQueueNewOutput`.
    /// Dropped ONLY after `AudioQueueDispose(queue, 1)` returns.
    callback_tx: *mut SyncSender<BufferPtr>,
    started: bool,
    enqueued_initial: usize,
}

impl ActiveQueue {
    fn open() -> SinkResult<Self> {
        let channels = NUM_CHANNELS as u32;
        let bytes_per_frame = channels * 2; // 16-bit signed integer PCM
        let asbd = AudioStreamBasicDescription {
            m_sample_rate: SAMPLE_RATE as f64,
            m_format_id: K_AUDIO_FORMAT_LINEAR_PCM,
            m_format_flags: K_AUDIO_FORMAT_FLAG_IS_SIGNED_INTEGER | K_AUDIO_FORMAT_FLAG_IS_PACKED,
            m_bytes_per_packet: bytes_per_frame,
            m_frames_per_packet: 1,
            m_bytes_per_frame: bytes_per_frame,
            m_channels_per_frame: channels,
            m_bits_per_channel: 16,
            m_reserved: 0,
        };

        let (tx, rx) = mpsc::sync_channel::<BufferPtr>(NUM_BUFFERS);
        let callback_tx = Box::into_raw(Box::new(tx.clone()));
        let mut queue: AudioQueueRef = ptr::null_mut();

        let status = unsafe {
            AudioQueueNewOutput(
                &asbd,
                audio_queue_callback,
                callback_tx as *mut c_void,
                ptr::null_mut(), // Use AudioQueue's internal thread
                ptr::null(),
                0,
                &mut queue,
            )
        };
        if status != 0 || queue.is_null() {
            unsafe { drop(Box::from_raw(callback_tx)) };
            return Err(SinkError::NotConnected(format!(
                "AudioQueueNewOutput failed with OSStatus {status}"
            )));
        }

        for _ in 0..NUM_BUFFERS {
            let mut buf: AudioQueueBufferRef = ptr::null_mut();
            let alloc_status = unsafe { AudioQueueAllocateBuffer(queue, BUFFER_BYTE_SIZE, &mut buf) };
            if alloc_status != 0 || buf.is_null() {
                unsafe {
                    AudioQueueDispose(queue, 1);
                    drop(Box::from_raw(callback_tx));
                }
                return Err(SinkError::NotConnected(format!(
                    "AudioQueueAllocateBuffer failed with OSStatus {alloc_status}"
                )));
            }
            let _ = tx.send(BufferPtr(buf));
        }

        Ok(Self {
            queue,
            free_rx: rx,
            callback_tx,
            started: false,
            enqueued_initial: 0,
        })
    }

    fn write_bytes(&mut self, mut bytes: &[u8]) -> SinkResult<()> {
        while !bytes.is_empty() {
            let BufferPtr(buf) = self
                .free_rx
                .recv()
                .map_err(|_| SinkError::OnWrite("AudioQueue buffer channel closed".into()))?;

            let capacity = unsafe { (*buf).m_audio_data_bytes_capacity as usize };
            let to_copy = bytes.len().min(capacity);
            unsafe {
                ptr::copy_nonoverlapping(bytes.as_ptr(), (*buf).m_audio_data as *mut u8, to_copy);
                (*buf).m_audio_data_byte_size = to_copy as u32;
            }

            let status = unsafe { AudioQueueEnqueueBuffer(self.queue, buf, 0, ptr::null()) };
            if status != 0 {
                return Err(SinkError::OnWrite(format!(
                    "AudioQueueEnqueueBuffer failed with OSStatus {status}"
                )));
            }

            if !self.started {
                self.enqueued_initial += 1;
                if self.enqueued_initial >= 2 {
                    let start_status = unsafe { AudioQueueStart(self.queue, ptr::null()) };
                    if start_status != 0 {
                        return Err(SinkError::StateChange(format!(
                            "AudioQueueStart failed with OSStatus {start_status}"
                        )));
                    }
                    self.started = true;
                }
            }

            bytes = &bytes[to_copy..];
        }
        Ok(())
    }

    fn dispose(&mut self) {
        if !self.queue.is_null() {
            unsafe {
                AudioQueueStop(self.queue, 1);
                AudioQueueDispose(self.queue, 1);
            }
            self.queue = ptr::null_mut();
        }
        if !self.callback_tx.is_null() {
            unsafe {
                drop(Box::from_raw(self.callback_tx));
            }
            self.callback_tx = ptr::null_mut();
        }
        self.started = false;
    }
}

impl Drop for ActiveQueue {
    fn drop(&mut self) {
        self.dispose();
    }
}

pub struct CoreAudioSink {
    active: Option<ActiveQueue>,
}

impl CoreAudioSink {
    pub fn new() -> Self {
        Self { active: None }
    }
}

impl Sink for CoreAudioSink {
    fn start(&mut self) -> SinkResult<()> {
        if self.active.is_none() {
            self.active = Some(ActiveQueue::open()?);
        }
        Ok(())
    }

    fn stop(&mut self) -> SinkResult<()> {
        self.active = None;
        Ok(())
    }

    fn write(&mut self, packet: AudioPacket, converter: &mut Converter) -> SinkResult<()> {
        if self.active.is_none() {
            self.active = Some(ActiveQueue::open()?);
        }
        let active = self.active.as_mut().unwrap();
        match packet {
            AudioPacket::Samples(samples) => {
                let samples_s16 = converter.f64_to_s16(&samples);
                let byte_len = samples_s16.len() * std::mem::size_of::<i16>();
                let bytes = unsafe {
                    std::slice::from_raw_parts(samples_s16.as_ptr() as *const u8, byte_len)
                };
                active.write_bytes(bytes)
            }
            AudioPacket::Raw(bytes) => active.write_bytes(&bytes),
        }
    }
}
