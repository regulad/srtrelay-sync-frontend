// SPDX-License-Identifier: AGPL-3.0-or-later

//! Task Scheduler, through its COM interfaces (Microsoft Learn, "Task
//! Scheduler Reference"), which Microsoft's `windows` crate binds and
//! `windows-sys` doesn't: registering a task from its XML in a folder of its
//! own, and deleting it and its folder. What the tasks are is `vmix.rs`'s:
//! this only does it, and says how Task Scheduler answered, by the HRESULT it
//! gave.
//!
//! [`Scheduler::register`], [`Scheduler::delete`] and
//! [`Scheduler::delete_folder`] change the computer they run on, and take the
//! rights of the deferred actions, which run as SYSTEM. None of it is ever to
//! run in a test.

use windows::Win32::Foundation::ERROR_FILE_NOT_FOUND;
use windows::Win32::System::Com::{
    CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoUninitialize,
};
use windows::Win32::System::TaskScheduler::{
    ITaskFolder, ITaskService, TASK_CREATE_OR_UPDATE, TASK_LOGON_GROUP, TaskScheduler,
};
use windows::Win32::System::Variant::VARIANT;
use windows::core::{BSTR, Error, HRESULT};

/// What Task Scheduler answers for a task or folder that doesn't exist.
const NOT_FOUND: HRESULT = ERROR_FILE_NOT_FOUND.to_hresult();

/// The HRESULT a call failed with, as the number the log and the diagnostics
/// show.
fn code(error: &Error) -> u32 {
    error.code().0.cast_unsigned()
}

/// COM on this thread, for as long as it's held: uninitialized as it's
/// dropped, if this initialized it. Windows Installer's custom-action server
/// may have initialized it already, in another apartment, which serves too.
struct Com(bool);

impl Com {
    fn initialize() -> Self {
        // SAFETY: no reserved argument, and a mode COM knows.
        let initialized = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };

        // S_OK and S_FALSE each take a CoUninitialize; RPC_E_CHANGED_MODE
        // doesn't.
        Self(initialized.is_ok())
    }
}

impl Drop for Com {
    fn drop(&mut self) {
        if self.0 {
            // SAFETY: this thread's CoInitializeEx succeeded, and nothing of
            // COM's is used on it after this.
            unsafe { CoUninitialize() };
        }
    }
}

/// Task Scheduler on this computer, connected to as the account this runs as.
/// Its fields are dropped in their order, COM last.
pub(crate) struct Scheduler {
    root: ITaskFolder,
    _service: ITaskService,
    _com: Com,
}

impl Scheduler {
    /// Connects to it, or says the HRESULT it failed with.
    pub(crate) fn connect() -> Result<Self, u32> {
        let com = Com::initialize();
        // SAFETY: Task Scheduler's class, made in this process.
        let service: ITaskService =
            unsafe { CoCreateInstance(&TaskScheduler, None, CLSCTX_INPROC_SERVER) }.map_err(|error| code(&error))?;
        let empty = VARIANT::default();
        // SAFETY: empty variants, for this computer and this account.
        unsafe { service.Connect(&empty, &empty, &empty, &empty) }.map_err(|error| code(&error))?;
        // SAFETY: the root folder's path.
        let root = unsafe { service.GetFolder(&BSTR::from(r"\")) }.map_err(|error| code(&error))?;

        Ok(Self { root, _service: service, _com: com })
    }

    /// The folder `path`, such as `\name`, or `None` where it doesn't exist.
    fn folder(&self, path: &str) -> Result<Option<ITaskFolder>, u32> {
        // SAFETY: a folder's path.
        match unsafe { self.root.GetFolder(&BSTR::from(path)) } {
            Ok(folder) => Ok(Some(folder)),
            Err(error) if error.code() == NOT_FOUND => Ok(None),
            Err(error) => Err(code(&error)),
        }
    }

    /// Registers the task `name` in the folder `path`, which it makes if it
    /// doesn't exist, from its XML (Microsoft Learn, "Task Scheduler
    /// Schema"), to run for the members of the group `group`, by its SID, in
    /// their sessions (`TASK_LOGON_GROUP`), as Microsoft's example registers
    /// one for a group (Microsoft Learn, "TaskFolder.RegisterTaskDefinition").
    /// A task of that name is replaced.
    pub(crate) fn register(&self, path: &str, name: &str, xml: &str, group: &str) -> Result<(), u32> {
        let folder = match self.folder(path)? {
            Some(folder) => folder,
            // SAFETY: a folder's path, and an empty variant for the default
            // security descriptor.
            None => unsafe { self.root.CreateFolder(&BSTR::from(path), &VARIANT::default()) }
                .map_err(|error| code(&error))?,
        };
        let (group, empty) = (VARIANT::from(group), VARIANT::default());

        // SAFETY: the task's name and its XML, the group, and empty variants
        // for no password and the default security descriptor.
        unsafe {
            folder.RegisterTask(
                &BSTR::from(name),
                &BSTR::from(xml),
                TASK_CREATE_OR_UPDATE.0,
                &group,
                &empty,
                TASK_LOGON_GROUP,
                &empty,
            )
        }
        .map(drop)
        .map_err(|error| code(&error))
    }

    /// Deletes the task `name` in the folder `path`: `false` where it, or its
    /// folder, didn't exist.
    pub(crate) fn delete(&self, path: &str, name: &str) -> Result<bool, u32> {
        let Some(folder) = self.folder(path)? else {
            return Ok(false);
        };

        // SAFETY: the task's name, and no flags, as the method takes.
        match unsafe { folder.DeleteTask(&BSTR::from(name), 0) } {
            Ok(()) => Ok(true),
            Err(error) if error.code() == NOT_FOUND => Ok(false),
            Err(error) => Err(code(&error)),
        }
    }

    /// Deletes the folder `path`, which must hold no task: `false` where it
    /// didn't exist.
    pub(crate) fn delete_folder(&self, path: &str) -> Result<bool, u32> {
        // SAFETY: the folder's path, and no flags, as the method takes.
        match unsafe { self.root.DeleteFolder(&BSTR::from(path), 0) } {
            Ok(()) => Ok(true),
            Err(error) if error.code() == NOT_FOUND => Ok(false),
            Err(error) => Err(code(&error)),
        }
    }
}
