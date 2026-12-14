// SPDX-License-Identifier: AGPL-3.0-or-later

//! The tasks that open the frontend when vMix starts and close it when vMix
//! closes, through Windows rather than code of the frontend's own, as Parker
//! decided (AGENTS.md, "Scope"): Windows audits processes starting and
//! exiting (events 4688 and 4689, which are off as Windows ships), and a
//! scheduled task that an event of `vMix64.exe`'s triggers runs
//! `srtrelay-sync-frontend.exe --start` or `--quit`. `lib.rs` says when
//! Windows Installer runs each action; `windows.rs` and `scheduler.rs` make
//! the calls.
//!
//! - [`check_vmix`], CheckVMix, before the pages, or early in an install
//!   that shows none: finds vMix, for the pages to say whether it's
//!   installed, and unticks both checkboxes where it isn't. Where it is, it
//!   unticks each that ApplyVMix last recorded unticked, at a repair or an
//!   upgrade, silent ones included: it runs as the installing user, who can't
//!   read the tasks an administrator registered (Microsoft Learn, "Security
//!   Contexts for Tasks").
//! - [`apply_vmix`], ApplyVMix, at install, repair and upgrade: for each
//!   ticked checkbox, turns its event's auditing on and registers its task;
//!   for each unticked one, deletes its task. Then it records both choices.
//!   Where vMix isn't installed, it changes nothing.
//! - [`remove_vmix`], RemoveVMix, as srtrelay-sync-frontend is removed:
//!   deletes both tasks, their folder and the record. The auditing stays on,
//!   as Windows Time keeps its settings, as Parker decided.
//! - [`disable_auditing`], DisableAuditing, where "Disable auditing (not
//!   recommended)" is ticked as srtrelay-sync-frontend is removed: turns off
//!   the auditing of processes starting and exiting, as Windows ships it.
//!
//! Event Log matches the trigger's path whatever its case: `=` on a string
//! ignored case in a query of the System log through `Get-WinEvent
//! -FilterXPath` (Windows 11 build 26300). Its XPath has no string functions
//! (Microsoft Learn, "Consuming Events," "XPath 1.0 limitations"), so the
//! trigger names vMix's program by its full path.
//!
//! The tasks set what Task Scheduler's defaults would get wrong for a program
//! that runs through a production: no time limit (72 hours by default),
//! normal priority (below normal by default), and no stop on battery.

use std::path::Path;

use srtrelay_sync_frontend_diagnostics::Status;
use windows_sys::Win32::Security::Authentication::Identity::{
    POLICY_AUDIT_EVENT_FAILURE, POLICY_AUDIT_EVENT_NONE, POLICY_AUDIT_EVENT_SUCCESS,
};
use windows_sys::core::GUID;

use crate::actions::Action;
use crate::install::Install;
use crate::properties::{CLOSE_WITH_VMIX, CUSTOM_ACTION_DATA, OPEN_WITH_VMIX, VMIX_EXE};
use crate::report::{CUSTOM_ACTION, Failure};
use crate::scheduler::Scheduler;
use crate::windows;

/// vMix's uninstall entry, which its installer, Inno Setup's, writes in the
/// registry's 32-bit view, and its value naming the folder vMix is in, with
/// its closing backslash: `C:\Program Files (x86)\vMix\` on Parker's machine.
const UNINSTALL_KEY: &str =
    r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{93D664E9-E81E-4277-9E90-6CDABAC7208F}_is1";
const INSTALL_LOCATION: &str = "InstallLocation";

/// vMix's program, which the tasks' triggers name.
const VMIX_IMAGE: &str = "vMix64.exe";

/// Where ApplyVMix records the choices it applied, each `1` or `0`, for
/// CheckVMix: in the registry's 64-bit view, readable by every user.
pub(crate) const RECORD_KEY: &str = r"SOFTWARE\srtrelay-sync-frontend";

/// The folder of Task Scheduler's library that holds the tasks.
pub(crate) const TASK_FOLDER: &str = r"\srtrelay-sync-frontend";

/// `BUILTIN\Users`, by its SID, which names it in any language: the tasks run
/// for whichever of its members starts vMix.
const USERS: &str = "S-1-5-32-545";

/// The flags of the frontend's that the tasks run it with: `startFlag` and
/// `quitFlag` in `cmd/srtrelay-sync-frontend/main.go`. `--start` starts it
/// unless a copy runs, opening no window.
pub(crate) const START_ARGUMENT: &str = "--start";
pub(crate) const QUIT_ARGUMENT: &str = "--quit";

/// What the audit policy's flags say (`AUDIT_POLICY_INFORMATION`), as the
/// numbers they are.
const SUCCESS: u32 = POLICY_AUDIT_EVENT_SUCCESS.cast_unsigned();
const FAILURE: u32 = POLICY_AUDIT_EVENT_FAILURE.cast_unsigned();
const NONE: u32 = POLICY_AUDIT_EVENT_NONE.cast_unsigned();

/// One of the two tasks.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Task {
    /// Opens the frontend when vMix starts.
    Open,
    /// Closes it when vMix closes.
    Close,
}

impl Task {
    const ALL: [Self; 2] = [Self::Open, Self::Close];

    /// Its name in [`TASK_FOLDER`].
    const fn name(self) -> &'static str {
        match self {
            Self::Open => "Open with vMix",
            Self::Close => "Close with vMix",
        }
    }

    /// Its name in the diagnostics.
    const fn key(self) -> &'static str {
        match self {
            Self::Open => "open",
            Self::Close => "close",
        }
    }

    /// Its checkbox's property, ticked by default.
    const fn property(self) -> &'static str {
        match self {
            Self::Open => OPEN_WITH_VMIX,
            Self::Close => CLOSE_WITH_VMIX,
        }
    }

    /// The value under [`RECORD_KEY`] that records its choice.
    const fn record(self) -> &'static str {
        match self {
            Self::Open => "OpenWithVMix",
            Self::Close => "CloseWithVMix",
        }
    }

    /// The event that triggers it, and the event's field that names the
    /// program: 4688's `NewProcessName`, as vMix starts, and 4689's
    /// `ProcessName`, as it exits (Microsoft Learn, "4688(S): A new process
    /// has been created" and "4689(S): A process has exited").
    const fn event(self) -> (u32, &'static str) {
        match self {
            Self::Open => (4688, "NewProcessName"),
            Self::Close => (4689, "ProcessName"),
        }
    }

    /// The audit policy's subcategory that logs its event, and its name.
    const fn subcategory(self) -> (GUID, &'static str) {
        match self {
            Self::Open => (windows::PROCESS_CREATION, "Process Creation"),
            Self::Close => (windows::PROCESS_TERMINATION, "Process Termination"),
        }
    }

    /// What the frontend runs with.
    const fn argument(self) -> &'static str {
        match self {
            Self::Open => START_ARGUMENT,
            Self::Close => QUIT_ARGUMENT,
        }
    }

    /// What Task Scheduler does with a trigger while the task runs. vMix
    /// asks to restart itself to apply some settings: the task that opened
    /// the frontend runs until the frontend quits, so the start that comes
    /// meanwhile waits for it, and opens the frontend again. Closing takes a
    /// moment, and once is enough.
    const fn multiple_instances(self) -> &'static str {
        match self {
            Self::Open => "Queue",
            Self::Close => "IgnoreNew",
        }
    }

    /// What Task Scheduler's library says it is.
    const fn description(self) -> &'static str {
        match self {
            Self::Open => {
                "Opens srtrelay-sync-frontend when vMix starts. srtrelay-sync-frontend's setup made this task, and \
                 removes it with srtrelay-sync-frontend."
            }
            Self::Close => {
                "Closes srtrelay-sync-frontend when vMix closes. srtrelay-sync-frontend's setup made this task, and \
                 removes it with srtrelay-sync-frontend."
            }
        }
    }
}

/// vMix's program in the folder `location`, InstallLocation's value, which
/// ends in a backslash, or may not.
fn vmix_exe(location: &str) -> String {
    format!("{}\\{VMIX_IMAGE}", location.trim_end_matches('\\'))
}

/// `text` with XML's special characters escaped, for an element's text or an
/// attribute's value.
fn xml_escaped(text: &str) -> String {
    let mut escaped = String::with_capacity(text.len());

    for character in text.chars() {
        match character {
            '&' => escaped.push_str("&amp;"),
            '<' => escaped.push_str("&lt;"),
            '>' => escaped.push_str("&gt;"),
            '"' => escaped.push_str("&quot;"),
            '\'' => escaped.push_str("&apos;"),
            other => escaped.push(other),
        }
    }
    escaped
}

/// `text` as an XPath literal: XPath 1.0 has no escapes in one, so in single
/// quotes, or in double quotes where it holds a single one. A path in Windows
/// never holds a double quote.
fn xpath_literal(text: &str) -> String {
    if text.contains('\'') { format!("\"{text}\"") } else { format!("'{text}'") }
}

/// The event query that triggers `task` for vMix's program at `vmix`, in the
/// Security log, as Task Scheduler takes it (Microsoft Learn,
/// "EventTrigger.Subscription").
fn subscription(task: Task, vmix: &str) -> String {
    let (id, field) = task.event();
    let select = format!("*[System[EventID={id}]] and *[EventData[Data[@Name='{field}']={}]]", xpath_literal(vmix));

    format!(
        "<QueryList><Query Id=\"0\" Path=\"Security\"><Select Path=\"Security\">{}</Select></Query></QueryList>",
        xml_escaped(&select)
    )
}

/// `task`'s definition, in Task Scheduler's schema (Microsoft Learn, "Task
/// Scheduler Schema"), triggered by vMix's program at `vmix`, and running the
/// frontend at `frontend`.
fn task_xml(task: Task, vmix: &str, frontend: &str) -> String {
    let (description, subscription) = (xml_escaped(task.description()), xml_escaped(&subscription(task, vmix)));
    let (policy, command, argument) = (task.multiple_instances(), xml_escaped(frontend), task.argument());

    format!(
        r#"<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Author>srtrelay-sync-frontend</Author>
    <Description>{description}</Description>
  </RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Subscription>{subscription}</Subscription>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Users">
      <GroupId>{USERS}</GroupId>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>{policy}</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>4</Priority>
  </Settings>
  <Actions Context="Users">
    <Exec>
      <Command>{command}</Command>
      <Arguments>{argument}</Arguments>
    </Exec>
  </Actions>
</Task>
"#
    )
}

/// What ApplyVMix is given, its CustomActionData, which the installer's
/// SetApplyVMix (`installer/`) sets: each checkbox's property, `1` where it's
/// ticked and empty where it isn't, then the frontend's installed path,
/// joined by `|`, which no path holds.
#[derive(Debug, PartialEq, Eq)]
struct Choices {
    open: bool,
    close: bool,
    frontend: String,
}

impl Choices {
    /// Read from CustomActionData's `data`, or `None` where it isn't what
    /// SetApplyVMix sets.
    fn read(data: &str) -> Option<Self> {
        let mut parts = data.splitn(3, '|');
        let (open, close, frontend) = (parts.next()?, parts.next()?, parts.next()?);

        (!frontend.is_empty()).then(|| Self {
            open: !open.is_empty(),
            close: !close.is_empty(),
            frontend: frontend.to_owned(),
        })
    }

    const fn chose(&self, task: Task) -> bool {
        match task {
            Task::Open => self.open,
            Task::Close => self.close,
        }
    }
}

/// vMix's program, where its uninstall entry names a folder that holds it:
/// `None` where vMix isn't installed, or its entry couldn't be read, which
/// the action's log and diagnostics are told.
fn find_vmix(action: &mut Action<'_>, name: &str) -> Option<String> {
    match windows::text_32(UNINSTALL_KEY, INSTALL_LOCATION) {
        Ok(Some(location)) => {
            let exe = vmix_exe(&location);
            if Path::new(&exe).is_file() {
                action.say(&format!("{name}: vMix is installed: {exe}"));
                return Some(exe);
            }
            action.say(&format!("{name}: vMix's uninstall entry names {location}, which has no {VMIX_IMAGE}"));
        }
        Ok(None) => action.say(&format!("{name}: vMix isn't installed: it has no uninstall entry")),
        Err(error) => action.fail(Failure::ReadingVMix(error)),
    }
    None
}

/// Finds vMix, for the pages, or for an install that has none: sets
/// `VMIXEXE` to its program where it's installed, and unticks each checkbox
/// that ApplyVMix last recorded unticked; unticks both where it isn't
/// installed. A recorded tick ticks nothing, so that a checkbox unticked on
/// msiexec's command line (`OPENWITHVMIX=""`) stays unticked: the property's
/// default can't be told from a value given there.
pub(crate) fn check_vmix(install: &Install) {
    let mut action = Action::begin(install, "CheckVMix", CUSTOM_ACTION, false);
    let Some(vmix) = find_vmix(&mut action, "CheckVMix") else {
        for task in Task::ALL {
            install.set(task.property(), false);
        }
        action.set("vmix.found", false);
        return action.end(Status::Ok);
    };

    install.set_text(VMIX_EXE, &vmix);
    action.set("vmix.found", true);
    let mut recorded = false;
    for task in Task::ALL {
        match windows::number(RECORD_KEY, task.record()) {
            Ok(Some(chosen)) => {
                recorded = true;
                if chosen == 0 {
                    install.set(task.property(), false);
                }
            }
            // Never applied: the checkbox keeps its default.
            Ok(None) => {}
            Err(error) => action.fail(Failure::ReadingRecord { name: task.record(), error }),
        }
    }
    action.set("recorded", recorded);
    action.end(Status::Ok);
}

/// Turns on the auditing of `task`'s event's successes, which triggers it,
/// keeping its failures' as they are.
fn audit_successes(action: &mut Action<'_>, task: Task) {
    let (subcategory, name) = task.subcategory();
    let before = match windows::auditing(&subcategory) {
        Ok(before) => before,
        Err(error) => return action.fail(Failure::QueryingAudit { subcategory: name, error }),
    };

    action.set(&format!("audit.{}.before", task.key()), u64::from(before));
    if before & SUCCESS != 0 {
        return action.say(&format!("ApplyVMix: {name} audits successes already ({before})"));
    }
    let flags = (before & FAILURE) | SUCCESS;
    match windows::set_auditing(&subcategory, flags) {
        Ok(()) => action.say(&format!("ApplyVMix: {name} audits successes now ({before} -> {flags})")),
        Err(error) => action.fail(Failure::SettingAudit { subcategory: name, flags, error }),
    }
}

/// Deletes `task`, saying whether it was there.
fn delete(action: &mut Action<'_>, scheduler: &Scheduler, name: &str, task: Task) {
    match scheduler.delete(TASK_FOLDER, task.name()) {
        Ok(true) => action.say(&format!("{name}: deleted the task {TASK_FOLDER}\\{}", task.name())),
        Ok(false) => action.say(&format!("{name}: there's no task {TASK_FOLDER}\\{}", task.name())),
        Err(error) => action.fail(Failure::DeletingTask { task: task.name(), error }),
    }
}

/// Deletes the tasks' folder, which must be empty, saying whether it was
/// there.
fn delete_folder(action: &mut Action<'_>, scheduler: &Scheduler, name: &str) {
    match scheduler.delete_folder(TASK_FOLDER) {
        Ok(true) => action.say(&format!("{name}: deleted the folder {TASK_FOLDER}")),
        Ok(false) => {}
        Err(error) => action.fail(Failure::DeletingTaskFolder(error)),
    }
}

/// Applies the checkboxes: for each one ticked, its event's auditing and its
/// task; for each one unticked, no task. Records both, for CheckVMix. Where
/// vMix isn't installed, nothing changes.
pub(crate) fn apply_vmix(install: &Install) {
    let mut action = Action::begin(install, "ApplyVMix", CUSTOM_ACTION, true);
    let Some(choices) = install.text(CUSTOM_ACTION_DATA).as_deref().and_then(Choices::read) else {
        action.fail(Failure::NoChoices);
        return action.end(Status::Ok);
    };

    action.set("open", choices.open);
    action.set("close", choices.close);
    let Some(vmix) = find_vmix(&mut action, "ApplyVMix") else {
        action.say("ApplyVMix: so nothing is changed");
        action.set("changed", "nothing: no vMix");
        return action.end(Status::Ok);
    };
    let scheduler = match Scheduler::connect() {
        Ok(scheduler) => scheduler,
        Err(error) => {
            action.fail(Failure::ConnectingToScheduler(error));
            return action.end(Status::Ok);
        }
    };
    let privileged =
        windows::enable_security_privilege().map_err(|error| action.fail(Failure::SecurityPrivilege(error)));

    for task in Task::ALL {
        let chosen = choices.chose(task);
        if !chosen {
            delete(&mut action, &scheduler, "ApplyVMix", task);
        } else {
            if privileged.is_ok() {
                audit_successes(&mut action, task);
            }
            let xml = task_xml(task, &vmix, &choices.frontend);
            match scheduler.register(TASK_FOLDER, task.name(), &xml, USERS) {
                Ok(()) => action.say(&format!("ApplyVMix: registered the task {TASK_FOLDER}\\{}", task.name())),
                Err(error) => action.fail(Failure::RegisteringTask { task: task.name(), error }),
            }
        }
        action.set_number(RECORD_KEY, task.record(), u32::from(chosen));
    }
    if !choices.open && !choices.close {
        delete_folder(&mut action, &scheduler, "ApplyVMix");
    }
    action.set("changed", "applied");
    action.end(Status::Ok);
}

/// Deletes both tasks, their folder, and the record of the choices. The
/// auditing stays as it is.
pub(crate) fn remove_vmix(install: &Install) {
    let mut action = Action::begin(install, "RemoveVMix", CUSTOM_ACTION, true);

    match Scheduler::connect() {
        Ok(scheduler) => {
            for task in Task::ALL {
                delete(&mut action, &scheduler, "RemoveVMix", task);
            }
            delete_folder(&mut action, &scheduler, "RemoveVMix");
        }
        Err(error) => action.fail(Failure::ConnectingToScheduler(error)),
    }
    if let Err(error) = windows::delete_key(RECORD_KEY) {
        action.fail(Failure::DeletingRecord(error));
    }
    action.end(Status::Ok);
}

/// Turns off the auditing of processes starting and exiting, successes and
/// failures alike, as Windows ships it.
pub(crate) fn disable_auditing(install: &Install) {
    let mut action = Action::begin(install, "DisableAuditing", CUSTOM_ACTION, true);

    if let Err(error) = windows::enable_security_privilege() {
        action.fail(Failure::SecurityPrivilege(error));
        return action.end(Status::Ok);
    }
    for task in Task::ALL {
        let (subcategory, name) = task.subcategory();
        match windows::auditing(&subcategory) {
            Ok(before) => action.set(&format!("audit.{}.before", task.key()), u64::from(before)),
            Err(error) => action.fail(Failure::QueryingAudit { subcategory: name, error }),
        }
        match windows::set_auditing(&subcategory, NONE) {
            Ok(()) => action.say(&format!("DisableAuditing: {name} audits nothing now")),
            Err(error) => action.fail(Failure::SettingAudit { subcategory: name, flags: NONE, error }),
        }
    }
    action.end(Status::Ok);
}

#[cfg(test)]
mod tests {
    use super::*;

    const VMIX: &str = r"C:\Program Files (x86)\vMix\vMix64.exe";
    const FRONTEND: &str = r"C:\Program Files\srtrelay-sync-frontend\srtrelay-sync-frontend.exe";

    #[test]
    fn vmix_is_in_the_folder_its_entry_names() {
        assert_eq!(vmix_exe(r"C:\Program Files (x86)\vMix\"), VMIX);
        assert_eq!(vmix_exe(r"C:\Program Files (x86)\vMix"), VMIX);
        assert_eq!(vmix_exe(r"D:\"), r"D:\vMix64.exe");
    }

    #[test]
    fn xml_s_special_characters_are_escaped() {
        assert_eq!(xml_escaped(r#"a<b>&"c'"#), "a&lt;b&gt;&amp;&quot;c&apos;");
        assert_eq!(xml_escaped(VMIX), VMIX);
    }

    #[test]
    fn a_literal_takes_the_quote_its_text_doesn_t_hold() {
        assert_eq!(xpath_literal(VMIX), format!("'{VMIX}'"));
        assert_eq!(xpath_literal(r"C:\Bob's\vMix64.exe"), r#""C:\Bob's\vMix64.exe""#);
    }

    #[test]
    fn each_task_is_triggered_by_its_event_for_vmix() {
        assert_eq!(
            subscription(Task::Open, VMIX),
            "<QueryList><Query Id=\"0\" Path=\"Security\"><Select Path=\"Security\">*[System[EventID=4688]] and \
             *[EventData[Data[@Name=&apos;NewProcessName&apos;]=&apos;C:\\Program Files (x86)\\vMix\\vMix64.exe&apos;]]\
             </Select></Query></QueryList>"
        );
        assert!(
            subscription(Task::Close, VMIX)
                .contains("EventID=4689]] and *[EventData[Data[@Name=&apos;ProcessName&apos;]")
        );
        // A path with an ampersand stays one, escaped once in the query.
        assert!(subscription(Task::Open, r"C:\A&B\vMix64.exe").contains(r"=&apos;C:\A&amp;B\vMix64.exe&apos;"));
    }

    #[test]
    fn a_task_runs_the_frontend_through_a_production() {
        let open = task_xml(Task::Open, VMIX, FRONTEND);

        // Its query, escaped once more as the Subscription's text.
        assert!(
            open.contains("<Subscription>&lt;QueryList&gt;&lt;Query Id=&quot;0&quot; Path=&quot;Security&quot;&gt;")
        );
        assert!(
            open.contains("*[System[EventID=4688]] and *[EventData[Data[@Name=&amp;apos;NewProcessName&amp;apos;]")
        );
        assert!(open.contains("<GroupId>S-1-5-32-545</GroupId>"));
        assert!(open.contains("<RunLevel>LeastPrivilege</RunLevel>"));
        assert!(open.contains("<MultipleInstancesPolicy>Queue</MultipleInstancesPolicy>"));
        assert!(open.contains("<DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>"));
        assert!(open.contains("<StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>"));
        assert!(open.contains("<ExecutionTimeLimit>PT0S</ExecutionTimeLimit>"));
        // NORMAL_PRIORITY_CLASS (Microsoft Learn, "TaskSettings.Priority").
        assert!(open.contains("<Priority>4</Priority>"));
        assert!(open.contains(&format!("<Command>{FRONTEND}</Command>")));
        assert!(open.contains("<Arguments>--start</Arguments>"));
        assert!(open.contains("<Actions Context=\"Users\">") && open.contains("<Principal id=\"Users\">"));
        assert!(open.contains("srtrelay-sync-frontend&apos;s setup made this task"));

        let close = task_xml(Task::Close, VMIX, FRONTEND);
        assert!(close.contains("EventID=4689"));
        assert!(close.contains("<MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>"));
        assert!(close.contains("<Arguments>--quit</Arguments>"));
    }

    #[test]
    fn the_choices_are_read_as_set_apply_vmix_sets_them() {
        let both = format!("1|1|{FRONTEND}");
        assert_eq!(Choices::read(&both), Some(Choices { open: true, close: true, frontend: FRONTEND.to_owned() }));
        assert_eq!(
            Choices::read(&format!("|1|{FRONTEND}")),
            Some(Choices { open: false, close: true, frontend: FRONTEND.to_owned() })
        );
        assert_eq!(
            Choices::read(&format!("1||{FRONTEND}")),
            Some(Choices { open: true, close: false, frontend: FRONTEND.to_owned() })
        );
        assert!(Choices::read(&format!("||{FRONTEND}")).is_some_and(|choices| !choices.open && !choices.close));
        // Without the frontend's path, or its parts, it isn't SetApplyVMix's.
        assert_eq!(Choices::read("1|1|"), None);
        assert_eq!(Choices::read("1|1"), None);
        assert_eq!(Choices::read(""), None);
    }

    #[test]
    fn each_task_has_its_own_names_event_and_subcategory() {
        assert_eq!(Task::ALL.map(Task::name), ["Open with vMix", "Close with vMix"]);
        assert_eq!(Task::ALL.map(Task::property), ["OPENWITHVMIX", "CLOSEWITHVMIX"]);
        assert_eq!(Task::ALL.map(Task::record), ["OpenWithVMix", "CloseWithVMix"]);
        assert_eq!(Task::ALL.map(|task| task.event().0), [4688, 4689]);
        assert_eq!(Task::ALL.map(Task::argument), ["--start", "--quit"]);
        let [(creation, _), (termination, _)] = Task::ALL.map(Task::subcategory);
        // {0CCE922B-69AE-11D9-BED3-505054503030} and ...922C... (Microsoft
        // Learn, "Auditing Constants").
        assert_eq!((creation.data1, termination.data1), (0x0cce_922b, 0x0cce_922c));
    }

    #[test]
    fn the_audit_flags_are_windows_own() {
        assert_eq!((SUCCESS, FAILURE, NONE), (1, 2, 4));
    }
}
