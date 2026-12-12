# A helper on vMix's hidden desktop (invoke-helper.ps1 starts it there):
# chooses the Replay session's cameras in its settings window, which the
# cog on vMix's Replay controller opens, then presses OK. -Cameras lists the
# inputs' titles for cameras 1, 2, ... separated by |. Until its cameras are
# chosen, ReplayStartRecording answers "No Cameras have been configured"
# (vMix 30.0.0.38, 2026-12-09). Exits 1 if any step fails, with the reason in
# -Log.
#
# The window also offers the recording format, but choosing it there didn't
# change what Replay recorded: the format comes from the session file
# measure-replay.ps1 writes.
param(
    [Parameter(Mandatory)] [string] $Log,
    [Parameter(Mandatory)] [string] $Cameras
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'window.ps1')
try {
    $main = Get-VMixWindow | Where-Object { [VMixWindow]::Text($_) -like 'vMix *' } | Select-Object -First 1
    if (-not $main) { throw 'no vMix main window' }
    # The cog has no text: it's the button in the column of the controller's
    # "-10", level with its "100%".
    $minus10 = Find-Control $main '-10'; $speed = Find-Control $main '100%'
    if (-not $minus10 -or -not $speed) { throw 'no Replay controller in the main window' }
    $column = (Get-Rect $minus10).Left; $level = (Get-Rect $speed).Top
    $cog = [VMixWindow]::Descendants($main) |
        Where-Object { [VMixWindow]::IsWindowVisible($_) -and [VMixWindow]::Class($_) -match 'BUTTON' -and -not [VMixWindow]::Text($_) } |
        Where-Object { [Math]::Abs((Get-Rect $_).Left - $column) -le 2 } |
        Sort-Object { [Math]::Abs((Get-Rect $_).Top - $level) } | Select-Object -First 1
    if (-not $cog) { throw "no cog in the Replay controller's column" }
    $before = Get-VMixWindow
    Send-MouseClick $cog
    $dialog = Wait-VMixWindow $before 10 | Select-Object -First 1
    if (-not $dialog) { throw 'the cog opened nothing' }
    Wait-Responsive $dialog
    Write-Log "settings: $(Format-Window $dialog)"

    # The format the session file set, for the log.
    $formats = [VMixWindow]::Descendants($dialog) | Where-Object { [VMixWindow]::IsWindowVisible($_) -and [VMixWindow]::Class($_) -match 'COMBOBOX' } |
        Where-Object { $i = @(Get-ComboItem $_); $i -contains '1920x1080' -or $i -contains 'NTSC 59.94p' }
    Write-Log "recording format: $(($formats | ForEach-Object { Get-ComboSelection $_ }) -join ', ')"

    # Each camera's dropdown is right of its number.
    $n = 0
    foreach ($camera in $Cameras -split '\|') {
        $n++
        $label = Find-Control $dialog "$n" 'STATIC'
        if (-not $label) { throw "no camera $n" }
        Select-ComboItem (Find-ComboRightOf $dialog $label) $camera
    }

    $before = Get-VMixWindow
    Send-MouseClick (Find-Control $dialog 'OK')
    $deadline = (Get-Date).AddSeconds(10)
    while ([VMixWindow]::IsWindowVisible($dialog) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    if ([VMixWindow]::IsWindowVisible($dialog)) {
        Write-NewWindow $before
        throw "Replay's settings window is still open after OK"
    }
    Write-Log 'configured'
} catch {
    Write-Log "error: $_"
    exit 1
}
