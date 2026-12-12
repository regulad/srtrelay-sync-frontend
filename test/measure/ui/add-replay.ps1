# A helper on vMix's hidden desktop (invoke-helper.ps1 starts it there):
# adds an Instant Replay input with its session in -SessionFolder, through
# the Add Input window, the only way to add one (AGENTS.md, "Measuring vMix").
#
# The window opens the session it proposes, the user's last, and saves its
# camera and quality choices into that session as they're made, so this
# changes nothing there but the folder: the new session's settings come from
# its own session file and its settings window (configure-replay.ps1). The
# folder must exist, or vMix says "Directory Not Found" (vMix 30.0.0.38,
# 2026-12-09). Exits 1 if any step fails, with the reason in -Log.
param(
    [Parameter(Mandatory)] [string] $Log,
    [Parameter(Mandatory)] [string] $SessionFolder
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'window.ps1')
try {
    $main = Get-VMixWindow | Where-Object { [VMixWindow]::Text($_) -like 'vMix *' } | Select-Object -First 1
    if (-not $main) { throw "no vMix main window among: $((Get-VMixWindow | ForEach-Object { Format-Window $_ }) -join '; ')" }
    $before = Get-VMixWindow
    Send-MouseClick (Find-Control $main 'Add Input')
    $dialog = Wait-VMixWindow $before 15 | Where-Object { [VMixWindow]::Text($_) -eq 'Input Select' } | Select-Object -First 1
    if (-not $dialog) { throw 'the Add Input window (Input Select) did not open' }
    Wait-Responsive $dialog
    Write-Log 'Add Input open'

    # The input types, a list box on the window's left.
    $list = [VMixWindow]::Descendants($dialog) | Where-Object { [VMixWindow]::Class($_) -match 'LISTBOX' } | Select-Object -First 1
    $types = foreach ($i in 0..([VMixWindow]::Send($list, $LB_GETCOUNT, 0, 0) - 1)) { [VMixWindow]::ListItem($list, $i) }
    $index = [array]::IndexOf([string[]] $types, 'Instant Replay')
    if ($index -lt 0) { throw "no Instant Replay among the input types: $($types -join ' | ')" }
    [void] [VMixWindow]::Send($list, $LB_SETCURSEL, $index, 0)
    # Posted: the tab opens the proposed session, and with four virtual
    # cameras attached, handling the notification took longer than a sent
    # message's 5 s (vMix 30.0.0.38, 2026-12-11).
    Send-Notification $list $LBN_SELCHANGE -Post
    Start-Sleep -Milliseconds 1500
    Wait-Responsive $dialog
    Write-Log 'Instant Replay tab'

    # The session folder: an editable combo box, whose text OK reads.
    $folder = Find-ComboRightOf $dialog (Find-Control $dialog 'Session Folder' 'STATIC')
    if (-not $folder) { throw 'no Session Folder box on the Instant Replay tab' }
    Write-Log "proposed session: $([VMixWindow]::WindowText($folder))"
    [void] [VMixWindow]::SendText($folder, $WM_SETTEXT, 0, $SessionFolder)
    if ([VMixWindow]::WindowText($folder) -ne $SessionFolder) { throw "the session folder reads '$([VMixWindow]::WindowText($folder))'" }

    $before = Get-VMixWindow
    $ok = Find-Control $dialog 'OK'
    Send-MouseClick $ok
    $deadline = (Get-Date).AddSeconds(10)
    while ([VMixWindow]::IsWindowVisible($dialog) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    if ([VMixWindow]::IsWindowVisible($dialog)) {
        Write-NewWindow $before
        throw 'the Add Input window is still open after OK'
    }
    Write-Log 'added'
} catch {
    Write-Log "error: $_"
    exit 1
}
