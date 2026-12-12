# Window functions for the helpers that drive vMix's windows from its hidden
# desktop (invoke-helper.ps1 starts them there). Dot-source it; the helper
# sets $Log, the file Write-Log appends to.
#
# Input from outside can't reach a desktop nobody sees: SendInput goes to the
# input desktop, and SwitchDesktop would show this one. So a helper on the
# same desktop sends or posts window messages to vMix's controls, which work
# from any process on that desktop. What vMix 30.0.0.38's WinForms controls
# answered to (2026-12-09):
#   - vMix's own buttons, such as Add Input and the Replay controller's,
#     ignore BM_CLICK and a BN_CLICKED to their parent: they act on a mouse
#     click, posted at their center (Send-MouseClick). A dialog's OK button
#     takes either.
#   - A list box takes LB_SETCURSEL, then LBN_SELCHANGE to its parent.
#   - A combo box: see Select-ComboItem.
#   - GetWindowText returns '' for another process's edit or combo box: only
#     WM_GETTEXT returns their text (WindowText).
if (-not ('VMixWindow' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public static class VMixWindow {
    public delegate bool EnumProc(IntPtr window, IntPtr parameter);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr window, StringBuilder text, int count);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr window, StringBuilder text, int count);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out RECT rect);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out int processId);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr w, StringBuilder l, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr w, string l, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool PostMessageW(IntPtr window, uint message, IntPtr w, IntPtr l);

    // Sent messages give up after 5 s, and on a window that has stopped
    // responding (SMTO_ABORTIFHUNG), so a stuck vMix can't hold a helper.
    const uint SMTO_ABORTIFHUNG = 2, TIMEOUT = 5000;
    const uint WM_GETTEXT = 0x000D, WM_GETTEXTLENGTH = 0x000E;
    const uint LB_GETTEXT = 0x0189, LB_GETTEXTLEN = 0x018A, CB_GETLBTEXT = 0x0148, CB_GETLBTEXTLEN = 0x0149;

    public static string Text(IntPtr window) { var s = new StringBuilder(512); GetWindowTextW(window, s, s.Capacity); return s.ToString(); }
    public static string Class(IntPtr window) { var s = new StringBuilder(256); GetClassNameW(window, s, s.Capacity); return s.ToString(); }
    public static int OwnerOf(IntPtr window) { int id; GetWindowThreadProcessId(window, out id); return id; }
    public static List<IntPtr> Top() {
        var found = new List<IntPtr>();
        EnumWindows((w, p) => { found.Add(w); return true; }, IntPtr.Zero);
        return found;
    }
    public static List<IntPtr> Descendants(IntPtr parent) {
        var found = new List<IntPtr>();
        EnumChildWindows(parent, (w, p) => { found.Add(w); return true; }, IntPtr.Zero);
        return found;
    }
    static void Check(IntPtr ok) {
        if (ok == IntPtr.Zero) { int e = Marshal.GetLastWin32Error(); throw new Win32Exception(e, "SendMessageTimeoutW: " + new Win32Exception(e).Message); }
    }
    public static long Send(IntPtr window, uint message, long w, long l) {
        IntPtr result; Check(SendMessageTimeoutW(window, message, new IntPtr(w), new IntPtr(l), SMTO_ABORTIFHUNG, TIMEOUT, out result)); return result.ToInt64();
    }
    public static long SendText(IntPtr window, uint message, long w, string l) {
        IntPtr result; Check(SendMessageTimeoutW(window, message, new IntPtr(w), l, SMTO_ABORTIFHUNG, TIMEOUT, out result)); return result.ToInt64();
    }
    static string Get(IntPtr window, uint lengthMessage, uint textMessage, int index) {
        IntPtr result;
        Check(SendMessageTimeoutW(window, lengthMessage, new IntPtr(index), IntPtr.Zero, SMTO_ABORTIFHUNG, TIMEOUT, out result));
        int length = result.ToInt32();
        if (length < 0) return null;
        var s = new StringBuilder(length + 1);
        // WM_GETTEXT takes the buffer's size; the item messages, the index.
        Check(SendMessageTimeoutW(window, textMessage, new IntPtr(textMessage == WM_GETTEXT ? s.Capacity : index), s, SMTO_ABORTIFHUNG, TIMEOUT, out result));
        return s.ToString();
    }
    public static string WindowText(IntPtr window) { return Get(window, WM_GETTEXTLENGTH, WM_GETTEXT, 0); }
    public static string ListItem(IntPtr list, int index) { return Get(list, LB_GETTEXTLEN, LB_GETTEXT, index); }
    public static string ComboItem(IntPtr combo, int index) { return Get(combo, CB_GETLBTEXTLEN, CB_GETLBTEXT, index); }
}
'@
}
$WM_COMMAND = 0x0111; $WM_SETTEXT = 0x000C; $BM_CLICK = 0x00F5
$WM_MOUSEMOVE = 0x0200; $WM_LBUTTONDOWN = 0x0201; $WM_LBUTTONUP = 0x0202; $MK_LBUTTON = 1
$LB_GETCOUNT = 0x018B; $LB_SETCURSEL = 0x0186; $LBN_SELCHANGE = 1
$CB_GETCOUNT = 0x0146; $CB_GETCURSEL = 0x0147; $CB_SETCURSEL = 0x014E; $CBN_SELCHANGE = 1; $CBN_SELENDOK = 9

function Write-Log([string] $text) { Add-Content -LiteralPath $Log -Value ('{0:HH:mm:ss.fff} {1}' -f (Get-Date), $text) }

function Get-Rect([IntPtr] $window) { $r = [VMixWindow+RECT]::new(); [void] [VMixWindow]::GetWindowRect($window, [ref] $r); $r }

# One line per window: handle, class, text, visibility and screen rectangle.
function Format-Window([IntPtr] $window) {
    $r = Get-Rect $window
    '{0} [{1}] "{2}" visible={3} rect={4},{5},{6}x{7}' -f $window, [VMixWindow]::Class($window), [VMixWindow]::Text($window),
        [int][VMixWindow]::IsWindowVisible($window), $r.Left, $r.Top, ($r.Right - $r.Left), ($r.Bottom - $r.Top)
}

# vMix's visible top-level windows.
function Get-VMixWindow {
    $vmix = @(Get-Process -Name vMix64 -ErrorAction SilentlyContinue | ForEach-Object Id)
    @([VMixWindow]::Top() | Where-Object { $vmix -contains [VMixWindow]::OwnerOf($_) -and [VMixWindow]::IsWindowVisible($_) })
}

# The windows of vMix's that weren't among -Before, once one appears or
# -Seconds pass.
function Wait-VMixWindow([IntPtr[]] $Before, [int] $Seconds) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        Start-Sleep -Milliseconds 300
        $new = @(Get-VMixWindow | Where-Object { $Before -notcontains $_ })
    } until ($new.Count -gt 0 -or (Get-Date) -gt $deadline)
    $new
}

# Waits up to -Seconds for -Window's thread to answer a message (WM_NULL):
# a window vMix has just opened, or a tab it has just switched to, can be busy
# for longer than a sent message's 5 s. vMix's Add Input window was, with four
# virtual cameras attached (vMix 30.0.0.38, 2026-12-11). Logs the wait if it
# took a second or more.
function Wait-Responsive([IntPtr] $Window, [int] $Seconds = 60) {
    $started = Get-Date
    while ($true) {
        try { [void] [VMixWindow]::Send($Window, 0, 0, 0); break }
        catch {
            if (((Get-Date) - $started).TotalSeconds -gt $Seconds) { throw "$(Format-Window $Window) didn't answer within $Seconds s: $_" }
            Start-Sleep -Milliseconds 500
        }
    }
    $waited = ((Get-Date) - $started).TotalSeconds
    if ($waited -ge 1) { Write-Log ('"{0}" answered after {1:0.0} s' -f [VMixWindow]::Text($Window), $waited) }
}

# Logs the text of each new window and of its controls, such as an error
# message vMix showed.
function Write-NewWindow([IntPtr[]] $Before) {
    foreach ($window in Get-VMixWindow | Where-Object { $Before -notcontains $_ }) {
        Write-Log "new window: $(Format-Window $window)"
        foreach ($c in [VMixWindow]::Descendants($window) | Where-Object { [VMixWindow]::IsWindowVisible($_) }) {
            $text = [VMixWindow]::WindowText($c); if ($text) { Write-Log "  $text" }
        }
    }
}

# The first visible control under -Root with this text, of a class matching -Class.
function Find-Control([IntPtr] $Root, [string] $Text, [string] $Class = 'BUTTON') {
    [VMixWindow]::Descendants($Root) | Where-Object {
        [VMixWindow]::IsWindowVisible($_) -and [VMixWindow]::Text($_) -eq $Text -and [VMixWindow]::Class($_) -match $Class
    } | Select-Object -First 1
}

# The combo box to the right of a label, on its row.
function Find-ComboRightOf([IntPtr] $Root, [IntPtr] $Label) {
    $l = Get-Rect $Label
    [VMixWindow]::Descendants($Root) | Where-Object { [VMixWindow]::IsWindowVisible($_) -and [VMixWindow]::Class($_) -match 'COMBOBOX' } |
        Where-Object { $r = Get-Rect $_; [Math]::Abs($r.Top - $l.Top) -le 6 -and $r.Left -gt $l.Left } |
        Sort-Object { (Get-Rect $_).Left } | Select-Object -First 1
}

# A mouse click, posted at the control's center.
function Send-MouseClick([IntPtr] $Control) {
    $r = Get-Rect $Control
    $at = [IntPtr] (((($r.Bottom - $r.Top) / 2) -shl 16) -bor (($r.Right - $r.Left) / 2))
    [void] [VMixWindow]::PostMessageW($Control, $WM_MOUSEMOVE, [IntPtr]::Zero, $at)
    [void] [VMixWindow]::PostMessageW($Control, $WM_LBUTTONDOWN, [IntPtr] $MK_LBUTTON, $at)
    Start-Sleep -Milliseconds 80
    [void] [VMixWindow]::PostMessageW($Control, $WM_LBUTTONUP, [IntPtr]::Zero, $at)
}

# WM_COMMAND to a control's parent, as the control's own notification.
function Send-Notification([IntPtr] $Control, [int] $Code, [switch] $Post) {
    $w = ($Code -shl 16) -bor ([VMixWindow]::GetDlgCtrlID($Control) -band 0xFFFF)
    $parent = [VMixWindow]::GetParent($Control)
    if ($Post) { [void] [VMixWindow]::PostMessageW($parent, $WM_COMMAND, [IntPtr] $w, $Control) }
    else { [void] [VMixWindow]::Send($parent, $WM_COMMAND, $w, $Control.ToInt64()) }
}

function Get-ComboItem([IntPtr] $Combo) {
    $count = [VMixWindow]::Send($Combo, $CB_GETCOUNT, 0, 0)
    if ($count -gt 0) { foreach ($i in 0..($count - 1)) { [VMixWindow]::ComboItem($Combo, $i) } }
}

# Chooses the item whose text is -Item, ignoring runs of whitespace (vMix
# lists an input titled "SRT 10001" as "SRT  10001"). CB_SETCURSEL changes
# the selection without telling the form, so the parent is told as a user's
# choice tells it, with CBN_SELENDOK then CBN_SELCHANGE, which WinForms
# reflects to the combo box as its selection events. They're posted, since
# a handler may open a modal window. A posted click on the combo box isn't
# used: after one, the combo box's handle was gone (vMix 30.0.0.38).
function Select-ComboItem([IntPtr] $Combo, [string] $Item) {
    $items = @(Get-ComboItem $Combo)
    $normal = { param($s) ($s -replace '\s+', ' ').Trim() }
    $index = -1
    for ($i = 0; $i -lt $items.Count; $i++) { if ((& $normal $items[$i]) -eq (& $normal $Item)) { $index = $i; break } }
    if ($index -lt 0) { throw "no '$Item' among $($items -join ' | ')" }
    [void] [VMixWindow]::Send($Combo, $CB_SETCURSEL, $index, 0)
    Send-Notification $Combo $CBN_SELENDOK -Post
    Send-Notification $Combo $CBN_SELCHANGE -Post
    Start-Sleep -Milliseconds 500
    Write-Log "chose '$($items[$index])'"
}

# The text of the item a combo box shows.
function Get-ComboSelection([IntPtr] $Combo) {
    $index = [VMixWindow]::Send($Combo, $CB_GETCURSEL, 0, 0)
    if ($index -ge 0) { [VMixWindow]::ComboItem($Combo, $index) }
}
