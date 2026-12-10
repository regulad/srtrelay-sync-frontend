//! `interposer_vcam_source.dll`: the media source of the interposer's
//! virtual cameras, win-vcam-rs's `win-vcam-source` exported under the
//! interposer's class ([`interposer_vcam::IDENTITY`]).
//!
//! Windows' camera service loads it when an app opens one of the cameras
//! `vcam-send` makes, as LocalService in session 0. `vcam.ps1` installs and
//! registers it, elevated. Its log is `interposer-vcam.log`, in the
//! temporary directory of the process that loads it. Its link is
//! `build.rs`'s.

static APP: win_vcam_source::App = win_vcam_source::App::new(interposer_vcam::IDENTITY, "interposer-vcam");

win_vcam_source::export!(APP);
