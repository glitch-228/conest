// flutter_rust_bridge 2.x expands its attributes through the internal
// `frb_expand` cfg. Rust's check-cfg lint cannot see that macro-owned name.
#![allow(unexpected_cfgs)]

#[cfg(target_os = "android")]
mod android_context;
mod api;
#[cfg(any(target_os = "android", target_os = "linux", target_os = "windows"))]
mod audio;
#[cfg(target_os = "linux")]
mod audio_pulse;
pub mod beam;
mod crash;
#[cfg(any(target_os = "linux", target_os = "windows"))]
mod ble;
#[cfg(any(target_os = "linux", target_os = "windows"))]
mod desktop_camera;
mod ffi;
pub mod link;
pub mod matrix;
pub mod ratchet;
mod signing;
pub mod tor;
pub mod transfer;
#[cfg(any(target_os = "linux", target_os = "windows"))]
mod voice_recording;

pub use api::*;
