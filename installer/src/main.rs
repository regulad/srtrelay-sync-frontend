// SPDX-License-Identifier: AGPL-3.0-or-later
//! srtrelay-sync-frontend-msi: builds srtrelay-sync-frontend's Windows
//! Installer package, for winget as `Regulad.srtrelay-sync-frontend`, as
//! ChronoTV's, beamdump's and Koala's are built: with Windows' own tools
//! only, the Windows Installer API (`msi.dll`) writing the database and
//! `makecab` packing the files, through `fe-msi-kit`.
//!
//! ```text
//! cargo run -p srtrelay-sync-frontend-msi [-- --no-build] [--out PATH]
//! cargo run -p srtrelay-sync-frontend-msi -- winget --msi MSI --url URL [--out DIR]
//! ```
//!
//! First it builds what the package installs, as beamdump's builder does,
//! unless `--no-build` says it's built already:
//! - the frontend, `srtrelay-sync-frontend.exe`, as CI does
//!   (`.github/workflows/check.yml`): `go generate ./...`, then `go build`
//!   with `GOAMD64=v3` and `-H windowsgui`, into `target/msi/frontend`. Its
//!   diagnostics send only where the DSN is built in ([`dsns`]), and name a
//!   tag's build `production` ([`frontend_ldflags`]);
//! - the custom actions' DLL (`crates/srtrelay-sync-frontend-msi-ca`), for
//!   `x86_64-pc-windows-msvc` with the C runtime linked in and no `target-cpu`
//!   (`CARGO_ENCODED_RUSTFLAGS`, which replaces `.cargo/config.toml`'s
//!   x86-64-v3): Windows Installer loads it as the frontend is removed too,
//!   and on processors without AVX2, where it refuses the install. Its
//!   diagnostics name the release ([`release`]), and send only where the DSN
//!   is built in, as for the frontend (PRIVACY.md: a build from source sends
//!   nothing).
//!
//! The DSNs are built in for a tag's build on GitHub (`GITHUB_REF_TYPE` is
//! `tag`), a release's, and for a trial, with
//! `SRTRELAY_SYNC_FRONTEND_DIAGNOSTICS=1` in the environment, as ChronoTV's
//! and Warlock's are ([`dsns`]).
//!
//! Then it packages them as
//! `target/msi/srtrelay-sync-frontend-<version>-x64.msi`, the version the
//! frontend's own, its release's date (AGENTS.md, "Scope"), from its version
//! resource's `ProductVersion` text. Windows Installer can't hold a year in
//! its version, so the package's ProductVersion is fe-msi-kit's
//! `date_product_version` of it, `26.12.1301` for `2026.12.13_1`, which
//! Settings' installed apps show. The version itself is the package's
//! [`VERSION_PROPERTY`]. It installs, for every user of the computer, into
//! `C:\Program Files\srtrelay-sync-frontend`:
//! - `srtrelay-sync-frontend.exe`, with a shortcut to it in the Start menu,
//!   as Koala's package makes one;
//! - the license, `LICENSE.md`;
//! - the privacy policy, `PRIVACY.md`, which the pages show too, and which
//!   winget's manifests link as of the release's tag;
//! - the third-party notices, `THIRD-PARTY-NOTICES.txt`, written as it
//!   packages ([`notices`]).
//!
//! It installs only on an x86-64 PC whose processor has AVX2, which the
//! frontend is compiled for (`GOAMD64=v3`), as the custom actions'
//! `CheckProcessor` finds. It needs nothing else installed, so the manifests
//! [`winget`] writes have no dependencies: the custom actions link the C
//! runtime in, and the frontend is a Go program. A newer version replaces an
//! older one, and a rebuild of the same version replaces itself; an older one
//! won't install over a newer one. Removing it leaves the frontend's settings and sources
//! files, in `%LOCALAPPDATA%` and wherever the operator saved them.
//!
//! **A running copy** quits before its file is replaced or removed: the
//! custom actions' `QuitFrontend`, just before `InstallValidate`, asks it to,
//! as `--quit` does, and waits for it.
//!
//! **The clock** (AGENTS.md, "Scope", and ChronoTV's, "Keeping the clock
//! accurate"): the custom actions check the clock before the pages, and, with
//! "Keep this computer's clock accurate" ticked, as it is by default, make
//! Windows Time keep it accurate at install and repair, unless it passes the
//! check already or Group Policy manages it. Silent installs take that
//! default too; `FIXCLOCK=""` on msiexec's command line leaves the clock
//! alone. Removing with "Reset time settings (not recommended)" ticked
//! (`RESETCLOCK=1`) resets Windows Time's settings.
//!
//! **vMix** (AGENTS.md, "Scope"): with "Open srtrelay-sync-frontend when
//! vMix starts" and "Close it when vMix closes" ticked, as they are by
//! default (`OPENWITHVMIX`, `CLOSEWITHVMIX`), the custom actions register a
//! scheduled task for each, and turn on the auditing of processes starting or
//! exiting that triggers it, at install, repair and upgrade; an unticked one's
//! task is deleted. Where vMix isn't installed, nothing changes. A repair or
//! upgrade unticks a checkbox that was unticked before, a silent one too.
//! Removing deletes the tasks; with "Disable auditing (not recommended)"
//! ticked (`DISABLEAUDITING=1`), it turns that auditing off.
//!
//! Started by hand, it shows its own pages ([`ui`]); silent installs show
//! none. After an install or upgrade, its Done page offers to open the
//! frontend, ticked ([`LAUNCH_FRONTEND`]): its Finish starts it ([`LAUNCH`])
//! without waiting for it, as the user who started setup.

mod license;
mod notices;
mod ui;

use std::path::{Path, PathBuf};
use std::process::Command;

use fe_msi_kit::winget::{self, Manifest};
use fe_msi_kit::{
    Architecture, CA_CONTINUE, CA_DEFERRED, CA_DLL, CA_NO_IMPERSONATE, COMPONENT_64BIT, Database, Payload, Result,
    Summary, Table, UPGRADE_MAX_INCLUSIVE, UPGRADE_MIGRATE_FEATURES, UPGRADE_ONLY_DETECT, date_product_version,
    file_table, media_table, n, new_guid, package_properties, s, schema, sequence, version_string, with_sizes,
};

// GUIDs that never change, each generated with PowerShell 7.6.11's
// `[guid]::NewGuid()` on 2026-12-13, while writing this builder.
// - The upgrade code ties every version together: Windows Installer finds an
//   installed one to replace by it.
// - A component's GUID is how Windows Installer counts that component
//   across versions and products, so each stays with its key file's path
//   for good. A new file that isn't one of these goes in a new component
//   with a new GUID, generated the same way and noted here.
// The product code and package code are new for every build (`new_guid`).
const UPGRADE_CODE: &str = "{0C9D541F-2669-4B2F-981A-7E513E285578}";
/// Key file `srtrelay-sync-frontend.exe`, with the Start menu's shortcut.
const COMPONENT_FRONTEND: &str = "{E45B6F43-C8F1-4C79-A60E-B191C806C4EB}";
/// Key file `LICENSE.md`.
const COMPONENT_LICENSE: &str = "{F9691E87-C609-4043-B2BE-9A0E0C8DB035}";
/// Key file `PRIVACY.md`.
const COMPONENT_PRIVACY: &str = "{32EC7F02-C745-4FF3-B500-561DB2628252}";
/// Key file `THIRD-PARTY-NOTICES.txt` ([`notices`]).
const COMPONENT_NOTICES: &str = "{E96964A8-7E28-4E8E-9FDD-3A34A6E41A22}";

/// The frontend's file, as `go build` names it, which the custom actions'
/// `QuitFrontend` waits on by name (`IMAGE_NAME` in its `frontend.rs`).
const FRONTEND: &str = "srtrelay-sync-frontend.exe";
/// Its `short|long` name: the long name isn't a valid short one.
const FRONTEND_NAME: &str = "SRTSYNC.EXE|srtrelay-sync-frontend.exe";

/// Done's "Open srtrelay-sync-frontend", ticked by default.
pub const LAUNCH_FRONTEND: &str = "LAUNCHFRONTEND";
/// The custom action that opens the frontend, which Done's Finish runs.
pub const LAUNCH: &str = "LaunchFrontend";
/// Custom action type 34, `msidbCustomActionTypeExe` +
/// `msidbCustomActionTypeDirectory`: an EXE run with a Directory entry as its
/// working directory (Microsoft Learn, "Custom Action Type 34"), for which
/// fe-msi-kit has no constant.
const CA_EXE_IN_DIRECTORY: i32 = 34;
/// `msidbCustomActionTypeAsync`: with [`CA_CONTINUE`], an EXE that setup
/// doesn't wait for, which runs on after setup ends (Microsoft Learn,
/// "Custom Action Return Processing Options").
const CA_ASYNC: i32 = 128;

/// Set by `CheckProcessor` when this is an x86-64 PC, not an Arm PC running
/// setup under emulation.
const X64_FOUND: &str = "X64FOUND";
/// Set by `CheckProcessor` when the processor has AVX2, or an Arm PC's
/// emulation of one does.
const AVX2_FOUND: &str = "AVX2FOUND";

/// "Keep this computer's clock accurate", ticked by default.
pub const FIX_CLOCK: &str = "FIXCLOCK";
/// "Reset time settings (not recommended)", on removal.
pub const RESET_CLOCK: &str = "RESETCLOCK";
/// Set by `CheckClock` when the clock passes the check.
pub const CLOCK_OK: &str = "CLOCKOK";
/// Set by `CheckClock` when Group Policy manages Windows Time.
pub const CLOCK_POLICY: &str = "CLOCKPOLICY";
/// Set by `CheckClock` where the clock passes but Windows Time could use
/// Cloudflare's server and doesn't (`server_offered` in
/// `crates/srtrelay-sync-frontend-timesync`).
pub const CLOUDFLARE_OFFER: &str = "CLOUDFLAREOFFER";
/// "Use Cloudflare's time server", the offer's checkbox, ticked by default.
pub const USE_CLOUDFLARE: &str = "USECLOUDFLARE";

/// "Open srtrelay-sync-frontend when vMix starts" and "Close it when vMix
/// closes", ticked by default.
pub const OPEN_WITH_VMIX: &str = "OPENWITHVMIX";
pub const CLOSE_WITH_VMIX: &str = "CLOSEWITHVMIX";
/// Set by `CheckVMix` to vMix's program, where vMix is installed.
pub const VMIX_EXE: &str = "VMIXEXE";
/// "Disable auditing (not recommended)", on removal.
pub const DISABLE_AUDITING: &str = "DISABLEAUDITING";
/// The custom actions that find vMix, apply the vMix checkboxes, remove the
/// tasks, and turn the auditing off.
const CHECK_VMIX: &str = "CheckVMix";
pub const APPLY_VMIX: &str = "ApplyVMix";
pub const REMOVE_VMIX: &str = "RemoveVMix";
pub const DISABLE_AUDITING_ACTION: &str = "DisableAuditing";
/// The custom action that gives ApplyVMix the checkboxes and the frontend's
/// path, as its CustomActionData: each checkbox's property, `1` or empty,
/// then the path, joined by `|` (`Choices` in the custom actions'
/// `vmix.rs`).
const SET_APPLY_VMIX: &str = "SetApplyVMix";
/// Custom action type 51, `msidbCustomActionTypeTextData` +
/// `msidbCustomActionTypeProperty`: sets the property its Source names to
/// its Target, formatted (Microsoft Learn, "Custom Action Type 51"), for
/// which fe-msi-kit has no constant.
const CA_SET_PROPERTY: i32 = 51;
/// Where the InstallUISequence didn't run, which it does at full and reduced
/// UI only (Microsoft Learn, "InstallUISequence Table"): a basic or silent
/// install, such as winget's.
const NO_UI_SEQUENCE: &str = "UILevel < 4";

/// The property recording the frontend's version, for winget's manifests:
/// the ProductVersion can't be it (`date_product_version`), as ChronoTV's
/// `ChronoTVVersion` records ChronoTV's.
const VERSION_PROPERTY: &str = "SrtrelaySyncFrontendVersion";

/// As ChronoTV's, Koala's and Warlock's packages' publisher.
const MANUFACTURER: &str = "Regulad";
const PRODUCT: &str = "srtrelay-sync-frontend";
/// The winget package, which 30rock's manifests depend on.
const PACKAGE: &str = "Regulad.srtrelay-sync-frontend";
const REPOSITORY: &str = "https://github.com/regulad/srtrelay-sync-frontend";
const DESCRIPTION: &str = "Lines up SRT streams by when their frames were rendered, and relays them to vMix";
const CABINET: &str = "frontend.cab";
/// The custom actions' DLL, in the Binary table.
const CUSTOM_ACTIONS: &str = "FrontendCustomActions";
/// Cargo's name for the library of `srtrelay-sync-frontend-msi-ca`.
const CUSTOM_ACTIONS_DLL: &str = "srtrelay_sync_frontend_msi_ca.dll";
/// The target the custom actions are built for: given, so that Cargo builds
/// them apart from the workspace's own builds, whose flags differ.
const CUSTOM_ACTIONS_TARGET: &str = "x86_64-pc-windows-msvc";
/// How setup ended, for the diagnostics (`crates/srtrelay-sync-frontend-msi-ca`):
/// the custom actions' entry points, which `ui` names too.
pub const FINISHED: &str = "Finished";
pub const FAILED: &str = "Failed";
pub const CANCELLED: &str = "Cancelled";
/// The custom action that quits a running copy.
const QUIT: &str = "QuitFrontend";
/// An install without the full UI (`UILevel` 5), whose own pages report how
/// it ended: silent (2), basic (3) or reduced (4).
const NO_FULL_UI: &str = "UILevel < 5";

/// The repository.
fn root() -> PathBuf {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    // Without the `\\?\` prefix canonicalize adds, which makecab can't read.
    let root = root.canonicalize().unwrap_or(root);
    PathBuf::from(root.to_string_lossy().trim_start_matches(r"\\?\"))
}

/// Cargo's folder for what it builds, the workspace's, at the repository's
/// root: the package goes there too, and what's written on the way to it.
fn target(root: &Path) -> PathBuf {
    root.join("target")
}

/// A File key from a file's name: Windows Installer's identifiers take no
/// hyphens.
fn file_key(file_name: &str) -> String {
    file_name.replace('-', "_")
}

/// Every table, filled in. `version` is the frontend's, and
/// `product_version` the package's, mapped from it; `license` and `privacy`
/// the license and privacy pages' RTF.
fn tables(
    (version, product_version): (&str, &str),
    product_code: &str,
    (license, privacy): (&str, &str),
    files: &[(Payload, u64)],
) -> Vec<Table> {
    let ui = ui::build(license, privacy);
    let ui_properties = ui.properties();
    let mut all = ui.into_tables();

    let mut property = schema::property();
    // Set in the UI (FindRelatedProducts, the checkboxes, CheckVMix), used by
    // the elevated part: VMIXEXE only by the diagnostics of how setup ended.
    let secure = format!(
        "OLDERFOUND;NEWERFOUND;{FIX_CLOCK};{USE_CLOUDFLARE};{RESET_CLOCK};{OPEN_WITH_VMIX};{CLOSE_WITH_VMIX};\
         {DISABLE_AUDITING};{VMIX_EXE}"
    );
    for (k, v) in [
        (VERSION_PROPERTY, version),
        ("ProductCode", product_code),
        ("UpgradeCode", UPGRADE_CODE),
        ("ProductName", PRODUCT),
        ("ProductVersion", product_version),
        ("Manufacturer", MANUFACTURER),
        ("ProductLanguage", "1033"),
        ("ALLUSERS", "1"),
        // ARPNOMODIFY is left unset, as ChronoTV's: Settings' Modify opens
        // Repair, whose page has the clock's checkbox.
        ("ARPCOMMENTS", DESCRIPTION),
        ("ARPURLINFOABOUT", REPOSITORY),
        (FIX_CLOCK, "1"),
        (USE_CLOUDFLARE, "1"),
        (OPEN_WITH_VMIX, "1"),
        (CLOSE_WITH_VMIX, "1"),
        (LAUNCH_FRONTEND, "1"),
        ("SecureCustomProperties", &secure),
    ] {
        property.row(vec![s(k), s(v)]);
    }
    for (k, v) in &ui_properties {
        property.row(vec![s(k), s(v)]);
    }
    all.push(property);

    // C:\Program Files\srtrelay-sync-frontend, and the Start menu of every
    // user. Short names only count where long names don't.
    let mut directory = schema::directory();
    directory
        .row(vec![s("TARGETDIR"), None, s("SourceDir")])
        .row(vec![s("ProgramFiles64Folder"), s("TARGETDIR"), s(".")])
        .row(vec![s("INSTALLDIR"), s("ProgramFiles64Folder"), s("SRTSYNC|srtrelay-sync-frontend")])
        .row(vec![s("ProgramMenuFolder"), s("TARGETDIR"), s(".")]);
    all.push(directory);

    let components = [
        ("Frontend", COMPONENT_FRONTEND, file_key(FRONTEND)),
        ("License", COMPONENT_LICENSE, "LICENSE.md".to_string()),
        ("Privacy", COMPONENT_PRIVACY, "PRIVACY.md".to_string()),
        ("Notices", COMPONENT_NOTICES, file_key(notices::FILE)),
    ];
    let mut component = schema::component();
    for (name, guid, key) in &components {
        component.row(vec![s(name), s(guid), s("INSTALLDIR"), n(COMPONENT_64BIT), None, s(key)]);
    }
    all.push(component);

    let mut feature = schema::feature();
    feature.row(vec![s("Frontend"), None, s(PRODUCT), s(DESCRIPTION), n(1), n(1), s("INSTALLDIR"), n(0)]);
    all.push(feature);

    let mut feature_components = schema::feature_components();
    for (name, ..) in &components {
        feature_components.row(vec![s("Frontend"), s(name)]);
    }
    all.push(feature_components);

    all.push(file_table(files));
    all.push(media_table(CABINET, files.len()));
    // The custom actions' DLL; Database::binary adds its row.
    all.push(schema::binary());

    // Not advertised, as Koala's: it starts the file itself.
    let mut shortcut = schema::shortcut();
    shortcut.row(vec![
        s("FrontendShortcut"),
        s("ProgramMenuFolder"),
        s(&format!("SRTSYNC|{PRODUCT}")),
        s("Frontend"),
        s(&format!("[#{}]", file_key(FRONTEND))),
        None,
        s(DESCRIPTION),
        None,
        None,
        None,
        None,
        s("INSTALLDIR"),
        None,
        None,
        None,
        None,
    ]);
    all.push(shortcut);

    let mut custom_action = schema::custom_action();
    let elevated = CA_DLL | CA_DEFERRED | CA_NO_IMPERSONATE;
    for (action, kind) in [
        ("CheckProcessor", CA_DLL),
        ("CheckClock", CA_DLL),
        (CHECK_VMIX, CA_DLL),
        (QUIT, CA_DLL),
        ("ApplyClock", elevated),
        ("ApplyServer", elevated),
        ("ResetClock", elevated),
        (APPLY_VMIX, elevated),
        (REMOVE_VMIX, elevated),
        (DISABLE_AUDITING_ACTION, elevated),
    ] {
        custom_action.row(vec![s(action), n(kind), s(CUSTOM_ACTIONS), s(action), None]);
    }
    // ApplyVMix's CustomActionData, as `Choices::read` in the custom actions'
    // `vmix.rs` reads it.
    custom_action.row(vec![
        s(SET_APPLY_VMIX),
        n(CA_SET_PROPERTY),
        s(APPLY_VMIX),
        s(&format!("[{OPEN_WITH_VMIX}]|[{CLOSE_WITH_VMIX}]|[#{}]", file_key(FRONTEND))),
        None,
    ]);
    // Their return value isn't checked: a report never fails setup.
    for action in [FINISHED, FAILED, CANCELLED] {
        custom_action.row(vec![s(action), n(CA_DLL | CA_CONTINUE), s(CUSTOM_ACTIONS), s(action), None]);
    }
    custom_action.row(vec![
        s(LAUNCH),
        n(CA_EXE_IN_DIRECTORY | CA_CONTINUE | CA_ASYNC),
        s("INSTALLDIR"),
        s(&format!("\"[INSTALLDIR]{FRONTEND}\"")),
        None,
    ]);
    all.push(custom_action);

    let mut upgrade = schema::upgrade();
    upgrade
        // Up to and including this version: replaced.
        .row(vec![
            s(UPGRADE_CODE),
            None,
            s(product_version),
            None,
            n(UPGRADE_MIGRATE_FEATURES | UPGRADE_MAX_INCLUSIVE),
            None,
            s("OLDERFOUND"),
        ])
        // Newer: only noticed, to refuse the install.
        .row(vec![s(UPGRADE_CODE), s(product_version), None, None, n(UPGRADE_ONLY_DETECT), None, s("NEWERFOUND")]);
    all.push(upgrade);

    // Neither of the processor's is needed to repair or remove it, and only
    // one is about the processor: on an Arm PC, the first, whatever its
    // emulation offers.
    let mut launch = schema::launch_condition();
    launch
        .row(vec![s("VersionNT64"), s(&format!("{PRODUCT} needs 64-bit Windows."))])
        .row(vec![s("NOT NEWERFOUND"), s(&format!("A newer version of {PRODUCT} is already installed."))])
        .row(vec![
            s(&format!("Installed OR {X64_FOUND}")),
            s(&format!("{PRODUCT} runs on x86-64 (Intel or AMD) PCs, and this one has an Arm processor.")),
        ])
        .row(vec![
            s(&format!("Installed OR {AVX2_FOUND} OR NOT {X64_FOUND}")),
            s(&format!("{PRODUCT} needs a processor with AVX2, and this one doesn't have it.")),
        ]);
    all.push(launch);

    let ui_sequence: Vec<(&str, Option<&str>, i32)> = [
        ("FindRelatedProducts", None, 25),
        ("AppSearch", None, 50),
        // In both sequences: silent installations skip this one.
        ("CheckProcessor", None, 75),
        ("LaunchConditions", None, 100),
        // After LaunchConditions, before the pages, which show what they found.
        ("CheckClock", None, 150),
        (CHECK_VMIX, None, 160),
        ("CostInitialize", None, 800),
        ("FileCost", None, 900),
        ("CostFinalize", None, 1000),
        ("MigrateFeatureStates", None, 1200),
        ("ExecuteAction", None, 1300),
    ]
    .into_iter()
    .chain(fe_msi_kit::ui::sequence(ui::FIRST))
    .collect();
    all.push(sequence("InstallUISequence", &ui_sequence));
    let apply = format!("{FIX_CLOCK} AND NOT REMOVE~=\"ALL\"");
    // At install or upgrade, where the Clock page offers it; not at repair,
    // whose page doesn't.
    let server = format!("{USE_CLOUDFLARE} AND NOT Installed");
    // Not when an upgrade removes the old version.
    let removing = "REMOVE~=\"ALL\" AND NOT UPGRADINGPRODUCTCODE";
    let reset = format!("{RESET_CLOCK} AND {removing}");
    // At install, repair and upgrade, whichever is ticked: ApplyVMix deletes
    // the task of a checkbox that isn't.
    let apply_vmix = "NOT REMOVE~=\"ALL\"";
    let disable_auditing = format!("{DISABLE_AUDITING} AND {removing}");
    all.push(sequence(
        "InstallExecuteSequence",
        &[
            ("FindRelatedProducts", None, 25),
            ("AppSearch", None, 50),
            ("CheckProcessor", None, 75),
            ("LaunchConditions", None, 100),
            // Only where the pages' sequence didn't run it: here, it would
            // untick what the operator ticked there.
            (CHECK_VMIX, Some(NO_UI_SEQUENCE), 160),
            ("ValidateProductID", None, 700),
            ("CostInitialize", None, 800),
            ("FileCost", None, 900),
            ("CostFinalize", None, 1000),
            ("MigrateFeatureStates", None, 1200),
            // Before InstallValidate, which would otherwise find the running
            // copy holding its file; immediate, so in the session of the user
            // who started setup, where `--quit`'s event is.
            (QUIT, None, 1390),
            ("InstallValidate", None, 1400),
            ("InstallInitialize", None, 1500),
            ("ProcessComponents", None, 1600),
            ("UnpublishFeatures", None, 1800),
            ("RemoveShortcuts", None, 3200),
            ("RemoveFiles", None, 3500),
            ("RemoveFolders", None, 3600),
            ("CreateFolders", None, 3700),
            ("InstallFiles", None, 4000),
            ("CreateShortcuts", None, 4500),
            ("RegisterUser", None, 6000),
            ("RegisterProduct", None, 6100),
            ("PublishFeatures", None, 6300),
            ("PublishProduct", None, 6400),
            // The old version goes after the new is in, as ChronoTV's and
            // Koala's do: a component both have keeps its files.
            ("InstallExecute", None, 6500),
            ("RemoveExistingProducts", None, 6550),
            // Last, so that nothing after it can roll the install back
            // (crates/srtrelay-sync-frontend-msi-ca).
            ("ResetClock", Some(&reset), 6580),
            ("ApplyClock", Some(&apply), 6590),
            // After ApplyClock, which gives a clock that fails Cloudflare's
            // server itself.
            ("ApplyServer", Some(&server), 6595),
            // Immediate, as it's sequenced, and then ApplyVMix, deferred,
            // with what it set.
            (SET_APPLY_VMIX, Some(apply_vmix), 6596),
            (APPLY_VMIX, Some(apply_vmix), 6597),
            (REMOVE_VMIX, Some(removing), 6598),
            (DISABLE_AUDITING_ACTION, Some(&disable_auditing), 6599),
            ("InstallFinalize", None, 6600),
            // How it ended, for the diagnostics, as ChronoTV's: finished,
            // whatever the UI; with no full UI, failed or cancelled as the
            // ending actions (with one, the Failed and Cancelled pages' Finish
            // reports it, `ui`).
            (FINISHED, None, 6650),
            (CANCELLED, Some(NO_FULL_UI), -2),
            (FAILED, Some(NO_FULL_UI), -3),
        ],
    ));
    all.push(sequence(
        "AdminUISequence",
        &[
            ("CostInitialize", None, 800),
            ("FileCost", None, 900),
            ("CostFinalize", None, 1000),
            ("ExecuteAction", None, 1300),
        ],
    ));
    all.push(sequence(
        "AdminExecuteSequence",
        &[
            ("CostInitialize", None, 800),
            ("FileCost", None, 900),
            ("CostFinalize", None, 1000),
            ("InstallValidate", None, 1400),
            ("InstallInitialize", None, 1500),
            ("InstallAdminPackage", None, 3900),
            ("InstallFiles", None, 4000),
            ("InstallFinalize", None, 6600),
        ],
    ));
    all.push(sequence(
        "AdvtExecuteSequence",
        &[
            ("CostInitialize", None, 800),
            ("CostFinalize", None, 1000),
            ("InstallValidate", None, 1400),
            ("InstallInitialize", None, 1500),
            ("CreateShortcuts", None, 4500),
            ("PublishFeatures", None, 6300),
            ("PublishProduct", None, 6400),
            ("InstallFinalize", None, 6600),
        ],
    ));
    all
}

/// The version of the frontend at `exe`, from its version resource's
/// `ProductVersion` text (`winres/winres.json`), and the ProductVersion it
/// maps to: `2026.12.13_1` and `26.12.1301`. The text, since the resource's
/// numbers, `2026.12.13.1`, can't be the version as written.
fn versions_of(exe: &Path) -> Result<(String, String)> {
    let version = version_string(exe, "ProductVersion")
        .ok_or_else(|| format!("{}: no ProductVersion in its version resource", exe.display()))?;
    let product_version = date_product_version(&version)?;
    Ok((version, product_version))
}

/// Whether this is a tag's build on GitHub, a release's.
fn tagged() -> bool {
    std::env::var("GITHUB_REF_TYPE").is_ok_and(|t| t == "tag")
}

/// The release every diagnostic event names, as ChronoTV's: the frontend's
/// version, with `+<commit>` for any build but a tag's on GitHub (or one
/// outside git), and `production` for a tag's build, `development` for any
/// other. The frontend names its own release the same way, from its version
/// resource and the commit Go's build records (`Release` in
/// `internal/diagnostics`).
fn release(root: &Path, version: &str) -> (String, &'static str) {
    let tagged = tagged();
    let commit = Command::new("git")
        .args(["rev-parse", "--short=12", "HEAD"])
        .current_dir(root)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|c| c.trim().to_owned())
        .filter(|c| !c.is_empty());
    let release = match commit {
        Some(commit) if !tagged => format!("{PRODUCT}@{version}+{commit}"),
        _ => format!("{PRODUCT}@{version}"),
    };
    (release, if tagged { "production" } else { "development" })
}

/// Runs `command`, failing where it does.
fn run(command: &mut Command) -> Result<()> {
    let status = command.status().map_err(|e| format!("{command:?}: {e}"))?;
    if !status.success() {
        return Err(format!("{command:?}: {status}").into());
    }
    Ok(())
}

/// The frontend's diagnostics, whose variables the build sets.
const DIAGNOSTICS_PACKAGE: &str = "github.com/regulad/srtrelay-sync-frontend/internal/diagnostics";

/// Whether the build has the DSNs built in, as ChronoTV's does: a tag's build
/// on GitHub, or a trial's, whose environment has
/// `SRTRELAY_SYNC_FRONTEND_DIAGNOSTICS=1`, which reports as a development
/// build.
fn dsns() -> bool {
    tagged() || std::env::var("SRTRELAY_SYNC_FRONTEND_DIAGNOSTICS").is_ok_and(|d| d == "1")
}

/// The frontend's linker flags: a GUI program's, and the frontend's
/// diagnostics' `dsns`, where the DSN is built in, and `environment`,
/// `production` for a tag's build (AGENTS.md, "Diagnostics").
fn frontend_ldflags(dsns: bool, tagged: bool) -> String {
    let mut flags = String::from("-H windowsgui");
    if dsns {
        flags += &format!(" -X {DIAGNOSTICS_PACKAGE}.dsns=1");
    }
    if tagged {
        flags += &format!(" -X {DIAGNOSTICS_PACKAGE}.environment=production");
    }
    flags
}

/// Builds the frontend into `exe`, as CI does, with the diagnostics' DSN
/// built in where [`dsns`] says.
fn build_frontend(root: &Path, exe: &Path) -> Result<()> {
    run(Command::new("go").args(["generate", "./..."]).current_dir(root))?;
    println!("frontend: DSN built in: {}", dsns());
    run(Command::new("go")
        .args(["build", "-trimpath", "-ldflags"])
        .arg(frontend_ldflags(dsns(), tagged()))
        .arg("-o")
        .arg(exe)
        .arg("./cmd/srtrelay-sync-frontend")
        .env("GOOS", "windows")
        .env("GOARCH", "amd64")
        .env("GOAMD64", "v3")
        .current_dir(root))
}

/// Builds the custom actions' DLL, naming the release in it, and returns its
/// path.
fn build_custom_actions(root: &Path, version: &str) -> Result<PathBuf> {
    let (release, environment) = release(root, version);
    let dsns = dsns();
    println!("custom actions: release {release}, environment {environment}, DSN built in: {dsns}");
    run(Command::new("cargo")
        .args(["build", "--release", "--locked", "-p", "srtrelay-sync-frontend-msi-ca", "--target"])
        .arg(CUSTOM_ACTIONS_TARGET)
        .env("CARGO_ENCODED_RUSTFLAGS", "-Ctarget-feature=+crt-static")
        .env_remove("RUSTFLAGS")
        .env("SRTRELAY_SYNC_FRONTEND_RELEASE", &release)
        .env("SRTRELAY_SYNC_FRONTEND_ENVIRONMENT", environment)
        .env("SRTRELAY_SYNC_FRONTEND_DSNS", if dsns { "1" } else { "0" })
        .current_dir(root))?;
    Ok(target(root).join(CUSTOM_ACTIONS_TARGET).join("release").join(CUSTOM_ACTIONS_DLL))
}

fn build(root: &Path, no_build: bool, out: Option<PathBuf>) -> Result<()> {
    let built = target(root).join("msi").join("frontend");
    std::fs::create_dir_all(&built)?;
    let exe = built.join(FRONTEND);
    if !no_build {
        build_frontend(root, &exe)?;
    }
    let (version, product_version) = versions_of(&exe)?;
    let custom_actions = if no_build {
        target(root).join(CUSTOM_ACTIONS_TARGET).join("release").join(CUSTOM_ACTIONS_DLL)
    } else {
        build_custom_actions(root, &version)?
    };
    let notices = target(root).join("msi").join(notices::FILE);
    std::fs::write(&notices, notices::generate(root)?)?;
    // The File key, the component, the `short|long` name, the source, and
    // whether it's vital.
    let payload = vec![
        (file_key(FRONTEND), "Frontend", FRONTEND_NAME.to_string(), exe, true),
        ("LICENSE.md".into(), "License", "LICENSE.MD|LICENSE.md".into(), root.join("LICENSE.md"), false),
        ("PRIVACY.md".into(), "Privacy", "PRIVACY.MD|PRIVACY.md".into(), root.join("PRIVACY.md"), false),
        (file_key(notices::FILE), "Notices", format!("NOTICES.TXT|{}", notices::FILE), notices, false),
    ];
    let files = with_sizes(payload.into_iter().map(|(key, component, name, source, vital)| Payload {
        key,
        component: component.to_string(),
        name,
        source,
        vital,
    }))?;

    let license = license::page(root)?;
    let privacy = license::privacy(root)?;
    let out = out.unwrap_or_else(|| target(root).join("msi").join(package_name(&version)));
    // Absolute: Windows Installer's import refuses a relative path (161).
    let out = std::path::absolute(out)?;
    std::fs::create_dir_all(out.parent().ok_or("no folder for --out")?)?;

    let product_code = new_guid()?;
    let package_code = new_guid()?;
    let db = Database::create(&out)?;
    for t in tables((&version, &product_version), &product_code, (&license, &privacy), &files) {
        db.import(&t)?;
    }
    db.cabinet(CABINET, &files)?;
    db.binary(CUSTOM_ACTIONS, &custom_actions)?;
    db.summary(&Summary {
        subject: PRODUCT,
        author: MANUFACTURER,
        keywords: "Installer, vMix, SRT, synchronization",
        comments: "This installer database contains the logic and data required to install srtrelay-sync-frontend.",
        // x64, and English.
        template: &format!("{};1033", Architecture::X64.platform()),
        package_code: &package_code,
        application: "srtrelay-sync-frontend-msi (Windows Installer API)",
    })?;
    db.commit()?;
    println!("{} ({PRODUCT} {version}, ProductVersion {product_version}, product code {product_code})", out.display());
    Ok(())
}

/// The package's file name, which build.yml and winget's manifests take it by.
fn package_name(version: &str) -> String {
    format!("{PRODUCT}-{version}-{}.msi", Architecture::X64.winget())
}

/// What winget's manifests say of srtrelay-sync-frontend besides what its
/// package records. `version` is the frontend's, and `package_version`
/// winget's of it.
fn manifest<'a>(version: &str, package_version: &'a str) -> Manifest<'a> {
    Manifest {
        package: PACKAGE,
        name: PRODUCT,
        generator: "srtrelay-sync-frontend-msi",
        license: "AGPL-3.0-or-later",
        short_description: DESCRIPTION,
        // The privacy policy as of this version's tag: build.yml tags the
        // version itself, with no `v`.
        privacy_url: Some(format!("{REPOSITORY}/blob/{version}/PRIVACY.md")),
        dependencies_note: None,
        dependencies: &[],
        package_version: Some(package_version),
    }
}

/// Writes winget's three manifests (version, installer, default locale) for
/// the x64 package at `msi`, downloaded from `url`, into `out` (by default
/// `target/msi/winget/<version>`), as 30rock's and ChronoTV's builders do.
fn winget(msi: &Path, url: &str, out: Option<PathBuf>) -> Result<()> {
    let properties = package_properties(msi)?;
    let version = properties
        .get(VERSION_PROPERTY)
        .cloned()
        .ok_or_else(|| format!("{}: no {VERSION_PROPERTY} property", msi.display()))?;
    // The frontend's version, which winget carries as its own, with `.1` for
    // `_1` (`date_package_version`); winget knows the installed product by
    // its ProductVersion.
    let package_version = winget::date_package_version(&version);
    let manifest = manifest(&version, &package_version);
    let installer =
        winget::Installer { architecture: Architecture::X64, msi, properties: &properties, url, dependencies: &[] };
    let manifests = winget::manifests_for(&manifest, &[installer])?;
    let dir = out.unwrap_or_else(|| target(&root()).join("msi").join("winget").join(&version));
    std::fs::create_dir_all(&dir)?;
    for (name, text) in manifests {
        std::fs::write(dir.join(&name), text)?;
        println!("{}", dir.join(name).display());
    }
    Ok(())
}

const USAGE: &str = "usage: srtrelay-sync-frontend-msi [--no-build] [--out PATH]\n       \
                     srtrelay-sync-frontend-msi winget --msi MSI --url URL [--out DIR]";

fn main() -> Result<()> {
    let root = root();
    let mut args = std::env::args().skip(1).peekable();
    if args.peek().is_some_and(|a| a == "winget") {
        args.next();
        let (mut msi, mut url, mut out) = (None, None, None);
        while let Some(a) = args.next() {
            match a.as_str() {
                "--msi" => msi = Some(PathBuf::from(args.next().ok_or("--msi needs a package")?)),
                "--url" => url = Some(args.next().ok_or("--url needs where winget downloads it from")?),
                "--out" => out = Some(PathBuf::from(args.next().ok_or("--out needs a folder")?)),
                _ => return Err(format!("unknown argument {a}\n{USAGE}").into()),
            }
        }
        let (Some(msi), Some(url)) = (msi, url) else {
            return Err(format!("winget needs --msi and --url\n{USAGE}").into());
        };
        return winget(&msi, &url, out);
    }
    let (mut no_build, mut out) = (false, None);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--no-build" => no_build = true,
            "--out" => out = Some(PathBuf::from(args.next().ok_or("--out needs a path")?)),
            _ => return Err(format!("unknown argument {a}\n{USAGE}").into()),
        }
    }
    build(&root, no_build, out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn all() -> Vec<Table> {
        tables(
            ("2026.12.13_1", "26.12.1301"),
            "{00000000-0000-0000-0000-000000000000}",
            ("{\\rtf1 x}", "{\\rtf1 y}"),
            &[],
        )
    }

    fn rows<'a>(all: &'a [Table], name: &str) -> &'a [Vec<fe_msi_kit::Cell>] {
        &all.iter().find(|t| t.name == name).unwrap_or_else(|| panic!("no {name}")).rows
    }

    /// The package records the frontend's version, the date, for winget,
    /// and the ProductVersion it maps to, which the upgrades compare; and the
    /// frontend's own version maps (`winres/winres.json`).
    #[test]
    fn the_version_is_the_date() {
        let all = all();
        let property = rows(&all, "Property");
        let value = |k: &str| property.iter().find(|r| r[0] == s(k)).and_then(|r| r[1].clone());
        assert_eq!(value(VERSION_PROPERTY).as_deref(), Some("2026.12.13_1"));
        assert_eq!(value("ProductVersion").as_deref(), Some("26.12.1301"));
        let upgrade = rows(&all, "Upgrade");
        assert!(upgrade.iter().all(|r| r[1] == s("26.12.1301") || r[2] == s("26.12.1301")));
        let winres = std::fs::read_to_string(root().join("cmd/srtrelay-sync-frontend/winres/winres.json")).unwrap();
        let version = winres.split("\"ProductVersion\": \"").nth(1).and_then(|rest| rest.split('"').next()).unwrap();
        assert!(date_product_version(version).is_ok(), "{version}");
    }

    /// The custom actions name the properties as the package does, and
    /// define every entry point it calls, and the frontend's file by the name
    /// it packages it under.
    #[test]
    fn the_custom_actions_share_the_properties() {
        let crate_source = root().join("crates/srtrelay-sync-frontend-msi-ca/src");
        let properties = std::fs::read_to_string(crate_source.join("properties.rs")).unwrap();
        let entry_points = std::fs::read_to_string(crate_source.join("lib.rs")).unwrap();
        let frontend = std::fs::read_to_string(crate_source.join("frontend.rs")).unwrap();
        for p in [
            X64_FOUND,
            AVX2_FOUND,
            FIX_CLOCK,
            CLOCK_OK,
            CLOCK_POLICY,
            CLOUDFLARE_OFFER,
            USE_CLOUDFLARE,
            RESET_CLOCK,
            OPEN_WITH_VMIX,
            CLOSE_WITH_VMIX,
            VMIX_EXE,
            DISABLE_AUDITING,
        ] {
            assert!(properties.contains(&format!("\"{p}\"")), "properties.rs doesn't name {p}");
        }
        let custom_action = rows(&all(), "CustomAction").to_vec();
        for action in [
            "CheckProcessor",
            "CheckClock",
            CHECK_VMIX,
            QUIT,
            "ApplyClock",
            "ApplyServer",
            "ResetClock",
            APPLY_VMIX,
            REMOVE_VMIX,
            DISABLE_AUDITING_ACTION,
            FINISHED,
            FAILED,
            CANCELLED,
        ] {
            assert!(
                entry_points.contains(&format!("extern \"system\" fn {action}(install: MSIHANDLE)")),
                "no {action}"
            );
            assert!(custom_action.iter().any(|r| r[0] == s(action) && r[3] == s(action)), "{action}");
        }
        assert!(frontend.contains(&format!("const IMAGE_NAME: &str = \"{FRONTEND}\";")), "IMAGE_NAME");
    }

    /// A running copy is asked to quit before InstallValidate looks for files
    /// in use, at every install, repair, upgrade and removal, by an immediate
    /// action that can't fail setup.
    #[test]
    fn a_running_copy_quits_first() {
        let all = all();
        let execute = rows(&all, "InstallExecuteSequence");
        let at = |action: &str| execute.iter().find(|r| r[0] == s(action)).unwrap_or_else(|| panic!("no {action}"));
        let number = |action: &str| -> i32 { at(action)[2].as_deref().unwrap().parse().unwrap() };
        assert_eq!(at(QUIT)[1], None);
        assert!(number("MigrateFeatureStates") < number(QUIT) && number(QUIT) < number("InstallValidate"));
        let row = rows(&all, "CustomAction").iter().find(|r| r[0] == s(QUIT)).unwrap();
        assert_eq!(row[1], n(CA_DLL));
        assert!(!rows(&all, "InstallUISequence").iter().any(|r| r[0] == s(QUIT)));
    }

    /// How setup ended reaches the diagnostics once, whatever the UI:
    /// finished after InstallFinalize; failed or cancelled from the Failed
    /// and Cancelled pages' Finish with the full UI, and as the execute
    /// sequence's ending actions without it. None can fail setup.
    #[test]
    fn how_setup_ended_is_reported() {
        let all = all();
        let execute = rows(&all, "InstallExecuteSequence");
        let at = |action: &str| execute.iter().find(|r| r[0] == s(action)).unwrap_or_else(|| panic!("no {action}"));
        let number = |action: &str| -> i32 { at(action)[2].as_deref().unwrap().parse().unwrap() };
        assert!(number(FINISHED) > number("InstallFinalize"));
        assert_eq!(at(FINISHED)[1], None);
        assert_eq!((at(CANCELLED)[1].as_deref(), number(CANCELLED)), (Some(NO_FULL_UI), -2));
        assert_eq!((at(FAILED)[1].as_deref(), number(FAILED)), (Some(NO_FULL_UI), -3));
        for action in [FINISHED, FAILED, CANCELLED] {
            let row = rows(&all, "CustomAction").iter().find(|r| r[0] == s(action)).unwrap();
            assert_eq!(row[1], n(CA_DLL | CA_CONTINUE), "{action}");
        }
        let events = rows(&all, "ControlEvent");
        for (dialog, action) in [("UserExitDlg", CANCELLED), ("FatalErrorDlg", FAILED)] {
            let finish: Vec<_> = events
                .iter()
                .filter(|r| r[0] == s(dialog) && r[1] == s("Finish"))
                .map(|r| (r[2].clone(), r[3].clone()))
                .collect();
            assert!(finish.contains(&(s("DoAction"), s(action))), "{dialog}: {finish:?}");
        }
    }

    /// The clock is kept accurate by default, at install and repair;
    /// Cloudflare's server is offered by default, at install and upgrade; and
    /// the clock is reset only when asked, on removal, never an upgrade's.
    #[test]
    fn the_clock_actions_run_when_asked() {
        let all = all();
        let property = rows(&all, "Property");
        for p in [FIX_CLOCK, USE_CLOUDFLARE] {
            assert!(property.iter().any(|r| r[0] == s(p) && r[1] == s("1")), "{p} isn't ticked");
        }
        assert!(!property.iter().any(|r| r[0] == s(RESET_CLOCK)));
        let secure = property.iter().find(|r| r[0] == s("SecureCustomProperties")).unwrap();
        for p in [FIX_CLOCK, USE_CLOUDFLARE, RESET_CLOCK] {
            assert!(secure[1].as_deref().unwrap().split(';').any(|x| x == p), "{p} isn't secure");
        }
        let execute = rows(&all, "InstallExecuteSequence");
        let at = |action: &str| execute.iter().find(|r| r[0] == s(action)).unwrap_or_else(|| panic!("no {action}"));
        assert_eq!(at("ApplyClock")[1], Some(format!("{FIX_CLOCK} AND NOT REMOVE~=\"ALL\"")));
        assert_eq!(at("ApplyServer")[1], Some(format!("{USE_CLOUDFLARE} AND NOT Installed")));
        assert!(at("ResetClock")[1].as_deref().unwrap().contains("NOT UPGRADINGPRODUCTCODE"));
        // The last actions before InstallFinalize.
        let number = |action: &str| -> i32 { at(action)[2].as_deref().unwrap().parse().unwrap() };
        let later: Vec<&str> = execute
            .iter()
            .filter(|r| {
                let at = r[2].as_deref().unwrap().parse::<i32>().unwrap();
                at > number("RemoveExistingProducts") && at <= number("InstallFinalize")
            })
            .map(|r| r[0].as_deref().unwrap())
            .collect();
        assert_eq!(
            later,
            [
                "ResetClock",
                "ApplyClock",
                "ApplyServer",
                SET_APPLY_VMIX,
                APPLY_VMIX,
                REMOVE_VMIX,
                DISABLE_AUDITING_ACTION,
                "InstallFinalize"
            ]
        );
        // CheckClock runs before the pages, in the UI only.
        let ui = rows(&all, "InstallUISequence");
        let check = ui.iter().find(|r| r[0] == s("CheckClock")).unwrap();
        let first = ui.iter().find(|r| r[0] == s(ui::FIRST)).unwrap();
        assert!(check[2].as_deref().unwrap().parse::<i32>().unwrap() < first[2].as_deref().unwrap().parse().unwrap());
        assert!(!execute.iter().any(|r| r[0] == s("CheckClock")));
    }

    /// Both vMix tasks are ticked by default; ApplyVMix applies the
    /// checkboxes at install, repair and upgrade, from what SetApplyVMix gives
    /// it; RemoveVMix runs on removal, and DisableAuditing only when asked,
    /// never an upgrade's. CheckVMix runs before the pages, and in the execute
    /// sequence only where they don't run.
    #[test]
    fn the_vmix_actions_run_when_asked() {
        let all = all();
        let property = rows(&all, "Property");
        for p in [OPEN_WITH_VMIX, CLOSE_WITH_VMIX] {
            assert!(property.iter().any(|r| r[0] == s(p) && r[1] == s("1")), "{p} isn't ticked");
        }
        assert!(!property.iter().any(|r| r[0] == s(DISABLE_AUDITING) || r[0] == s(VMIX_EXE)));
        let secure = property.iter().find(|r| r[0] == s("SecureCustomProperties")).unwrap();
        for p in [OPEN_WITH_VMIX, CLOSE_WITH_VMIX, DISABLE_AUDITING, VMIX_EXE] {
            assert!(secure[1].as_deref().unwrap().split(';').any(|x| x == p), "{p} isn't secure");
        }

        let custom_action = rows(&all, "CustomAction");
        let set = custom_action.iter().find(|r| r[0] == s(SET_APPLY_VMIX)).unwrap();
        assert_eq!(
            set[1..4],
            [n(51), s(APPLY_VMIX), s("[OPENWITHVMIX]|[CLOSEWITHVMIX]|[#srtrelay_sync_frontend.exe]")]
        );
        for action in [APPLY_VMIX, REMOVE_VMIX, DISABLE_AUDITING_ACTION] {
            let row = custom_action.iter().find(|r| r[0] == s(action)).unwrap();
            assert_eq!(row[1], n(CA_DLL | CA_DEFERRED | CA_NO_IMPERSONATE), "{action}");
        }
        let check = custom_action.iter().find(|r| r[0] == s(CHECK_VMIX)).unwrap();
        assert_eq!(check[1], n(CA_DLL));

        let execute = rows(&all, "InstallExecuteSequence");
        let at = |action: &str| execute.iter().find(|r| r[0] == s(action)).unwrap_or_else(|| panic!("no {action}"));
        let not_removing = s("NOT REMOVE~=\"ALL\"");
        assert_eq!((at(SET_APPLY_VMIX)[1].clone(), at(APPLY_VMIX)[1].clone()), (not_removing.clone(), not_removing));
        assert_eq!(at(REMOVE_VMIX)[1], s("REMOVE~=\"ALL\" AND NOT UPGRADINGPRODUCTCODE"));
        assert_eq!(
            at(DISABLE_AUDITING_ACTION)[1],
            s("DISABLEAUDITING AND REMOVE~=\"ALL\" AND NOT UPGRADINGPRODUCTCODE")
        );
        let number = |action: &str| -> i32 { at(action)[2].as_deref().unwrap().parse().unwrap() };
        assert!(number(SET_APPLY_VMIX) < number(APPLY_VMIX));

        let ui = rows(&all, "InstallUISequence");
        let in_ui = ui.iter().find(|r| r[0] == s(CHECK_VMIX)).unwrap();
        let first = ui.iter().find(|r| r[0] == s(ui::FIRST)).unwrap();
        assert_eq!(in_ui[1], None);
        assert!(in_ui[2].as_deref().unwrap().parse::<i32>().unwrap() < first[2].as_deref().unwrap().parse().unwrap());
        assert_eq!(at(CHECK_VMIX)[1], s("UILevel < 4"));
        assert!(number(CHECK_VMIX) < number(SET_APPLY_VMIX));
    }

    /// The processor is checked before the launch conditions, in both
    /// sequences; on a PC that isn't x86-64, or without AVX2, a fresh
    /// install stops, with only the first reason on an Arm PC.
    #[test]
    fn an_x86_64_processor_with_avx2_is_required_to_install() {
        let all = all();
        for name in ["InstallUISequence", "InstallExecuteSequence"] {
            let at = |action: &str| -> i32 {
                let row = rows(&all, name).iter().find(|r| r[0] == s(action)).unwrap_or_else(|| panic!("{name}"));
                row[2].as_deref().unwrap().parse().unwrap()
            };
            assert!(at("CheckProcessor") < at("LaunchConditions"), "{name}");
        }
        let launch = rows(&all, "LaunchCondition");
        for condition in [format!("Installed OR {X64_FOUND}"), format!("Installed OR {AVX2_FOUND} OR NOT {X64_FOUND}")]
        {
            assert!(launch.iter().any(|r| r[0] == Some(condition.clone())), "{condition}");
        }
    }

    /// The frontend goes in Program Files, with a shortcut in every user's
    /// Start menu that runs it from there; Done's Finish starts it too,
    /// without waiting for it, and neither sequence does.
    #[test]
    fn the_start_menu_and_done_open_the_frontend() {
        let all = all();
        let directory = rows(&all, "Directory");
        let install = directory.iter().find(|r| r[0] == s("INSTALLDIR")).unwrap();
        assert_eq!(install[1..3], [s("ProgramFiles64Folder"), s("SRTSYNC|srtrelay-sync-frontend")]);
        let frontend = rows(&all, "Component").iter().find(|r| r[0] == s("Frontend")).unwrap();
        assert_eq!((frontend[2].clone(), frontend[5].clone()), (s("INSTALLDIR"), s(&file_key(FRONTEND))));
        let shortcut = rows(&all, "Shortcut");
        assert_eq!(shortcut.len(), 1);
        let expected = [
            s("ProgramMenuFolder"),
            s("SRTSYNC|srtrelay-sync-frontend"),
            s("Frontend"),
            s("[#srtrelay_sync_frontend.exe]"),
        ];
        assert_eq!(shortcut[0][1..5], expected);
        let execute = rows(&all, "InstallExecuteSequence");
        assert!(execute.iter().any(|r| r[0] == s("CreateShortcuts")));
        assert!(execute.iter().any(|r| r[0] == s("RemoveShortcuts")));
        assert!(rows(&all, "Property").iter().any(|r| r[0] == s(LAUNCH_FRONTEND) && r[1] == s("1")));
        let action = rows(&all, "CustomAction").iter().find(|r| r[0] == s(LAUNCH)).unwrap();
        assert_eq!(action[1..4], [n(226), s("INSTALLDIR"), s("\"[INSTALLDIR]srtrelay-sync-frontend.exe\"")]);
        for name in ["InstallUISequence", "InstallExecuteSequence"] {
            assert!(!rows(&all, name).iter().any(|r| r[0] == s(LAUNCH)), "{name}");
        }
    }

    /// Every component is the feature's, and no two share a GUID.
    #[test]
    fn every_component_is_installed() {
        let all = all();
        let components: Vec<&str> = rows(&all, "Component").iter().map(|r| r[0].as_deref().unwrap()).collect();
        let featured: Vec<&str> = rows(&all, "FeatureComponents").iter().map(|r| r[1].as_deref().unwrap()).collect();
        assert_eq!(components, featured);
        let ids: Vec<_> = rows(&all, "Component").iter().map(|r| r[1].clone()).collect();
        assert!(ids.iter().enumerate().all(|(i, id)| !ids[..i].contains(id)), "a GUID is used twice");
    }

    /// The package's name, which the release will publish it under.
    #[test]
    fn the_package_is_named_by_its_version() {
        assert_eq!(package_name("2026.12.13_1"), "srtrelay-sync-frontend-2026.12.13_1-x64.msi");
    }

    /// winget's manifests are `Regulad.srtrelay-sync-frontend`'s, which
    /// 30rock's depend on, link the privacy policy as of the version's tag,
    /// carry winget's version of a later release of the day, and have no
    /// dependencies.
    #[test]
    fn the_winget_package_is_srtrelay_sync_frontend() {
        let manifest = manifest("2026.12.13_1", "2026.12.13.1");
        assert_eq!(manifest.package, "Regulad.srtrelay-sync-frontend");
        assert_eq!(
            manifest.privacy_url.as_deref(),
            Some("https://github.com/regulad/srtrelay-sync-frontend/blob/2026.12.13_1/PRIVACY.md")
        );
        assert_eq!(manifest.package_version, Some("2026.12.13.1"));
        assert_eq!(winget::date_package_version("2026.12.13_1"), "2026.12.13.1");
        assert!(manifest.dependencies.is_empty() && manifest.dependencies_note.is_none());
    }

    /// Any other build leaves the frontend's DSN out, a trial's builds it
    /// in, and a release's builds it in and names it `production`, through
    /// the variables the diagnostics define.
    #[test]
    fn the_build_decides_whether_the_frontend_has_its_dsn() {
        assert_eq!(frontend_ldflags(false, false), "-H windowsgui");
        assert_eq!(frontend_ldflags(true, false), format!("-H windowsgui -X {DIAGNOSTICS_PACKAGE}.dsns=1"));
        assert_eq!(
            frontend_ldflags(true, true),
            format!("-H windowsgui -X {DIAGNOSTICS_PACKAGE}.dsns=1 -X {DIAGNOSTICS_PACKAGE}.environment=production")
        );
        let diagnostics = std::fs::read_to_string(root().join("internal/diagnostics/diagnostics.go")).unwrap();
        assert!(diagnostics.contains("\nvar dsns string\n"));
        assert!(diagnostics.contains("\nvar environment = \"development\"\n"));
    }
}
