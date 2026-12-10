//! The interposer's virtual cameras' identity, on win-vcam-rs
//! (`regulad/win-vcam-rs`, whose AGENTS.md says how its cameras work): the
//! COM class of their media source, which `vcam-send` makes its cameras of
//! and `vcam-source` exports, and their shared memory's namespace. A crate
//! of its own, so that the media source's DLL links neither FFmpeg nor
//! libomt, as the senders do.

use win_vcam::Identity;
use windows_core::GUID;

/// The interposer's media source. Its class ID was generated with
/// PowerShell 7.6.11's `[guid]::NewGuid()` (2026-12-10).
pub const IDENTITY: Identity = Identity {
    clsid: GUID::from_u128(0x752b7205_ec58_4f5d_8587_52b2a7805069),
    name: "The interposer's virtual cameras",
    namespace: "Interposer.Camera",
};
