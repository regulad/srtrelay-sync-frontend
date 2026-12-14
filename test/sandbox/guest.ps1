# What install.ps1 and shots.ps1 run on, as the sandbox's signed-in user, in
# Windows PowerShell 5.1. The window helpers are ChronoTV's
# (test/sandbox/guest.ps1 in regulad/ChronoTV).

$ErrorActionPreference = 'Stop'
$out = 'C:\out'
# Where the MSI installs the frontend, and its Start menu shortcut
# (installer/src/main.rs).
$Folder = 'C:\Program Files\srtrelay-sync-frontend'
$Exe = "$Folder\srtrelay-sync-frontend.exe"
$Shortcut = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\srtrelay-sync-frontend.lnk"
$Pipe = 'srtrelay-sync-frontend'

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
# Windows Installer's pages, driven by window messages and captured.
# Windows PowerShell compiles it as C# 5.
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public static class Win {
    public delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc proc, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint attachTo, bool on);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr hwnd);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "SendMessageW")]
    static extern IntPtr SendMessageText(IntPtr hwnd, uint msg, IntPtr wParam, StringBuilder lParam);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out RECT value, int size);

    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr hwnd, IntPtr rect, IntPtr region, uint flags);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();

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

    // Brings a window to the foreground, which Windows lets only the
    // foreground's own input do, so this thread joins it for the call.
    // Returns whether the window is in the foreground.
    public static bool Activate(IntPtr hwnd) {
        IntPtr foreground = GetForegroundWindow();
        if (foreground == hwnd) return true;
        uint pid;
        uint theirs = foreground == IntPtr.Zero ? 0 : GetWindowThreadProcessId(foreground, out pid);
        uint mine = GetCurrentThreadId();
        bool attached = theirs != 0 && theirs != mine && AttachThreadInput(mine, theirs, true);
        try {
            BringWindowToTop(hwnd);
            SetForegroundWindow(hwnd);
        } finally {
            if (attached) AttachThreadInput(mine, theirs, false);
        }
        return GetForegroundWindow() == hwnd;
    }

    // WM_GETTEXT, which reads a control's text in another process, where
    // GetWindowText reads only a window's caption.
    public static string Text(IntPtr hwnd) {
        int length = SendMessage(hwnd, 0x000E, IntPtr.Zero, IntPtr.Zero).ToInt32();
        StringBuilder text = new StringBuilder(length + 1);
        SendMessageText(hwnd, 0x000D, new IntPtr(length + 1), text);
        return text.ToString();
    }

    // The window as it's drawn, without the borders it resizes by
    // (DWMWA_EXTENDED_FRAME_BOUNDS), in physical pixels.
    public static RECT Frame(IntPtr hwnd) {
        RECT r;
        int hr = DwmGetWindowAttribute(hwnd, 9, out r, Marshal.SizeOf(typeof(RECT)));
        if (hr != 0) throw new Win32Exception(hr);
        return r;
    }
}
'@
# Physical pixels everywhere, as the frame's bounds are.
[Win]::SetProcessDPIAware() | Out-Null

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

# A window as it's drawn, as $Name.png in C:\out: brought to the front, with
# the pointer off it and without keyboard cues (focus rectangles and
# underlined access keys), as someone using a mouse sees it. The sandbox draws
# its screen whether or not anything shows its window.
function Save-Window([IntPtr] $Window, [string] $Name) {
    if (-not [Win]::Activate($Window)) { "$Name isn't in the foreground, so it may be drawn inactive" }
    [Win]::SetCursorPos(0, 0) | Out-Null
    # UIS_SET, UISF_HIDEFOCUS | UISF_HIDEACCEL: WM_CHANGEUISTATE to the
    # window, and WM_UPDATEUISTATE to each control, in case a dialog keeps the
    # first from them. A control takes the state without drawing itself
    # again, so all of them are drawn again (RDW_INVALIDATE | RDW_ERASE |
    # RDW_ALLCHILDREN | RDW_UPDATENOW).
    $hide = [IntPtr]0x30001
    [Win]::SendMessage($Window, 0x0127, $hide, [IntPtr]::Zero) | Out-Null
    foreach ($c in [Win]::Children($Window)) { [Win]::SendMessage($c, 0x0128, $hide, [IntPtr]::Zero) | Out-Null }
    [Win]::RedrawWindow($Window, [IntPtr]::Zero, [IntPtr]::Zero, 0x0185) | Out-Null
    Start-Sleep -Milliseconds 500
    $r = [Win]::Frame($Window)
    $size = New-Object Drawing.Size ($r.Right - $r.Left), ($r.Bottom - $r.Top)
    $bmp = New-Object Drawing.Bitmap $size.Width, $size.Height
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $size)
    $bmp.Save("$out\$Name.png", [Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    "$Name.png: $($size.Width) x $($size.Height)" | Out-Host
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

# Fails unless a checkbox of $Page whose text is like $Text is there, ticked
# or not as $Ticked says, and grayed out or not as $Grayed says.
function Assert-Box([IntPtr] $Page, [string] $Text, [bool] $Ticked, [bool] $Grayed = $false) {
    $box = Find-Control $Page $Text
    if ($null -eq $box) { throw "there's no checkbox $Text" }
    if ((Test-Checked $box) -ne $Ticked) { throw "$Text is $(('unticked', 'ticked')[[int](Test-Checked $box)])" }
    if ([Win]::IsWindowEnabled($box) -eq $Grayed) { throw "$Text is $(('grayed out', 'enabled')[[int][Win]::IsWindowEnabled($box)])" }
}

# msiexec with its pages, for the MSI at $Package, logging to C:\out\$Log.
# It runs elevated, as everything the sandbox's user starts does, so Install
# shows no UAC shield, as it does where UAC is on.
function Start-Setup([string] $Package, [string] $Log) {
    $p = Start-Process msiexec.exe -PassThru -ArgumentList '/i', "`"$Package`"", '/l*v', "`"$out\$Log`""
    # Without its handle taken while it runs, its ExitCode stays empty.
    $null = $p.Handle
    $p
}

# The page of setup whose title is $Title, once it shows.
function Wait-Page([Diagnostics.Process] $Setup, [string] $Title, [int] $Seconds = 120) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        foreach ($w in [Win]::TopLevel()) {
            if ([Win]::Pid($w) -eq $Setup.Id -and [Win]::IsWindowVisible($w) -and $null -ne (Find-Control $w $Title)) {
                # Drawn whole.
                Start-Sleep -Seconds 1
                return $w
            }
        }
        if ($Setup.HasExited) { throw "setup ended ($($Setup.ExitCode)) before its $Title page" }
        Start-Sleep -Milliseconds 500
    }
    throw "setup never showed its $Title page"
}

# Presses Finish on the last page, and fails unless setup then ends, and
# succeeds.
function Complete-Setup([Diagnostics.Process] $Setup, [IntPtr] $Page) {
    Push-Button $Page 'Finish'
    if (-not $Setup.WaitForExit(60000)) { throw "setup didn't end" }
    if ($Setup.ExitCode -ne 0) { throw "setup ended with $($Setup.ExitCode)" }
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

# The vMix actions' lines in an install's log.
function Get-VMixLines([string] $Log) {
    Select-String -Path "$out\$Log" -Pattern '^(CheckVMix|ApplyVMix|RemoveVMix|DisableAuditing): ' |
        ForEach-Object { $_.Line.Trim() }
}

# A stand-in for vMix, which the sandbox doesn't have: Windows' ping, as
# vMix64.exe where vMix's installer puts it, with vMix's uninstall entry in
# the registry's 32-bit view naming its folder (crates/srtrelay-sync-frontend-
# msi-ca/src/vmix.rs). Run, it pings for $PingSeconds, as long as a test
# needs vMix to run, and its start and exit are what the tasks wait for.
$VMixFolder = 'C:\Program Files (x86)\vMix\'
$VMixExe = "${VMixFolder}vMix64.exe"
$VMixEntry = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{93D664E9-E81E-4277-9E90-6CDABAC7208F}_is1'
$TaskFolder = '\srtrelay-sync-frontend\'
$Record = 'HKLM:\SOFTWARE\srtrelay-sync-frontend'
# Audit Process Creation's and Audit Process Termination's GUIDs (Microsoft
# Learn, "Auditing Constants"), which name them in any language.
$Subcategories = @{
    'Process Creation'    = '{0CCE922B-69AE-11D9-BED3-505054503030}'
    'Process Termination' = '{0CCE922C-69AE-11D9-BED3-505054503030}'
}

function Install-FakeVMix {
    New-Item -ItemType Directory -Force $VMixFolder | Out-Null
    Copy-Item "$env:SystemRoot\System32\PING.EXE" $VMixExe
    New-Item -Force $VMixEntry | Out-Null
    New-ItemProperty $VMixEntry -Name InstallLocation -Value $VMixFolder | Out-Null
    New-ItemProperty $VMixEntry -Name DisplayName -Value 'vMix (stand-in)' | Out-Null
}

# Starts the stand-in, for $Seconds at most.
function Start-FakeVMix([int] $Seconds = 600) {
    Start-Process $VMixExe -PassThru -WindowStyle Hidden -ArgumentList '-n', $Seconds, '127.0.0.1'
}

# The tasks in the frontend's folder, by name.
function Get-VMixTasks {
    @(Get-ScheduledTask -TaskPath $TaskFolder -ErrorAction SilentlyContinue | ForEach-Object TaskName | Sort-Object)
}

# What the audit policy audits for $Name, as auditpol says it: `Success`,
# `No Auditing`, and so on.
function Get-Auditing([string] $Name) {
    $csv = auditpol.exe /get "/subcategory:$($Subcategories[$Name])" /r
    if ($LASTEXITCODE -ne 0) { throw "auditpol couldn't read $Name ($LASTEXITCODE)" }
    ($csv | Where-Object { $_ } | ConvertFrom-Csv).'Inclusion Setting'
}

# Fails unless the frontend's folder holds exactly the tasks $Expected, and
# ApplyVMix recorded that, with each one's auditing on.
function Assert-VMixTasks([string] $When, [string[]] $Expected) {
    $tasks = Get-VMixTasks
    "after ${When}: tasks: $($tasks -join ', ')" | Out-Host
    if (($tasks -join '|') -ne (($Expected | Sort-Object) -join '|')) { throw "after $When, the tasks are $($tasks -join ', '), not $($Expected -join ', ')" }
    $recorded = Get-ItemProperty $Record -ErrorAction SilentlyContinue
    foreach ($pair in @(('Open with vMix', 'OpenWithVMix', 'Process Creation'), ('Close with vMix', 'CloseWithVMix', 'Process Termination'))) {
        $want = [int]($Expected -contains $pair[0])
        if ($null -eq $recorded -or $recorded.($pair[1]) -ne $want) { throw "after $When, $($pair[1]) isn't recorded as $want" }
        if ($want -and (Get-Auditing $pair[2]) -notmatch '^Success') { throw "after $When, $($pair[2]) doesn't audit successes" }
    }
}

# Waits up to $Seconds for $Process to exit, and says whether it did.
function Wait-Exit([Diagnostics.Process] $Process, [int] $Seconds = 30) {
    $Process.WaitForExit($Seconds * 1000)
}
