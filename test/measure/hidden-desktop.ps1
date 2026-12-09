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
#     terminal window opens anywhere, and returns its process ID.
# A desktop lasts while a handle to it is open or a thread runs on it, so
# once everything started on it has exited, Exists() is false.
if (-not ('HiddenDesktop' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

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
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desktop);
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
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

    const uint GENERIC_ALL = 0x10000000;
    const uint DESKTOP_READOBJECTS = 0x0001, DESKTOP_ENUMERATE = 0x0040;
    const uint CREATE_NO_WINDOW = 0x08000000;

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
