// SPDX-License-Identifier: AGPL-3.0-or-later

//! QuitFrontend: asks the frontend that runs in the installing user's session
//! to quit, as `srtrelay-sync-frontend.exe --quit` does (AGENTS.md, "Scope"),
//! and waits for it. Windows Installer runs it just before `InstallValidate`,
//! so that by the time it looks for files in use, the frontend's isn't, and
//! it replaces or removes the file without asking anyone to close it, or to
//! restart. Quitting so, the frontend takes its tray icon down, which a
//! process ended any other way leaves in the tray until the pointer passes
//! over it. As with `--quit`, the frontend asks nothing as it quits, and drops
//! what its window shows but hasn't saved (AGENTS.md, "Scope"). `lib.rs` says
//! when it runs, and `windows.rs` makes the calls.
//!
//! The frontend is asked through its named event, in the session's own
//! namespace (`Local\`), where only the copy that runs in this session has
//! it: so QuitFrontend runs as an immediate action, which Windows Installer
//! runs as the installing user, in their session. A copy in another user's
//! session is left alone, and isn't waited for.

use std::time::{Duration, Instant};

use srtrelay_sync_frontend_diagnostics::Status;
use windows_sys::Win32::Foundation::ERROR_INVALID_PARAMETER;

use crate::actions::Action;
use crate::install::Install;
use crate::report::{
    CUSTOM_ACTION, Failure, asking_line, elsewhere_line, exited_line, gone_line, no_frontend_line, reused_line,
    unknown_session_line,
};
use crate::windows::{self, Process};

/// The named event the running frontend waits on, and quits when it's set:
/// `quitEvent` in `cmd/srtrelay-sync-frontend/main.go`, which `--quit` sets
/// too.
pub(crate) const QUIT_EVENT: &str = r"Local\srtrelay-sync-frontend.quit";

/// The name of the frontend's file, which its processes are found by: the
/// file the installer's builder (`installer/`) puts in the package's File
/// table.
pub(crate) const IMAGE_NAME: &str = "srtrelay-sync-frontend.exe";

/// How long to wait for the frontend to quit, in milliseconds, from when it's
/// asked to.
pub(crate) const QUIT_WAIT_MS: u32 = 15_000;

/// Whether a process's file, by its name, is the frontend's. Compared
/// whatever its case in ASCII, as Windows compares files' names, and as the
/// other comparisons here are: [`IMAGE_NAME`] is ASCII.
fn is_frontend(image: &str) -> bool {
    image.eq_ignore_ascii_case(IMAGE_NAME)
}

/// How long is left of a wait from `now` until `deadline`, in milliseconds,
/// as `WaitForSingleObject` takes it: none once it's past.
fn remaining_ms(deadline: Instant, now: Instant) -> u32 {
    u32::try_from(deadline.saturating_duration_since(now).as_millis()).unwrap_or(u32::MAX)
}

/// Whether the file at `path`, as `QueryFullProcessImageNameW` gives it, is
/// the frontend's, by its name.
fn is_frontend_path(path: &str) -> bool {
    path.rsplit('\\').next().is_some_and(is_frontend)
}

/// The copies of the frontend that run in `session`, by their process IDs,
/// opened to be waited for. What it can't find out, or open, it says in the
/// install's log; a copy in another session it says, and leaves alone.
fn copies_in(action: &mut Action<'_>, session: u32) -> Vec<(u32, Process)> {
    let listed = match windows::processes() {
        Ok(listed) => listed,
        Err(error) => {
            action.fail(Failure::ListingProcesses(error));
            return Vec::new();
        }
    };
    let mut copies = Vec::new();

    for listed in listed.into_iter().filter(|listed| is_frontend(&listed.image)) {
        // Asked first, since another user's copy can't be opened without
        // their rights, and isn't this action's to wait for.
        match windows::session_of(listed.id) {
            Ok(theirs) if theirs == session => {}
            Ok(theirs) => {
                action.say(&elsewhere_line(listed.id, theirs));
                continue;
            }
            Err(error) => {
                action.say(&unknown_session_line(listed.id, error));
                continue;
            }
        }
        let process = match windows::open_process(listed.id) {
            Ok(process) => process,
            // It exited since it was listed, as the frontend does on its own.
            Err(ERROR_INVALID_PARAMETER) => {
                action.say(&gone_line(listed.id));
                continue;
            }
            Err(error) => {
                action.fail(Failure::OpeningFrontend(error));
                continue;
            }
        };
        // Its ID may have gone to another process by the time it was opened,
        // which isn't to be waited for. One whose file Windows won't name is
        // waited for still: it was the frontend as it was listed, and one
        // that has exited since is waited for not at all.
        match process.image() {
            Ok(path) if !is_frontend_path(&path) => action.say(&reused_line(listed.id)),
            _ => copies.push((listed.id, process)),
        }
    }
    copies
}

/// Asks the frontend that runs in this session to quit, and waits up to
/// [`QUIT_WAIT_MS`] for every copy of it there to exit. Never ends one any
/// other way: one that's still running after the wait is a failure, and
/// Windows Installer then finds its file in use, as it would have without
/// this.
pub(crate) fn quit_frontend(install: &Install) {
    let mut action = Action::begin(install, "QuitFrontend", CUSTOM_ACTION, false);
    let session = match windows::session_of(windows::this_process()) {
        Ok(session) => Some(session),
        Err(error) => {
            action.fail(Failure::SessionOfThis(error));
            None
        }
    };

    let event = match windows::open_event(QUIT_EVENT) {
        Ok(Some(event)) => event,
        Ok(None) => {
            action.say(&no_frontend_line(session));
            action.set("quit_event", "absent");
            return action.end(Status::Ok);
        }
        Err(error) => {
            action.fail(Failure::OpeningQuitEvent(error));
            action.set("quit_event", "unopened");
            return action.end(Status::Ok);
        }
    };
    action.set("quit_event", "present");

    // Opened before the frontend is asked to quit, so that a copy that quits
    // at once is counted, and its process ID isn't someone else's by the time
    // it's opened. Without this process's session, which copy is this
    // session's isn't known, so none is waited for.
    let copies = session.map(|session| copies_in(&mut action, session)).unwrap_or_default();
    let ids: Vec<u32> = copies.iter().map(|&(id, _)| id).collect();
    action.set("frontends.found", ids.len() as u64);
    action.say(&asking_line(session, &ids));
    if let Err(error) = event.set() {
        // Nothing was asked to quit, so nothing is waited for.
        action.fail(Failure::SettingQuitEvent(error));
        return action.end(Status::Ok);
    }

    let asked = Instant::now();
    let deadline = asked + Duration::from_millis(u64::from(QUIT_WAIT_MS));
    // One after another, each for what's left of the wait.
    let exited = copies.iter().filter(|(_, process)| process.wait(remaining_ms(deadline, Instant::now()))).count();
    let waited_ms = u64::try_from(asked.elapsed().as_millis()).unwrap_or(u64::MAX);

    action.say(&exited_line(exited, copies.len(), waited_ms));
    action.set("frontends.exited", exited as u64);
    action.set("waited_ms", waited_ms);
    if exited < copies.len() {
        action.fail(Failure::FrontendStillRunning);
    }
    action.end(Status::Ok);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_frontend_is_known_by_its_file_whatever_its_case() {
        assert!(is_frontend("srtrelay-sync-frontend.exe"));
        assert!(is_frontend("SRTRELAY-SYNC-FRONTEND.EXE"));
        assert!(is_frontend("SrtRelay-Sync-Frontend.Exe"));
        // Only the whole name: not another program's, nor a path.
        assert!(!is_frontend("srtrelay-sync-frontend"));
        assert!(!is_frontend("srtrelay-sync-frontend.exe.bak"));
        assert!(!is_frontend("srtrelay.exe"));
        assert!(!is_frontend(r"C:\Program Files\srtrelay-sync-frontend\srtrelay-sync-frontend.exe"));
        assert!(!is_frontend(""));
        // A name outside ASCII never passes for it: U+0130, capital I with
        // dot above, lowercases to i in some locales.
        assert!(!is_frontend("srtrelay-sync-frontend.\u{130}xe"));
    }

    #[test]
    fn a_path_is_the_frontend_s_by_its_file_s_name() {
        assert!(is_frontend_path(r"C:\Program Files\srtrelay-sync-frontend\srtrelay-sync-frontend.exe"));
        assert!(is_frontend_path(r"D:\Elsewhere\SRTRELAY-SYNC-FRONTEND.EXE"));
        assert!(is_frontend_path("srtrelay-sync-frontend.exe"));
        // Its folder's name doesn't count.
        assert!(!is_frontend_path(r"C:\srtrelay-sync-frontend.exe\notepad.exe"));
        assert!(!is_frontend_path(r"C:\Windows\System32\notepad.exe"));
        assert!(!is_frontend_path(r"C:\Program Files\srtrelay-sync-frontend\"));
        assert!(!is_frontend_path(""));
    }

    #[test]
    fn the_names_are_the_ones_the_frontend_and_the_package_use() {
        // cmd/srtrelay-sync-frontend/main.go's quitEvent, in the session's
        // namespace.
        assert_eq!(QUIT_EVENT, r"Local\srtrelay-sync-frontend.quit");
        assert!(QUIT_EVENT.starts_with(r"Local\"));
        assert!(IMAGE_NAME.is_ascii());
        assert_eq!(QUIT_WAIT_MS / 1000, 15);
    }

    #[test]
    fn a_wait_takes_what_is_left_of_it() {
        let now = Instant::now();

        assert_eq!(remaining_ms(now + Duration::from_millis(15_000), now), 15_000);
        assert_eq!(remaining_ms(now + Duration::from_micros(1500), now), 1);
        // Past it, a wait only looks.
        assert_eq!(remaining_ms(now, now + Duration::from_millis(1)), 0);
        assert_eq!(remaining_ms(now, now), 0);
        // More than a wait takes is all it takes.
        assert_eq!(remaining_ms(now + Duration::from_secs(u64::from(u32::MAX)), now), u32::MAX);
    }
}
