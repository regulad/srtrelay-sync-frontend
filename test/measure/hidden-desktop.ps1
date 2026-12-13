# A Win32 desktop that nothing shows, in the interactive window station
# (WinSta0), for running a GUI program out of sight. Dot-source it, then:
#   [HiddenDesktop]::Start(desktop, application, commandLine, directory)
#     makes the desktop, starts the program on it, and returns its process ID;
#   [HiddenDesktop]::Exists(desktop) tells whether anything still holds it;
#   [HiddenDesktop]::Windows(desktop) lists its visible windows, one
#     "<process ID>`t<class>`t<title>" each, such as a dialog nobody can
#     answer;
#   [HiddenDesktop]::Open(desktop) opens one that exists, never making one,
#     and [HiddenDesktop]::Close(handle) closes that handle;
#   [HiddenDesktop]::StartConsoleless(desktop, application, commandLine,
#     directory) starts a console program on it with no console, so no
#     terminal window opens anywhere, and returns its process ID;
#   [HiddenDesktop]::Run(desktop, application, commandLine, directory)
#     starts a console program on it with this process's standard handles, in
#     a job with whatever it starts, and returns a HiddenRun, whose Dispose()
#     ends what's left in the job and lets go of the desktop;
#   [HiddenDesktop]::Current() names the desktop this thread is on: `Default`
#     for the one the screen shows.
# A desktop lasts while a handle to it is open or a thread runs on it, so
# once everything started on it has exited, Exists() is false.
#
# A process started on a desktop passes it on: every process it starts with
# CreateProcessW and no desktop of its own lands on the same one. Run() and
# Current() are ChronoTV's (test/sandbox/hidden-desktop.ps1 in
# regulad/ChronoTV), for a script that starts itself again out of sight
# (test/sandbox/host.ps1).
if (-not ('HiddenDesktop' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

// A process running on a desktop that nothing shows, in a job with what it
// starts.
public sealed class HiddenRun : IDisposable {
    internal IntPtr desktop, job, process;

    public int ProcessId { get; internal set; }

    // Whether the process has exited, waiting up to that long for it.
    public bool Wait(int milliseconds) {
        return HiddenDesktop.WaitForSingleObject(process, (uint)milliseconds) == 0;
    }

    public int ExitCode {
        get {
            uint code;
            if (!HiddenDesktop.GetExitCodeProcess(process, out code))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "GetExitCodeProcess");
            return unchecked((int)code);
        }
    }

    // Ends every process still in the job, and lets go of the desktop, which
    // is gone once nothing else holds it and no thread is left on it.
    public void Dispose() {
        if (job != IntPtr.Zero) {
            HiddenDesktop.TerminateJobObject(job, 1);
            HiddenDesktop.CloseHandle(job);
            job = IntPtr.Zero;
        }
        if (process != IntPtr.Zero) {
            HiddenDesktop.CloseHandle(process);
            process = IntPtr.Zero;
        }
        if (desktop != IntPtr.Zero) {
            HiddenDesktop.CloseDesktop(desktop);
            desktop = IntPtr.Zero;
        }
    }
}

public static class HiddenDesktop {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    delegate bool EnumWindowsProc(IntPtr window, IntPtr parameter);

    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr devmode, uint flags, uint access, IntPtr attributes);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr OpenDesktopW(string name, uint flags, bool inherit, uint access);
    // Only CloseDesktop releases a desktop handle: CloseHandle fails on one
    // with ERROR_INVALID_HANDLE (tested on Windows 11 build 26300).
    [DllImport("user32.dll")] internal static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32.dll")] static extern IntPtr GetThreadDesktop(uint thread);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool GetUserObjectInformationW(IntPtr handle, int index, StringBuilder information, int length, out int needed);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int which);
    [DllImport("kernel32.dll")] static extern bool SetHandleInformation(IntPtr handle, uint mask, uint flags);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateJobObjectW(IntPtr attributes, IntPtr name);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32.dll")] internal static extern bool TerminateJobObject(IntPtr job, uint exitCode);
    [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr process, uint exitCode);
    [DllImport("kernel32.dll")] static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll")] internal static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);
    [DllImport("kernel32.dll", SetLastError = true)] internal static extern bool GetExitCodeProcess(IntPtr process, out uint code);
    [DllImport("user32.dll")] static extern bool EnumDesktopWindows(IntPtr desktop, EnumWindowsProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr window, StringBuilder text, int count);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr window, StringBuilder text, int count);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out int processId);
    [DllImport("user32.dll")] static extern uint WaitForInputIdle(IntPtr process, uint milliseconds);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CreateProcessW(string application, StringBuilder commandLine, IntPtr processAttributes,
        IntPtr threadAttributes, bool inheritHandles, uint flags, IntPtr environment, string directory,
        ref STARTUPINFO startup, out PROCESS_INFORMATION information);
    [DllImport("kernel32.dll")] internal static extern bool CloseHandle(IntPtr handle);

    const uint GENERIC_ALL = 0x10000000;
    const uint DESKTOP_READOBJECTS = 0x0001, DESKTOP_ENUMERATE = 0x0040;
    const uint CREATE_NO_WINDOW = 0x08000000;
    const uint CREATE_SUSPENDED = 0x4;
    const int UOI_NAME = 2;
    const int STARTF_USESTDHANDLES = 0x100;
    const uint HANDLE_FLAG_INHERIT = 1;

    public static string Current() {
        var name = new StringBuilder(256);
        int needed;
        if (!GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()), UOI_NAME, name, name.Capacity * 2, out needed))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "GetUserObjectInformationW");
        return name.ToString();
    }

    // The desktop's handle is held until the run is disposed of: a desktop
    // that nothing holds, and no thread has reached yet, is destroyed, and a
    // console program reaches it only once it first calls into user32. The
    // job doesn't end its processes with this one: if this process is ended
    // first, the command runs on to its own end, and cleans up after itself.
    public static HiddenRun Run(string desktop, string application, string commandLine, string directory) {
        var run = new HiddenRun();
        bool started = false;
        try {
            run.desktop = CreateDesktopW(desktop, IntPtr.Zero, IntPtr.Zero, 0, GENERIC_ALL, IntPtr.Zero);
            if (run.desktop == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateDesktopW");
            run.job = CreateJobObjectW(IntPtr.Zero, IntPtr.Zero);
            if (run.job == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateJobObjectW");

            var startup = new STARTUPINFO();
            startup.cb = Marshal.SizeOf(typeof(STARTUPINFO));
            startup.lpDesktop = @"WinSta0\" + desktop;
            startup.dwFlags = STARTF_USESTDHANDLES;
            startup.hStdInput = GetStdHandle(-10);
            startup.hStdOutput = GetStdHandle(-11);
            startup.hStdError = GetStdHandle(-12);
            foreach (var handle in new[] { startup.hStdInput, startup.hStdOutput, startup.hStdError })
                SetHandleInformation(handle, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
            PROCESS_INFORMATION information;
            // Suspended, so that it's in the job before it starts anything.
            if (!CreateProcessW(application, new StringBuilder(commandLine), IntPtr.Zero, IntPtr.Zero,
                    true, CREATE_SUSPENDED, IntPtr.Zero, directory, ref startup, out information))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateProcessW");
            run.process = information.hProcess;
            run.ProcessId = information.dwProcessId;
            if (!AssignProcessToJobObject(run.job, information.hProcess)) {
                int error = Marshal.GetLastWin32Error();
                TerminateProcess(information.hProcess, 1);
                CloseHandle(information.hThread);
                throw new Win32Exception(error, "AssignProcessToJobObject");
            }
            ResumeThread(information.hThread);
            CloseHandle(information.hThread);
            started = true;
            return run;
        } finally {
            if (!started) run.Dispose();
        }
    }

    static PROCESS_INFORMATION Create(string desktop, string application, string commandLine, string directory, uint flags) {
        var startup = new STARTUPINFO();
        startup.cb = Marshal.SizeOf(typeof(STARTUPINFO));
        startup.lpDesktop = @"WinSta0\" + desktop;
        PROCESS_INFORMATION information;
        if (!CreateProcessW(application, new StringBuilder(commandLine), IntPtr.Zero, IntPtr.Zero,
                false, flags, IntPtr.Zero, directory, ref startup, out information))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateProcessW");
        CloseHandle(information.hThread);
        return information;
    }

    public static int Start(string desktop, string application, string commandLine, string directory) {
        IntPtr handle = CreateDesktopW(desktop, IntPtr.Zero, IntPtr.Zero, 0, GENERIC_ALL, IntPtr.Zero);
        if (handle == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateDesktopW");
        try {
            PROCESS_INFORMATION information = Create(desktop, application, commandLine, directory, 0);
            // Until the program's first thread has attached to the desktop,
            // this handle is all that keeps the desktop alive: closed sooner,
            // the desktop goes, and the program exits as it starts (winver
            // did). A GUI program has attached once it waits for input.
            WaitForInputIdle(information.hProcess, 30000);
            CloseHandle(information.hProcess);
            return information.dwProcessId;
        } finally {
            CloseDesktop(handle);
        }
    }

    public static IntPtr Open(string desktop) {
        IntPtr handle = OpenDesktopW(desktop, 0, false, GENERIC_ALL);
        if (handle == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "OpenDesktopW " + desktop);
        return handle;
    }

    public static void Close(IntPtr handle) { CloseDesktop(handle); }

    // Without CREATE_NO_WINDOW, a console program gets a console window,
    // which Windows 11 may hand to Windows Terminal: a process of its own,
    // which lpDesktop doesn't bind, so its window would likely open where the
    // user sees it (inferred, not observed).
    public static int StartConsoleless(string desktop, string application, string commandLine, string directory) {
        PROCESS_INFORMATION information = Create(desktop, application, commandLine, directory, CREATE_NO_WINDOW);
        CloseHandle(information.hProcess);
        return information.dwProcessId;
    }

    public static bool Exists(string desktop) {
        IntPtr handle = OpenDesktopW(desktop, 0, false, DESKTOP_READOBJECTS);
        if (handle == IntPtr.Zero) return false;
        CloseDesktop(handle);
        return true;
    }

    public static List<string> Windows(string desktop) {
        var found = new List<string>();
        IntPtr handle = OpenDesktopW(desktop, 0, false, DESKTOP_READOBJECTS | DESKTOP_ENUMERATE);
        if (handle == IntPtr.Zero) return found;
        try {
            EnumDesktopWindows(handle, (window, parameter) => {
                if (!IsWindowVisible(window)) return true;
                int id; GetWindowThreadProcessId(window, out id);
                var title = new StringBuilder(256); GetWindowTextW(window, title, title.Capacity);
                var type = new StringBuilder(256); GetClassNameW(window, type, type.Capacity);
                found.Add(id + "\t" + type + "\t" + title);
                return true;
            }, IntPtr.Zero);
        } finally {
            CloseDesktop(handle);
        }
        return found;
    }
}
'@
}
