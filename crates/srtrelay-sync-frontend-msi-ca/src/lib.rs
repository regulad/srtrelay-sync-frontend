// SPDX-License-Identifier: AGPL-3.0-or-later

//! The installer's custom actions, which Windows Installer runs from this DLL:
//! the installer's half of keeping the clock accurate, which takes the
//! administrator rights only it has, a check of the processor, and quitting
//! the frontend that runs in the installing user's session. They're
//! ChronoTV's (`crates/chronotv-msi-ca` there), copied rather than shared, as
//! Parker decided (AGENTS.md, "Scope"), and ChronoTV's AGENTS.md, "Keeping
//! the clock accurate," says what the clock's take and why. The package's
//! `CustomAction` table (`installer/`) names each by its entry point here.
//!
//! - [`CheckProcessor`], before the launch conditions: whether this is an
//!   x86-64 PC, and whether its processor has AVX2, which the frontend is
//!   compiled for (`GOAMD64=v3`, AGENTS.md, "Scope"). This DLL is built
//!   without AVX2, so that it runs where the frontend can't, and setup can say
//!   so.
//! - [`CheckClock`], before the pages: whether the clock passes the check
//!   (`srtrelay-sync-frontend-timesync`), and whether Group Policy manages
//!   Windows Time, for the pages to say so. Where either holds, the pages
//!   gray out "Keep this computer's clock accurate," which it unticks where
//!   Group Policy manages a clock that fails. Where the clock passes but
//!   Windows Time doesn't use Cloudflare's server, and could
//!   (`srtrelay_sync_frontend_timesync::server_offered`), the Clock page
//!   offers it.
//! - [`ApplyClock`], when "Keep this computer's clock accurate" is ticked, at
//!   install or repair: Microsoft's high-accuracy profile for Windows Time,
//!   and Windows Time kept running. It changes nothing on a computer that
//!   passes the check already, or whose time settings Group Policy manages.
//! - [`ApplyServer`], when "Use Cloudflare's time server" is ticked, at
//!   install or upgrade: Cloudflare's server where the offer holds, which it
//!   checks again, so that an upgrade from a version that left Windows' own
//!   server gets it too, though its clock passes and ApplyClock changes
//!   nothing.
//! - [`ResetClock`], when "Reset time settings (not recommended)" is ticked
//!   as srtrelay-sync-frontend is removed: Windows' own reset of Windows
//!   Time.
//! - [`QuitFrontend`], just before `InstallValidate`, at every install,
//!   repair, upgrade and removal: asks the frontend that runs in the
//!   installing user's session to quit, as `srtrelay-sync-frontend.exe
//!   --quit` does, and waits for it (`frontend.rs`), so that its file is free
//!   to replace or remove, and its tray icon goes with it.
//!
//! ApplyClock, ApplyServer and ResetClock run deferred, as SYSTEM, and check
//! for themselves: they read no properties. QuitFrontend runs immediately,
//! as the installing user, in their session, where the frontend's named
//! event is. None fails the install: what one can't do it says in the
//! install's log (`msiexec /l*v`).
//!
//! ApplyClock and ApplyServer have no rollback action: they're the last
//! actions before `InstallFinalize`, so only cancelling during one would roll
//! the install back around it, and its settings are then left as it made
//! them.
//!
//! Diagnostics (PRIVACY.md): every action reports to the installer's Sentry
//! project, `srtrelay-sync-frontend-installer`, through
//! `srtrelay-sync-frontend-diagnostics`, as ChronoTV's and Warlock's custom
//! actions do, unless `DO_NOT_TRACK` is set in its own environment:
//!
//! - each action as a transaction, with what it found and did, and its
//!   failures as errors; the crashes of its own code, and its panics;
//! - the install's kind (install, upgrade, repair, uninstall), its UI, and
//!   the options chosen, which immediate actions read from its properties
//!   (deferred ones can't);
//! - how the install ended: [`Finished`] after `InstallFinalize`; [`Failed`]
//!   and [`Cancelled`] from the Failed and Cancelled pages' Finish, or,
//!   without the full UI, as the execute sequence's ending actions; and why
//!   it refused to install, if it did, from the launch conditions'
//!   properties, which makes a failure a failed precondition rather than an
//!   error.
//!
//! Windows Installer may unload this DLL between actions, so each starts and
//! stops the diagnostics itself.
//!
//! The build decides three things, by the environment `rustc` runs in:
//! `SRTRELAY_SYNC_FRONTEND_RELEASE` and `SRTRELAY_SYNC_FRONTEND_ENVIRONMENT`,
//! which every event names, and `SRTRELAY_SYNC_FRONTEND_DSNS`, `1` where the
//! DSN is built in, for a release or a trial. It also links the C runtime in
//! (`-C target-feature=+crt-static`) and names no processor (`target-cpu`),
//! as its `Cargo.toml` says how: the frontend is a Go program, which needs no
//! Visual C++ runtime, so a PC it's installed on may have none, and Windows
//! Installer loads this DLL on a processor without AVX2 too, where it refuses
//! the install. So nothing here may need either.
//!
//! Only `install.rs`, which calls Windows Installer, and `windows.rs`, which
//! calls Windows, have `unsafe`.

// Windows Installer's alone, so empty on any other platform.
#![cfg(windows)]

#[forbid(unsafe_code)]
mod actions;
#[forbid(unsafe_code)]
mod frontend;
mod install;
#[forbid(unsafe_code)]
mod profile;
#[forbid(unsafe_code)]
mod properties;
#[forbid(unsafe_code)]
mod report;
mod windows;

use srtrelay_sync_frontend_diagnostics as diagnostics;
use windows_sys::Win32::Foundation::ERROR_SUCCESS;
use windows_sys::Win32::System::ApplicationInstallationAndServicing::MSIHANDLE;

use crate::install::Install;
use crate::report::Outcome;

/// The installer's Sentry project, `regulad/srtrelay-sync-frontend-installer`
/// (platform native, from regulad/homelab's `tofu/sentry`), built in only for
/// a tag's build on GitHub or a trial's (`SRTRELAY_SYNC_FRONTEND_DSNS`, which
/// the installer's builder gives), and empty otherwise, which sends nothing. A
/// DSN only lets a client send events, so it isn't a secret.
const DSN: &str = match option_env!("SRTRELAY_SYNC_FRONTEND_DSNS") {
    // By its bytes: a constant can't compare strings yet.
    Some(built_in) if matches!(built_in.as_bytes(), b"1") => {
        "https://004ff28e30306140bfe29a5ceeb8a6a0@o4506961510596608.ingest.us.sentry.io/4512596931969024"
    }
    _ => "",
};

/// The release every event names: `srtrelay-sync-frontend@<version>`, as the
/// build gives it.
const RELEASE: &str = match option_env!("SRTRELAY_SYNC_FRONTEND_RELEASE") {
    Some(release) => release,
    None => "srtrelay-sync-frontend@dev",
};

/// `production` for a release's build, `development` for any other.
const ENVIRONMENT: &str = match option_env!("SRTRELAY_SYNC_FRONTEND_ENVIRONMENT") {
    Some(environment) => environment,
    None => "development",
};

/// `text` in UTF-16, with a terminator.
fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain([0]).collect()
}

/// Runs `action` as an entry point into this project's code, in the install
/// that Windows Installer called it with: a crash in it is reported, then goes
/// on to Windows Installer; a panic in it is reported, and stops here
/// (`srtrelay_sync_frontend_diagnostics::guard`). Always succeeds, so that no
/// action fails the install.
fn run(install: MSIHANDLE, action: fn(&Install)) -> u32 {
    diagnostics::guard((), || action(&Install::new(install)));
    ERROR_SUCCESS
}

/// Before the launch conditions, in both sequences: sets `X64FOUND` where
/// this is an x86-64 PC, and `AVX2FOUND` where its processor has AVX2.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn CheckProcessor(install: MSIHANDLE) -> u32 {
    run(install, actions::check_processor)
}

/// Before the pages, in the UI sequence: sets `CLOCKOK`, `CLOCKPOLICY` and
/// `CLOUDFLAREOFFER` by the clock's state, and unticks `FIXCLOCK` where Group
/// Policy manages a clock that fails.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn CheckClock(install: MSIHANDLE) -> u32 {
    run(install, actions::check_clock)
}

/// Deferred, as SYSTEM: Microsoft's high-accuracy profile for Windows Time,
/// and Windows Time kept running, on a clock that fails the check.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn ApplyClock(install: MSIHANDLE) -> u32 {
    run(install, actions::apply_clock)
}

/// Deferred, as SYSTEM, after ApplyClock: Cloudflare's time server, where
/// the offer holds.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn ApplyServer(install: MSIHANDLE) -> u32 {
    run(install, actions::apply_server)
}

/// Deferred, as SYSTEM, as srtrelay-sync-frontend is removed: Windows' own
/// reset of Windows Time.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn ResetClock(install: MSIHANDLE) -> u32 {
    run(install, actions::reset_clock)
}

/// Immediate, in the execute sequence just before `InstallValidate`, at every
/// install, repair, upgrade and removal, as the installing user, in their
/// session: asks the frontend that runs there to quit, and waits for it.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn QuitFrontend(install: MSIHANDLE) -> u32 {
    run(install, frontend::quit_frontend)
}

/// After `InstallFinalize`, in the execute sequence, whatever the UI.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Finished(install: MSIHANDLE) -> u32 {
    run(install, |install| actions::ended(install, Outcome::Finished))
}

/// The Failed page's Finish, or without the full UI the execute sequence's
/// ending action.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Failed(install: MSIHANDLE) -> u32 {
    run(install, |install| actions::ended(install, Outcome::Failed))
}

/// The Cancelled page's Finish, or without the full UI the execute
/// sequence's ending action.
///
/// # Safety
///
/// Windows Installer calls it, with the install's handle.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Cancelled(install: MSIHANDLE) -> u32 {
    run(install, |install| actions::ended(install, Outcome::Cancelled))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_build_decides_what_is_sent_and_as_what() {
        // The DSN only where the build has it built in, as a release's does;
        // any other build sends nothing, and names itself a development one.
        assert_eq!(DSN.is_empty(), option_env!("SRTRELAY_SYNC_FRONTEND_DSNS") != Some("1"));
        assert!(DSN.is_empty() || DSN.starts_with("https://"));
        assert_eq!(RELEASE, option_env!("SRTRELAY_SYNC_FRONTEND_RELEASE").unwrap_or("srtrelay-sync-frontend@dev"));
        assert_eq!(ENVIRONMENT, option_env!("SRTRELAY_SYNC_FRONTEND_ENVIRONMENT").unwrap_or("development"));
    }
}
