# A helper on vMix's hidden desktop (invoke-helper.ps1 starts it there):
# adds a camera input of -Device through the Add Input window, since AddInput
# takes no camera (AGENTS.md, "Measuring vMix"). It logs the Camera tab's
# labels and lists, with their items and choices, before and after choosing
# the device, so that a run shows what vMix offers for it. With -Format, it
# also chooses the format whose text is that. Exits 1 if any step fails, with
# the reason in -Log.
param(
    [Parameter(Mandatory)] [string] $Log,
    # The camera, as vMix lists it: its name, perhaps followed by Windows'
    # ` (Windows Virtual Camera)`, which a match by -like '<Device>*' allows.
    [Parameter(Mandatory)] [string] $Device,
    [string] $Format
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'window.ps1')

# The tab's visible labels and lists, top to bottom, with each list's items.
function Write-Tab([IntPtr] $Dialog, [string] $When) {
    Write-Log "the Camera tab, $When"
    $controls = [VMixWindow]::Descendants($Dialog) | Where-Object {
        [VMixWindow]::IsWindowVisible($_) -and [VMixWindow]::Class($_) -match 'STATIC|COMBOBOX|BUTTON'
    } | Sort-Object { (Get-Rect $_).Top }, { (Get-Rect $_).Left }
    foreach ($c in $controls) {
        $r = Get-Rect $c
        if ([VMixWindow]::Class($c) -match 'COMBOBOX') {
            Write-Log ("  list at {0},{1}: '{2}' of [{3}]" -f $r.Left, $r.Top, (Get-ComboSelection $c), ((Get-ComboItem $c) -join ' | '))
        } else {
            $text = [VMixWindow]::WindowText($c)
            if ($text) { Write-Log ("  {0} at {1},{2}: {3}" -f ([VMixWindow]::Class($c) -replace '^WindowsForms10\.|\.app\..*$'), $r.Left, $r.Top, $text) }
        }
    }
}

# The visible list with an item like -Like, and that item.
function Find-ComboWith([IntPtr] $Dialog, [string] $Like) {
    foreach ($c in [VMixWindow]::Descendants($Dialog) | Where-Object { [VMixWindow]::IsWindowVisible($_) -and [VMixWindow]::Class($_) -match 'COMBOBOX' }) {
        $item = Get-ComboItem $c | Where-Object { $_ -like $Like } | Select-Object -First 1
        if ($item) { return [pscustomobject] @{ Combo = $c; Item = $item } }
    }
}

try {
    $main = Get-VMixWindow | Where-Object { [VMixWindow]::Text($_) -like 'vMix *' } | Select-Object -First 1
    if (-not $main) { throw "no vMix main window among: $((Get-VMixWindow | ForEach-Object { Format-Window $_ }) -join '; ')" }
    $before = Get-VMixWindow
    Send-MouseClick (Find-Control $main 'Add Input')
    $dialog = Wait-VMixWindow $before 15 | Where-Object { [VMixWindow]::Text($_) -eq 'Input Select' } | Select-Object -First 1
    if (-not $dialog) { throw 'the Add Input window (Input Select) did not open' }

    # The input types, a list box on the window's left.
    $list = [VMixWindow]::Descendants($dialog) | Where-Object { [VMixWindow]::Class($_) -match 'LISTBOX' } | Select-Object -First 1
    $types = foreach ($i in 0..([VMixWindow]::Send($list, $LB_GETCOUNT, 0, 0) - 1)) { [VMixWindow]::ListItem($list, $i) }
    Write-Log "input types: $($types -join ' | ')"
    $index = [array]::IndexOf([string[]] $types, 'Camera')
    if ($index -lt 0) { throw "no Camera among the input types" }
    [void] [VMixWindow]::Send($list, $LB_SETCURSEL, $index, 0)
    Send-Notification $list $LBN_SELCHANGE
    Start-Sleep -Milliseconds 2000
    Write-Tab $dialog 'as it opened'

    # Not $device or $format: PowerShell's names ignore case, and those are
    # the parameters, strings.
    $camera = Find-ComboWith $dialog "$Device*"
    if (-not $camera) { throw "no list offers a device like '$Device*'" }
    Select-ComboItem $camera.Combo $camera.Item
    Start-Sleep -Milliseconds 2000
    Write-Tab $dialog "with $($camera.Item)"

    if ($Format) {
        $chosen = Find-ComboWith $dialog $Format
        if (-not $chosen) { throw "no list offers the format '$Format'" }
        Select-ComboItem $chosen.Combo $chosen.Item
        Start-Sleep -Milliseconds 1000
        Write-Tab $dialog "with $($chosen.Item)"
    }

    $before = Get-VMixWindow
    Send-MouseClick (Find-Control $dialog 'OK')
    $deadline = (Get-Date).AddSeconds(15)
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
