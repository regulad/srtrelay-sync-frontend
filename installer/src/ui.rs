// SPDX-License-Identifier: AGPL-3.0-or-later
//! The package's own pages, for an install started by hand (silent installs
//! never show them): fe-msi-kit's standard ones in srtrelay-sync-frontend's
//! words, and the clock's, as ChronoTV's installer lays them out.
//!
//! - License ([`crate::license`]). It asks nothing: the AGPL needn't be
//!   accepted to install or run a program.
//! - Privacy: the privacy policy, `PRIVACY.md`, as it's installed. It asks
//!   nothing either: the policy says how to turn diagnostics off.
//! - Clock, then Install: whether to keep this computer's clock accurate
//!   (AGENTS.md, "Scope"), as ChronoTV's Clock page asks it. The checkbox
//!   starts ticked. Unticked where the clock fails the check, a bold warning
//!   says Windows' defaults are too loose. It's grayed out where setup
//!   changes nothing: where Group Policy manages Windows Time, where a note
//!   says so, and where the clock passes, where a note in italics says its
//!   settings are sufficient. Grayed out, it's ticked where the clock passes,
//!   and unticked where it fails, with the warning. `CheckClock`
//!   (`crates/srtrelay-sync-frontend-msi-ca`) finds which, before the pages,
//!   and unticks it. Where the clock passes but Windows Time doesn't use
//!   Cloudflare's server, and could, a second checkbox, ticked, offers it.
//! - vMix, then Install: whether Windows opens srtrelay-sync-frontend when
//!   vMix starts, and closes it when vMix closes (AGENTS.md, "Scope"), each
//!   checkbox ticked, as Parker decided, and a note that the auditing they
//!   take fills the Security log faster. Where vMix isn't installed, both are
//!   grayed out, and a note says a repair sets them up once it is. `CheckVMix`
//!   (`crates/srtrelay-sync-frontend-msi-ca`) finds vMix, before the pages,
//!   and unticks a checkbox that was unticked when srtrelay-sync-frontend was
//!   last installed or repaired.
//! - Repair or remove: the clock's checkbox and vMix's two under Repair, and
//!   "Reset time settings (not recommended)" and "Disable auditing (not
//!   recommended)" under Remove.
//! - Progress, then Done, Cancelled or Failed, whose Finish reports how setup
//!   ended to the diagnostics; a confirmation before cancelling; the error
//!   dialog Windows Installer reports through.
//! - Done, after an install or upgrade, has "Open srtrelay-sync-frontend",
//!   ticked, whose Finish opens it (`main.rs`). Not after a repair or a
//!   removal.

use fe_msi_kit::ui::{Ends, Step, Ui, VISIBLE};
use fe_msi_kit::{n, s};

use crate::{
    APPLY_VMIX, CANCELLED, CLOCK_OK, CLOCK_POLICY, CLOSE_WITH_VMIX, CLOUDFLARE_OFFER, DISABLE_AUDITING,
    DISABLE_AUDITING_ACTION, FAILED, FIX_CLOCK, LAUNCH, LAUNCH_FRONTEND, OPEN_WITH_VMIX, PRODUCT, REMOVE_VMIX,
    RESET_CLOCK, USE_CLOUDFLARE, VMIX_EXE,
};

/// The first page of an install.
pub const FIRST: &str = "LicenseDlg";

/// The clock's checkbox.
const KEEP: &str = "&Keep this computer's clock accurate";

/// What a computer that passes the check is told, in Parker's words for
/// ChronoTV's page.
const SUFFICIENT: &str = "The settings on this host are sufficient for precise and accurate timekeeping, so long as the NTP remote is \
     trustworthy.";

/// The warning's first sentence, which the Repair page shows alone.
const TOO_LOOSE: &str = "WARNING: Windows' default time settings are too loose for srtrelay-sync-frontend.";

/// Where the clock fails the check and the checkbox is unticked.
fn warning() -> String {
    format!("NOT {FIX_CLOCK} AND NOT {CLOCK_OK}")
}

/// Where the checkbox is grayed out: setup changes nothing there.
fn grayed() -> String {
    format!("{CLOCK_POLICY} OR {CLOCK_OK}")
}

/// Where Done offers to open the frontend: after an install or upgrade.
const OFFERS_LAUNCH: &str = "NOT Installed";

/// Where vMix isn't installed, as `CheckVMix` found.
fn no_vmix() -> String {
    format!("NOT {VMIX_EXE}")
}

/// Shows `control` only while `condition` holds, starting hidden, as
/// [`Ui::shown_if`] shows a text: for a checkbox.
fn show_only_if(ui: &mut Ui, dialog: &str, control: &str, condition: &str) {
    let row = ui
        .control
        .rows
        .iter_mut()
        .find(|r| r[0].as_deref() == Some(dialog) && r[1].as_deref() == Some(control))
        .unwrap_or_else(|| panic!("{dialog} has no control {control}"));
    let attributes: i32 = row[7].as_deref().and_then(|a| a.parse().ok()).unwrap();
    row[7] = n(attributes & !VISIBLE);
    ui.condition.row(vec![s(dialog), s(control), s("Show"), s(condition)]);
    ui.condition.row(vec![s(dialog), s(control), s("Hide"), s(&format!("NOT ({condition})"))]);
}

/// The pages. `license` and `privacy` are the license and privacy pages'
/// RTF.
pub fn build(license: &str, privacy: &str) -> Ui {
    let mut ui = Ui::new(PRODUCT);

    let step = Step {
        dialog: FIRST,
        title: "License",
        description: "srtrelay-sync-frontend is free software, under this license.",
        back: None,
        next: Some("PrivacyDlg"),
        before: &[],
    };
    let note = "You don't have to accept this license to install or use srtrelay-sync-frontend. It says what you \
                may do when you copy, change or share it.";
    ui.document_page(&step, "LicenseText", license, note);

    let step = Step {
        dialog: "PrivacyDlg",
        title: "Privacy",
        description: "What srtrelay-sync-frontend sends to find and fix problems, and how to turn it off.",
        back: Some(FIRST),
        next: Some("ClockDlg"),
        before: &[],
    };
    let note = "This is srtrelay-sync-frontend's privacy policy, which is installed with it. Nothing on this page \
                changes your computer.";
    ui.document_page(&step, "PrivacyText", privacy, note);

    clock(&mut ui);
    vmix(&mut ui);
    maintenance(&mut ui);
    ui.progress_page();
    // The Cancelled and Failed pages' Finish reports how setup ended, for the
    // diagnostics (`crates/srtrelay-sync-frontend-msi-ca`), then ends it.
    // Done's opens the frontend first where it's ticked.
    let launch = format!("{LAUNCH_FRONTEND} AND {OFFERS_LAUNCH}");
    ui.ends(&Ends {
        installed: "srtrelay-sync-frontend is installed. Open it from the Start menu; while it runs, its icon is in \
                    the notification area.",
        removed: "srtrelay-sync-frontend is removed. Its settings and your sources files are left as they are.",
        finish: &[("DoAction", LAUNCH, &launch), ("EndDialog", "Return", "1")],
        cancelled: Some(CANCELLED),
        failed: Some(FAILED),
    });
    ui.check_box("ExitDlg", "Launch", (20, 126, 330, 14), LAUNCH_FRONTEND, "&Open srtrelay-sync-frontend", None);
    ui.tab_after("ExitDlg", "Finish", "Launch");
    show_only_if(&mut ui, "ExitDlg", "Launch", OFFERS_LAUNCH);
    ui.cancel_dialog();
    ui.error_dialog();

    // What the progress page says during the custom actions.
    ui.action_text
        .row(vec![s("ApplyClock"), s("Setting Windows Time to keep the clock accurate"), None])
        .row(vec![s("ApplyServer"), s("Pointing Windows Time at Cloudflare's time server"), None])
        .row(vec![s("ResetClock"), s("Resetting Windows Time's settings"), None])
        .row(vec![s(APPLY_VMIX), s("Setting up the tasks that open and close srtrelay-sync-frontend with vMix"), None])
        .row(vec![s(REMOVE_VMIX), s("Removing the tasks that open and close srtrelay-sync-frontend with vMix"), None])
        .row(vec![s(DISABLE_AUDITING_ACTION), s("Turning off the auditing of processes"), None]);
    ui
}

/// The clock, then vMix.
fn clock(ui: &mut Ui) {
    let d = "ClockDlg";
    let step = Step {
        dialog: d,
        title: "Clock",
        description: "The frames are only as well timed as this computer's clock.",
        back: Some("PrivacyDlg"),
        next: Some("VMixDlg"),
        before: &[],
    };
    ui.step(&step, "Keep", "Keep");
    ui.text(
        d,
        "Intro",
        (20, 52, 330, 38),
        "srtrelay-sync-frontend holds each frame until this computer's clock, slid back by the clock slide, \
         reaches the time the frame was rendered, so Windows has to keep this clock as accurate as the \
         publishers' are.",
    );
    ui.check_box(d, "Keep", (20, 94, 330, 14), FIX_CLOCK, KEEP, Some("Cloudflare"));
    ui.disabled_if(d, "Keep", &grayed());
    ui.text(
        d,
        "KeepNote",
        (34, 108, 316, 38),
        "Sets Windows Time to Microsoft's high-accuracy settings: it runs all the time, and checks Cloudflare's \
         time server, unless your organization set its own, every 64 seconds. Nothing changes if the clock is \
         kept accurate already.",
    );
    ui.shown_if(
        d,
        "Policy",
        (20, 150, 330, 26),
        "Your organization manages this computer's time settings through Group Policy, so setup can't change \
         them. If the clock isn't kept accurate, your IT department can fix it.",
        CLOCK_POLICY,
    );
    // Where Group Policy's note would be: the offer holds only where the
    // clock passes and Group Policy doesn't set it.
    ui.check_box(d, "Cloudflare", (20, 150, 330, 14), USE_CLOUDFLARE, "&Use Cloudflare's time server", Some("Back"));
    show_only_if(ui, d, "Cloudflare", CLOUDFLARE_OFFER);
    ui.shown_if(
        d,
        "CloudflareNote",
        (34, 164, 316, 14),
        "Windows Time uses another server; Cloudflare's is nearer, so more accurate.",
        CLOUDFLARE_OFFER,
    );
    let warning_text = ui.bold(&format!(
        "{TOO_LOOSE} As Windows ships, Windows Time runs only now and then, and sets the clock as rarely as \
         once a week, so this computer's clock can drift seconds away from the publishers'. The clock slide is \
         then off by as much, and frames can come too late to be lined up."
    ));
    ui.shown_if(d, "Warning", (20, 180, 330, 50), &warning_text, &warning());
    let sufficient = ui.italic(SUFFICIENT);
    ui.shown_if(d, "Sufficient", (20, 180, 330, 26), &sufficient, CLOCK_OK);
}

/// What the auditing the vMix tasks take does to the Security log, as Parker
/// asked the page to say.
const AUDITING: &str = "Each is a scheduled task that runs as Windows logs vMix starting or exiting, so setup turns on \
     Windows' auditing of programs starting and exiting. That fills the Security log faster, so its older events \
     are overwritten sooner; the log's size isn't changed.";

/// vMix, then Install.
fn vmix(ui: &mut Ui) {
    let d = "VMixDlg";
    let step = Step {
        dialog: d,
        title: "vMix",
        description: "srtrelay-sync-frontend can run whenever vMix does.",
        back: Some("ClockDlg"),
        next: None,
        before: &[],
    };
    ui.step(&step, "Open", "Open");
    ui.text(
        d,
        "Intro",
        (20, 52, 330, 26),
        "Windows can open srtrelay-sync-frontend, which starts its sources, when vMix starts, and close it when \
         vMix closes.",
    );
    ui.check_box(
        d,
        "Open",
        (20, 82, 330, 14),
        OPEN_WITH_VMIX,
        "&Open srtrelay-sync-frontend when vMix starts",
        Some("Close"),
    );
    ui.check_box(d, "Close", (20, 98, 330, 14), CLOSE_WITH_VMIX, "&Close it when vMix closes", Some("Back"));
    for control in ["Open", "Close"] {
        ui.disabled_if(d, control, &no_vmix());
    }
    ui.text(d, "Auditing", (20, 118, 330, 40), AUDITING);
    let found = ui.italic(&format!("vMix is installed: [{VMIX_EXE}]"));
    ui.shown_if(d, "Found", (20, 164, 330, 26), &found, VMIX_EXE);
    let missing = ui.bold(
        "vMix isn't installed, so there's nothing to open srtrelay-sync-frontend with. Once it is, repair \
         srtrelay-sync-frontend, from Settings' installed apps, to set this up.",
    );
    ui.shown_if(d, "NoVMix", (20, 164, 330, 40), &missing, &no_vmix());
}

/// Repair or remove, each with its checkboxes and the lines about them.
fn maintenance(ui: &mut Ui) {
    let d = "MaintenanceDlg";
    let [(x, y), (rx, ry)] = ui.maintenance_page_with_room(
        "Puts srtrelay-sync-frontend's files back as installed, with the clock's settings and vMix's tasks as \
         chosen below.",
        "Removes srtrelay-sync-frontend and its vMix tasks. Windows Time and auditing are left alone unless ticked \
         below.",
        66,
    );

    ui.check_box(d, "Keep", (x, y, 240, 14), FIX_CLOCK, KEEP, None);
    ui.tab_after(d, "Repair", "Keep");
    ui.disabled_if(d, "Keep", &grayed());
    // One note under it: Group Policy's, the clock's, or the warning, in up
    // to three lines, which the clock's needs at this width.
    let note = (x, y + 14, 240, 40);
    let policy = "Your organization manages this computer's time settings, so setup can't change them.";
    ui.shown_if(d, "Policy", note, policy, CLOCK_POLICY);
    let sufficient = ui.italic(SUFFICIENT);
    ui.shown_if(d, "Sufficient", note, &sufficient, &format!("{CLOCK_OK} AND NOT {CLOCK_POLICY}"));
    let too_loose = ui.bold(TOO_LOOSE);
    ui.shown_if(d, "Warning", note, &too_loose, &format!("{} AND NOT {CLOCK_POLICY}", warning()));

    // Under the clock's note: vMix's two side by side, where vMix is
    // installed, or a line saying it isn't.
    let vmix_y = y + 56;
    ui.check_box(d, "Open", (x, vmix_y, 118, 14), OPEN_WITH_VMIX, "Open with &vMix", None);
    ui.check_box(d, "Close", (x + 122, vmix_y, 118, 14), CLOSE_WITH_VMIX, "&Close with vMix", None);
    ui.tab_after(d, "Keep", "Open");
    ui.tab_after(d, "Open", "Close");
    for control in ["Open", "Close"] {
        show_only_if(ui, d, control, VMIX_EXE);
    }
    ui.shown_if(d, "NoVMix", (x, vmix_y, 240, 14), "vMix isn't installed, so it has no tasks.", &no_vmix());

    ui.check_box(d, "Reset", (rx, ry, 240, 14), RESET_CLOCK, "Re&set time settings (not recommended)", None);
    ui.tab_after(d, "Remove", "Reset");
    ui.check_box(d, "Disable", (rx, ry + 14, 240, 14), DISABLE_AUDITING, "&Disable auditing (not recommended)", None);
    ui.tab_after(d, "Reset", "Disable");
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use fe_msi_kit::{Cell, Table};

    use super::*;

    fn tables() -> Vec<Table> {
        build("{\\rtf1 x}", "{\\rtf1 y}").into_tables()
    }

    fn rows<'a>(tables: &'a [Table], name: &str) -> &'a [Vec<Cell>] {
        &tables.iter().find(|t| t.name == name).unwrap().rows
    }

    /// One tab cycle a dialog, controls that exist, one change of dialog a
    /// press.
    #[test]
    fn every_dialog_is_well_formed() {
        fe_msi_kit::ui::check(&tables()).unwrap();
    }

    /// A state of the clock and the checkbox: (passes the check, Group Policy
    /// manages it, ticked, Cloudflare's server offered).
    type State = (bool, bool, bool, bool);

    /// vMix's controls under Repair, the line under the clock's.
    const VMIX_LINE: [&str; 3] = ["Close", "NoVMix", "Open"];

    /// Which of a dialog's notes and offers show in a state, as Windows
    /// Installer would evaluate their conditions, but for vMix's.
    fn shown(tables: &[Table], dialog: &str, (ok, policy, ticked, offer): State) -> Vec<String> {
        let values =
            BTreeMap::from([(CLOCK_OK, ok), (CLOCK_POLICY, policy), (FIX_CLOCK, ticked), (CLOUDFLARE_OFFER, offer)]);
        shown_with(tables, dialog, &values).into_iter().filter(|c| !VMIX_LINE.contains(&c.as_str())).collect()
    }

    /// Which of a dialog's controls show with the properties `values`, where
    /// vMix is installed unless they say it isn't.
    fn shown_with(tables: &[Table], dialog: &str, values: &BTreeMap<&str, bool>) -> Vec<String> {
        let values: BTreeMap<&str, bool> = [(VMIX_EXE, true)].into_iter().chain(values.clone()).collect();
        let mut shown: Vec<String> = rows(tables, "ControlCondition")
            .iter()
            .filter(|r| r[0].as_deref() == Some(dialog) && r[2].as_deref() == Some("Show"))
            .filter(|r| evaluate(r[3].as_deref().unwrap(), &values))
            .map(|r| r[1].clone().unwrap())
            .collect();
        shown.sort();
        shown
    }

    /// The clock page shows what ChronoTV's does, and its Hide conditions
    /// are its Show conditions' opposites.
    #[test]
    fn the_clock_page_says_what_the_clock_needs() {
        let tables = tables();
        // A state, and the notes it shows. Where the clock passes, the
        // checkbox stays ticked; where Group Policy keeps it from passing,
        // CheckClock has unticked it. Cloudflare's server is offered only
        // where the clock passes and Group Policy doesn't set it.
        let cases: [(State, &[&str]); 6] = [
            ((false, false, true, false), &[]),
            ((false, false, false, false), &["Warning"]),
            ((true, false, true, false), &["Sufficient"]),
            ((true, false, true, true), &["Cloudflare", "CloudflareNote", "Sufficient"]),
            // The warning stays.
            ((false, true, false, false), &["Policy", "Warning"]),
            ((true, true, true, false), &["Policy", "Sufficient"]),
        ];
        for (state, expected) in cases {
            assert_eq!(shown(&tables, "ClockDlg", state), expected, "{state:?}");
        }
        for r in rows(&tables, "ControlCondition").iter().filter(|r| r[2].as_deref() == Some("Show")) {
            let hide = rows(&tables, "ControlCondition")
                .iter()
                .find(|h| h[0] == r[0] && h[1] == r[1] && h[2].as_deref() == Some("Hide"))
                .unwrap();
            assert_eq!(hide[3], Some(format!("NOT ({})", r[3].as_deref().unwrap())));
        }
    }

    /// Under Repair, at most one line at a time, in the one place.
    #[test]
    fn the_repair_page_has_one_line_at_a_time() {
        let tables = tables();
        for state in (0..16).map(|i| (i & 1 != 0, i & 2 != 0, i & 4 != 0, i & 8 != 0)) {
            let shown = shown(&tables, "MaintenanceDlg", state);
            assert!(shown.len() <= 1, "{state:?}: {shown:?}");
        }
        assert_eq!(shown(&tables, "MaintenanceDlg", (false, false, false, false)), ["Warning"]);
    }

    /// The vMix page's checkboxes are grayed out, with a note, where vMix
    /// isn't installed, and Repair's are hidden there, with a line in their
    /// place; both pages' set the same properties.
    #[test]
    fn the_vmix_checkboxes_need_vmix() {
        let tables = tables();
        let conditions = rows(&tables, "ControlCondition");
        for found in [true, false] {
            // A clock that passes, whose line is the Sufficient note.
            let values = BTreeMap::from([
                (VMIX_EXE, found),
                (CLOCK_OK, true),
                (CLOCK_POLICY, false),
                (FIX_CLOCK, true),
                (CLOUDFLARE_OFFER, false),
            ]);
            let page = shown_with(&tables, "VMixDlg", &values);
            assert_eq!(page, if found { ["Found"] } else { ["NoVMix"] }, "{found}");
            let mut repair = shown_with(&tables, "MaintenanceDlg", &values);
            repair.retain(|c| VMIX_LINE.contains(&c.as_str()));
            let expected: &[&str] = if found { &["Close", "Open"] } else { &["NoVMix"] };
            assert_eq!(repair, expected, "{found}");
            for control in ["Open", "Close"] {
                let disable = conditions
                    .iter()
                    .find(|r| r[0] == s("VMixDlg") && r[1] == s(control) && r[2] == s("Disable"))
                    .unwrap();
                assert_eq!(evaluate(disable[3].as_deref().unwrap(), &values), !found, "{control}");
            }
        }
        let control = rows(&tables, "Control");
        for d in ["VMixDlg", "MaintenanceDlg"] {
            for (name, property) in [("Open", OPEN_WITH_VMIX), ("Close", CLOSE_WITH_VMIX)] {
                let row = control.iter().find(|r| r[0] == s(d) && r[1] == s(name)).unwrap();
                assert_eq!(row[8].as_deref(), Some(property), "{d} {name}");
            }
        }
        let disable = control.iter().find(|r| r[0] == s("MaintenanceDlg") && r[1] == s("Disable")).unwrap();
        assert_eq!(disable[8].as_deref(), Some(DISABLE_AUDITING));
    }

    /// The offer's checkbox starts hidden, as a note shown under a condition
    /// does, and sets its property, ticked by default (`main.rs`).
    #[test]
    fn the_offer_starts_hidden() {
        let tables = tables();
        let control = rows(&tables, "Control")
            .iter()
            .find(|r| r[0].as_deref() == Some("ClockDlg") && r[1].as_deref() == Some("Cloudflare"))
            .unwrap();
        let attributes: i32 = control[7].as_deref().unwrap().parse().unwrap();
        assert_eq!(attributes & VISIBLE, 0);
        assert_eq!(control[8].as_deref(), Some(USE_CLOUDFLARE));
    }

    /// Done's "Open srtrelay-sync-frontend" starts hidden, shows after an
    /// install or upgrade, and sets its property; Finish opens the frontend
    /// where it's ticked there, then ends setup.
    #[test]
    fn done_offers_to_open_the_frontend() {
        let tables = tables();
        let control = rows(&tables, "Control")
            .iter()
            .find(|r| r[0].as_deref() == Some("ExitDlg") && r[1].as_deref() == Some("Launch"))
            .unwrap();
        let attributes: i32 = control[7].as_deref().unwrap().parse().unwrap();
        assert_eq!(attributes & VISIBLE, 0);
        assert_eq!(control[8].as_deref(), Some(LAUNCH_FRONTEND));
        let show = rows(&tables, "ControlCondition")
            .iter()
            .find(|r| r[0].as_deref() == Some("ExitDlg") && r[1].as_deref() == Some("Launch") && r[2] == s("Show"))
            .unwrap();
        assert_eq!(show[3], s("NOT Installed"));
        let finish: Vec<_> = rows(&tables, "ControlEvent")
            .iter()
            .filter(|r| r[0].as_deref() == Some("ExitDlg") && r[1].as_deref() == Some("Finish"))
            .map(|r| (r[2].clone().unwrap(), r[3].clone().unwrap(), r[4].clone().unwrap(), r[5].clone().unwrap()))
            .collect();
        let launch = format!("{LAUNCH_FRONTEND} AND NOT Installed");
        assert_eq!(
            finish,
            [
                ("DoAction".into(), LAUNCH.into(), launch, "1".into()),
                ("EndDialog".into(), "Return".into(), "1".into(), "2".into())
            ]
        );
    }

    /// Both pages gray the checkbox out where the clock passes or Group
    /// Policy manages it, and only there.
    #[test]
    fn the_checkbox_is_grayed_out_where_setup_changes_nothing() {
        let tables = tables();
        for d in ["ClockDlg", "MaintenanceDlg"] {
            let disable = rows(&tables, "ControlCondition").iter().find(|r| {
                r[0].as_deref() == Some(d) && r[1].as_deref() == Some("Keep") && r[2].as_deref() == Some("Disable")
            });
            let condition = disable.and_then(|r| r[3].as_deref()).unwrap_or_else(|| panic!("{d}"));
            for (ok, policy) in [(false, false), (true, false), (false, true), (true, true)] {
                let values = BTreeMap::from([(CLOCK_OK, ok), (CLOCK_POLICY, policy)]);
                assert_eq!(evaluate(condition, &values), ok || policy, "{d} {ok} {policy}");
            }
        }
    }

    /// Enough of Windows Installer's condition syntax for these tests:
    /// properties, `NOT`, `AND`, `OR` and parentheses, `NOT` binding
    /// tightest and `AND` before `OR`.
    fn evaluate(condition: &str, values: &BTreeMap<&str, bool>) -> bool {
        let spaced = condition.replace('(', " ( ").replace(')', " ) ");
        let tokens: Vec<&str> = spaced.split_whitespace().collect();
        fn or(t: &[&str], i: &mut usize, v: &BTreeMap<&str, bool>) -> bool {
            let mut x = and(t, i, v);
            while t.get(*i) == Some(&"OR") {
                *i += 1;
                x |= and(t, i, v);
            }
            x
        }
        fn and(t: &[&str], i: &mut usize, v: &BTreeMap<&str, bool>) -> bool {
            let mut x = not(t, i, v);
            while t.get(*i) == Some(&"AND") {
                *i += 1;
                x &= not(t, i, v);
            }
            x
        }
        fn not(t: &[&str], i: &mut usize, v: &BTreeMap<&str, bool>) -> bool {
            *i += 1;
            match t[*i - 1] {
                "NOT" => !not(t, i, v),
                "(" => {
                    let x = or(t, i, v);
                    assert_eq!(t[*i], ")");
                    *i += 1;
                    x
                }
                name => *v.get(name).unwrap_or_else(|| panic!("no value for {name}")),
            }
        }
        let mut i = 0;
        let x = or(&tokens, &mut i, values);
        assert_eq!(i, tokens.len(), "{condition}");
        x
    }
}
