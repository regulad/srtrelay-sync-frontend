<#
.SYNOPSIS
screenshots.ps1's helper on srtrelay-sync-frontend's hidden desktop: works the
frontend's window, and saves what it shows as PNGs.

.DESCRIPTION
invoke-helper.ps1 (test/measure/ui) starts it on the frontend's desktop, where
window messages reach the frontend's windows, as nothing from outside can. It
saves a window with PrintWindow, which draws it on a desktop that nothing
shows, cut to the frame DWM gives it: the window's own rectangle holds borders
that only take the pointer, which come out black.

-Phase Adopt: Tools > Adopt SRT callers on -Preset, saving the summary it shows
as adopt-summary.png.

-Phase Window: once each of -Sources has a caller, the window as
window-running.png, then File > Quit, which asks nothing of a document that's
saved.
#>
param(
    [Parameter(Mandatory)] [string] $Log,
    [Parameter(Mandatory)] [ValidateSet('Adopt', 'Window')] [string] $Phase,
    [Parameter(Mandatory)] [string] $Out,
    [string] $Preset,
    [int] $Sources = 3,
    # The window's size in its picture, in pixels at 96 DPI.
    [int] $Width = 1200,
    [int] $Height = 820
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\measure\ui\window.ps1')
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class Shot {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr window, IntPtr dc, uint flags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out RECT rect);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out RECT rect, int size);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr window, IntPtr rect, IntPtr region, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr window);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, IntPtr processId);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern IntPtr GetMenu(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr GetSubMenu(IntPtr menu, int index);
    [DllImport("user32.dll")] public static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll")] public static extern uint GetMenuItemID(IntPtr menu, int index);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetMenuStringW(IntPtr menu, uint item, StringBuilder text, int max, uint flags);
}
'@

# Physical pixels everywhere, as PrintWindow and DWM's frame are.
[void] [Shot]::SetThreadDpiAwarenessContext([IntPtr] -4)
$frontend = @(Get-Process -Name srtrelay-sync-frontend | ForEach-Object Id)

# The frontend's visible top-level window of a class like -Class.
function Get-Owned([string] $Class) {
    [VMixWindow]::Top() | Where-Object {
        $frontend -contains [VMixWindow]::OwnerOf($_) -and [VMixWindow]::Class($_) -like $Class -and [VMixWindow]::IsWindowVisible($_)
    } | Select-Object -First 1
}
function Get-Main { Get-Owned '*Walk_MainWindow*' }

# A dialog of the frontend's other than -Not, once one shows.
function Wait-Dialog([IntPtr] $Not = [IntPtr]::Zero, [int] $Seconds = 20) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $d = [VMixWindow]::Top() | Where-Object {
            $_ -ne $Not -and $frontend -contains [VMixWindow]::OwnerOf($_) -and [VMixWindow]::Class($_) -eq '#32770' -and [VMixWindow]::IsWindowVisible($_)
        } | Select-Object -First 1
        if ($d) {
            # Drawn whole.
            Start-Sleep -Milliseconds 700
            return $d
        }
        Start-Sleep -Milliseconds 200
    } until ((Get-Date) -gt $deadline)
    $null
}
function Wait-Gone([IntPtr] $Window, [int] $Seconds = 20) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ([VMixWindow]::IsWindowVisible($Window)) {
        if ((Get-Date) -gt $deadline) { throw "'$([VMixWindow]::Text($Window))' is still open after $Seconds s" }
        Start-Sleep -Milliseconds 200
    }
}

# Chooses a menu's item by the menu's place in the menu bar and the item's
# text, without its access key's ampersand or its shortcut, as WM_COMMAND
# with the item's ID, which is what choosing it sends.
function Invoke-Menu([int] $Menu, [string] $Item) {
    $main = Get-Main
    $sub = [Shot]::GetSubMenu([Shot]::GetMenu($main), $Menu)
    for ($i = 0; $i -lt [Shot]::GetMenuItemCount($sub); $i++) {
        $text = [Text.StringBuilder]::new(256)
        # MF_BYPOSITION.
        [void] [Shot]::GetMenuStringW($sub, $i, $text, $text.Capacity, 0x400)
        if ((($text.ToString() -split "`t")[0] -replace '&', '') -eq $Item) {
            Write-Log "choosing $Item"
            [void] [VMixWindow]::PostMessageW($main, $WM_COMMAND, [IntPtr] [long] [Shot]::GetMenuItemID($sub, $i), [IntPtr]::Zero)
            return
        }
    }
    throw "menu $Menu has no item $Item"
}

function Get-DialogText([IntPtr] $Dialog) {
    ([VMixWindow]::Descendants($Dialog) | Where-Object { [VMixWindow]::Class($_) -eq 'Static' } |
        ForEach-Object { [VMixWindow]::WindowText($_) } | Where-Object { $_ }) -join "`n"
}

# Presses a dialog's button by its ID, or its first if -Id is negative.
function Push-Button([IntPtr] $Dialog, [int] $Id) {
    $buttons = @([VMixWindow]::Descendants($Dialog) | Where-Object { [VMixWindow]::Class($_) -eq 'Button' -and [VMixWindow]::IsWindowVisible($_) })
    $button = if ($Id -ge 0) { $buttons | Where-Object { [VMixWindow]::GetDlgCtrlID($_) -eq $Id } | Select-Object -First 1 } else { $buttons[0] }
    if (-not $button) { throw "'$([VMixWindow]::Text($Dialog))' has no button $Id" }
    Write-Log "pressing $([VMixWindow]::WindowText($button))"
    [void] [VMixWindow]::PostMessageW($button, $BM_CLICK, [IntPtr]::Zero, [IntPtr]::Zero)
}

# The file name's box of a dialog of GetOpenFileName's: the edit control
# inside the combo box cmb13 (1148).
function Set-FileName([IntPtr] $Dialog, [string] $Path) {
    $edit = [VMixWindow]::Descendants($Dialog) | Where-Object {
        [VMixWindow]::Class($_) -eq 'Edit' -and [VMixWindow]::IsWindowVisible($_) -and [VMixWindow]::GetDlgCtrlID([VMixWindow]::GetParent($_)) -eq 1148
    } | Select-Object -First 1
    if (-not $edit) { throw "'$([VMixWindow]::Text($Dialog))' has no file name box" }
    [void] [VMixWindow]::SendText($edit, $WM_SETTEXT, 0, $Path)
}

# Saves the window as $Out\<Name>.png, as someone using a mouse sees it while
# it's in front: drawn active, without keyboard cues (focus rectangles and
# underlined access keys), cut to its frame.
function Save-Shot([IntPtr] $Window, [string] $Name) {
    # WM_CHANGEUISTATE to the window and WM_UPDATEUISTATE to each control,
    # UIS_SET with UISF_HIDEFOCUS | UISF_HIDEACCEL, as ChronoTV's screenshots
    # do (Save-Window in its test/sandbox/guest.ps1); then WM_NCACTIVATE, for
    # an active title bar, and every control drawn again (RDW_INVALIDATE |
    # RDW_ERASE | RDW_ALLCHILDREN | RDW_UPDATENOW | RDW_FRAME).
    [void] [VMixWindow]::Send($Window, 0x0127, 0x30001, 0)
    foreach ($c in [VMixWindow]::Descendants($Window)) { [void] [VMixWindow]::Send($c, 0x0128, 0x30001, 0) }
    [void] [VMixWindow]::Send($Window, 0x0086, 1, 0)
    [void] [Shot]::RedrawWindow($Window, [IntPtr]::Zero, [IntPtr]::Zero, 0x0585)
    Start-Sleep -Milliseconds 700

    $w = [Shot+RECT]::new(); [void] [Shot]::GetWindowRect($Window, [ref] $w)
    # DWMWA_EXTENDED_FRAME_BOUNDS.
    $f = [Shot+RECT]::new()
    $hr = [Shot]::DwmGetWindowAttribute($Window, 9, [ref] $f, 16)
    if ($hr -ne 0) { throw "DWM gave no frame for '$([VMixWindow]::Text($Window))' ($hr)" }
    $whole = [Drawing.Bitmap]::new($w.Right - $w.Left, $w.Bottom - $w.Top, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($whole)
    $dc = $g.GetHdc()
    # PW_RENDERFULLCONTENT.
    $drawn = [Shot]::PrintWindow($Window, $dc, 2)
    $g.ReleaseHdc($dc); $g.Dispose()
    if (-not $drawn) { $whole.Dispose(); throw "PrintWindow failed for '$([VMixWindow]::Text($Window))'" }
    $frame = [Drawing.Rectangle]::new($f.Left - $w.Left, $f.Top - $w.Top, $f.Right - $f.Left, $f.Bottom - $f.Top)
    $cut = $whole.Clone($frame, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $cut.Save((Join-Path $Out "$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
    Write-Log "$Name.png: $($frame.Width) x $($frame.Height)"
    $cut.Dispose(); $whole.Dispose()
}

trap { Write-Log "ERROR: $_"; exit 1 }
$deadline = (Get-Date).AddSeconds(20)
while (-not ($main = Get-Main)) {
    if ((Get-Date) -gt $deadline) { throw 'srtrelay-sync-frontend showed no window' }
    Start-Sleep -Milliseconds 300
}
Write-Log "title: $([VMixWindow]::Text($main))"

switch ($Phase) {
    'Adopt' {
        Invoke-Menu 1 'Adopt SRT callers...'
        $files = Wait-Dialog
        if (-not $files) { throw 'Adopt SRT callers opened no dialog' }
        Set-FileName $files $Preset
        Push-Button $files 1
        Wait-Gone $files
        $summary = Wait-Dialog $files
        if (-not $summary) { throw 'Adopt SRT callers showed nothing after its dialog' }
        $text = Get-DialogText $summary
        Write-Log "summary: $text"
        if ($text -notlike "Adopted $Sources SRT callers *") { throw "Adopt SRT callers said: $text" }
        Save-Shot $summary 'adopt-summary'
        Push-Button $summary -1
        Wait-Gone $summary
        $title = [VMixWindow]::Text((Get-Main))
        Write-Log "title: $title"
        $file = [IO.Path]::GetFileNameWithoutExtension($Preset) + '.srtsf.toml'
        if (-not $title.StartsWith("$file - ")) { throw "the title is '$title', not $file's" }
    }
    'Window' {
        # The line under the sources, as the frontend's summarize writes it.
        $want = "Running: $Sources of $Sources sources aligned; $Sources callers connected"
        $deadline = (Get-Date).AddSeconds(90)
        while (-not ([VMixWindow]::Descendants($main) | Where-Object { [VMixWindow]::WindowText($_) -eq $want })) {
            if ((Get-Date) -gt $deadline) {
                $lines = [VMixWindow]::Descendants($main) | ForEach-Object { [VMixWindow]::WindowText($_) } | Where-Object { $_ -like 'Running*' -or $_ -like 'Not running*' -or $_ -like "Couldn't*" }
                throw "the window never said '$want': $($lines -join ' | ')"
            }
            Start-Sleep -Seconds 1
        }
        Write-Log $want
        # SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE.
        [void] [Shot]::SetWindowPos($main, [IntPtr]::Zero, 0, 0, $Width, $Height, 0x0016)
        # The keyboard's focus on Start/Restart, where it leaves no selection
        # showing, as the clock slide's field does. SetFocus takes a window of
        # another thread only while that thread shares this one's input.
        $start = Find-Control $main 'Start/Restart'
        if (-not $start) { throw 'the window has no Start/Restart' }
        $mine = [Shot]::GetCurrentThreadId()
        $theirs = [Shot]::GetWindowThreadProcessId($main, [IntPtr]::Zero)
        if ([Shot]::AttachThreadInput($mine, $theirs, $true)) {
            [void] [Shot]::SetFocus($start)
            [void] [Shot]::AttachThreadInput($mine, $theirs, $false)
        } else {
            Write-Log "couldn't share the window's input, so its focus stays where it was"
        }
        # A refresh or two, which lays the window out at its new size.
        Start-Sleep -Seconds 2
        Save-Shot $main 'window-running'
        Invoke-Menu 0 'Quit'
        if ($asked = Wait-Dialog -Seconds 3) {
            $text = Get-DialogText $asked
            Push-Button $asked 2
            throw "Quit asked: $text"
        }
    }
}
