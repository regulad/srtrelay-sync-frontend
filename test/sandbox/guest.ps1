# What install.ps1 runs on, as the sandbox's signed-in user, in Windows
# PowerShell 5.1. The window helpers are ChronoTV's (test/sandbox/guest.ps1
# in regulad/ChronoTV).

$ErrorActionPreference = 'Stop'
$out = 'C:\out'
# Where the MSI installs the frontend, and its Start menu shortcut
# (installer/src/main.rs).
$Folder = 'C:\Program Files\srtrelay-sync-frontend'
$Exe = "$Folder\srtrelay-sync-frontend.exe"
$Shortcut = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\srtrelay-sync-frontend.lnk"
$Pipe = 'srtrelay-sync-frontend'

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
# Windows Installer's pages, driven by window messages. Windows PowerShell
# compiles it as C# 5.
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class Win {
    public delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);

    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc proc, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "SendMessageW")]
    static extern IntPtr SendMessageText(IntPtr hwnd, uint msg, IntPtr wParam, StringBuilder lParam);

    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);

    public static List<IntPtr> TopLevel() {
        List<IntPtr> found = new List<IntPtr>();
        EnumWindows(delegate (IntPtr h, IntPtr l) { found.Add(h); return true; }, IntPtr.Zero);
        return found;
    }

    public static List<IntPtr> Children(IntPtr parent) {
        List<IntPtr> found = new List<IntPtr>();
        EnumChildWindows(parent, delegate (IntPtr h, IntPtr l) { found.Add(h); return true; }, IntPtr.Zero);
        return found;
    }

    public static uint Pid(IntPtr hwnd) {
        uint pid;
        GetWindowThreadProcessId(hwnd, out pid);
        return pid;
    }

    // WM_GETTEXT, which reads a control's text in another process, where
    // GetWindowText reads only a window's caption.
    public static string Text(IntPtr hwnd) {
        int length = SendMessage(hwnd, 0x000E, IntPtr.Zero, IntPtr.Zero).ToInt32();
        StringBuilder text = new StringBuilder(length + 1);
        SendMessageText(hwnd, 0x000D, new IntPtr(length + 1), text);
        return text.ToString();
    }
}
'@

# The whole screen, for whoever reads a failed run afterward. A session with
# no screen to copy fails here, which is only reported.
function Save-Screen([string] $Name) {
    try {
        $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
        $bmp.Save("$out\$Name.png", [Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
    } catch {
        "no screenshot ${Name}: $_"
    }
}

# A control's text as it reads: without its access key's ampersand or the
# style Windows Installer names in braces.
function Get-ControlText([IntPtr] $Control) {
    ([Win]::Text($Control) -replace '^\{[\\&][^}]*\}', '') -replace '&', ''
}

# A visible control of $Window whose text is like $Text, or $null.
function Find-Control([IntPtr] $Window, [string] $Text) {
    foreach ($c in [Win]::Children($Window)) {
        if ([Win]::IsWindowVisible($c) -and (Get-ControlText $c) -like $Text) { return $c }
    }
}

# Presses a button as a click does: BN_CLICKED, in WM_COMMAND, to its parent.
function Push-Button([IntPtr] $Window, [string] $Text) {
    $button = Find-Control $Window $Text
    if ($null -eq $button) { throw "no $Text button" }
    if (-not [Win]::IsWindowEnabled($button)) { throw "$Text is grayed out" }
    [Win]::PostMessage([Win]::GetParent($button), 0x0111, [IntPtr][Win]::GetDlgCtrlID($button), $button) | Out-Null
}

# Whether a checkbox is ticked (BM_GETCHECK).
function Test-Checked([IntPtr] $Box) {
    [Win]::SendMessage($Box, 0x00F0, [IntPtr]::Zero, [IntPtr]::Zero).ToInt32() -eq 1
}

# Waits up to $Minutes for the clock to pass the check, which the probe
# reports as disciplined, and says whether it did.
function Wait-Clock([int] $Minutes = 6) {
    $deadline = (Get-Date).AddMinutes($Minutes)
    do {
        Start-Sleep -Seconds 10
        $probe = & C:\probe\srtrelay-sync-frontend-timesync-probe.exe
        if ($LASTEXITCODE -ne 0) { throw "the clock probe exited with $LASTEXITCODE" }
    } until (($probe -match '\(disciplined\)') -or (Get-Date) -gt $deadline)
    $probe | Out-Host
    [bool]($probe -match '\(disciplined\)')
}

# The frontend's running copies, as processes of the installed program.
function Get-Frontend {
    @(Get-Process -Name srtrelay-sync-frontend -ErrorAction SilentlyContinue)
}

# Waits up to $Seconds for a copy of the frontend to run and hold its pipe,
# and returns it.
function Wait-Frontend([int] $Seconds = 30) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do {
        $running = Get-Frontend
        # A pipe whose name .NET can't take as a path's throws.
        $pipes = try { [IO.Directory]::GetFiles('\\.\pipe\') } catch { @() }
        if ($running -and $pipes -contains "\\.\pipe\$Pipe") { return $running[0] }
        Start-Sleep -Milliseconds 500
    } while ($sw.Elapsed.TotalSeconds -lt $Seconds)
    throw "the frontend didn't start, or holds no pipe, in $Seconds s"
}

# msiexec, without its pages, logging to C:\out\$Log. Returns its exit code.
function Invoke-Msi([string[]] $Arguments, [string] $Log, [int] $Minutes = 10) {
    $p = Start-Process msiexec.exe -PassThru -ArgumentList ($Arguments + '/qn', '/l*v', "`"$out\$Log`"")
    # Without its handle taken while it runs, its ExitCode stays empty.
    $null = $p.Handle
    if (-not $p.WaitForExit($Minutes * 60000)) { throw "msiexec $($Arguments -join ' ') didn't end in $Minutes minutes" }
    "msiexec $($Arguments -join ' '): exit $($p.ExitCode)" | Out-Host
    $p.ExitCode
}

# QuitFrontend's lines in an install's log.
function Get-QuitLines([string] $Log) {
    Select-String -Path "$out\$Log" -Pattern '^QuitFrontend: ' | ForEach-Object { $_.Line.Trim() }
}
