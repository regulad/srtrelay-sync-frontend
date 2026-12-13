// SPDX-License-Identifier: AGPL-3.0-or-later

//! Whether this computer keeps its clock disciplined well enough for the
//! frontend, which holds each frame until this computer's clock, slid back by
//! the clock slide, reaches its stamp, so that clock has to agree with the
//! publishers' (AGENTS.md, "Scope"). The installer's custom actions check it
//! before offering to fix it. Reading needs no privileges.
//!
//! The check is ChronoTV's (`crates/chronotv-timesync` there), copied with
//! the installer's custom actions, as Parker decided, but for what only OBS's
//! status bar used. ChronoTV's AGENTS.md, "Keeping the clock accurate," says
//! what it goes by and why.
//!
//! - [`read`] reads a [`State`] from Windows;
//! - [`problems`] and [`advice`] are the check's verdict on one;
//! - [`sources`] says where its time comes from, [`server_replaceable`] and
//!   [`server_offered`] whether setup may put Cloudflare's server in their
//!   place, and [`ntp_server_redacted`] what diagnostics may report of them.
//!
//! Only the readings call Windows. Everything else works on a [`State`], in
//! modules that forbid `unsafe`.

// Windows' alone: the check reads Windows Time, and the frontend runs on
// Windows only (AGENTS.md, "Scope").
#![cfg(windows)]

#[forbid(unsafe_code)]
mod peers;
#[forbid(unsafe_code)]
mod state;
#[forbid(unsafe_code)]
mod verdict;
mod windows;

pub use peers::{
    SERVER, SOURCE_NAMES_SIZE, Sources, ntp_server_redacted, server_offered, server_replaceable, source_names, sources,
    sources_public,
};
pub use state::{MAX_POLL_S, NTP_SERVER_MAX, State};
pub use verdict::{Advice, Problems, advice, problems};
pub use windows::read;
