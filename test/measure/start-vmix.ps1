<#
.SYNOPSIS
Starts vMix on a desktop of its own, out of sight, with a preset.

.DESCRIPTION
vMix's window would cover the screen of whoever uses the computer while a
measurement runs (Parker, 2026-12-09), so this starts it on a Win32 desktop
the script makes (CreateDesktopW, in the interactive window station), which
nothing ever shows. The measurements drive it through its HTTP API
(vmix.psm1) and read its output from its DirectShow device, neither of
which needs its window.

Windows' virtual desktops (Task View) aren't used: Windows has no public API
to make one, and IVirtualDesktopManager::MoveWindowToDesktop moves only a
window of the calling process.

Nothing can click a dialog vMix shows there. It returns once vMix's API
names the preset and lists as many inputs as the preset holds: it named the
preset once while it listed none of them (vMix 30.0.0.38, 2026-12-09). It
fails if vMix exits or the API doesn't answer so within -TimeoutSeconds. However it fails, or if it's interrupted, it runs
stop-vmix.ps1 before returning, so that no vMix is left running where
nobody can see it. It refuses to start while the desktop still exists,
which would mean something from an earlier run is still on it.

vMix still runs as the user, on the user's own settings: it rewrote its
user.config seconds after starting, and %APPDATA%\last.vmix, the preset it
reopens, while it ran (vMix 30.0.0.38, 2026-12-09), which replaced Parker's
last preset with a test's, and adding a Replay input wrote into the user's
last Replay session. So this copies each file vmix-files.ps1 lists beside
itself, with .interposer-backup appended, before vMix starts, and
stop-vmix.ps1 puts them back. It refuses to start while a backup is still
there, which would mean a run that was never stopped, so that a backup is
never overwritten with a test's state.

Stop vMix with stop-vmix.ps1 when done.

.EXAMPLE
./test/measure/start-vmix.ps1 -Preset C:\path\to\measure.vmix
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Preset,
    [string] $VMix = 'C:\Program Files (x86)\vMix\vMix64.exe',
    # The desktop's name, in the interactive window station, WinSta0.
    [string] $Desktop = 'interposer-measure',
    [int] $TimeoutSeconds = 60,
    # Settings to write into vMix's user.config, by name, before it starts,
    # such as what New-VMixAudioOutputSetting (vmix.psm1) returns. The file is
    # backed up first, so stop-vmix.ps1 takes them out again.
    [hashtable] $Setting = @{}
)
$ErrorActionPreference = 'Stop'
$Preset = (Resolve-Path -LiteralPath $Preset).ProviderPath
$presetInputs = ([xml] (Get-Content -LiteralPath $Preset -Raw)).SelectNodes('/XML/Input').Count

if (Get-Process -Name vMix64, vMix -ErrorAction SilentlyContinue) {
    throw 'vMix is already running: one vMix at a time holds port 8088.'
}

. (Join-Path $PSScriptRoot 'hidden-desktop.ps1')
if ([HiddenDesktop]::Exists($Desktop)) {
    throw "WinSta0\$Desktop still exists, so something from an earlier run is still on it: run stop-vmix.ps1."
}
. (Join-Path $PSScriptRoot 'vmix-files.ps1')
foreach ($file in Get-VMixUserFile) {
    if (Test-Path -LiteralPath "$file.interposer-backup") {
        throw "$file.interposer-backup exists: run stop-vmix.ps1 to put it back first."
    }
}

# From the first backup on, anything short of vMix answering with the preset
# loaded, an interruption included (which skips catch, but not finally),
# stops vMix and puts the files back.
$started = $false
$id = $null
try {
    foreach ($file in Get-VMixUserFile) {
        if (Test-Path -LiteralPath $file) { Copy-Item -LiteralPath $file -Destination "$file.interposer-backup" }
    }
    if ($Setting.Count) {
        # vMix reads the user.config in the folder named for its version.
        $version = (Get-Item -LiteralPath $VMix).VersionInfo.FileVersion
        $config = Get-VMixUserFile | Where-Object { (Split-Path -Leaf $_) -eq 'user.config' -and (Split-Path -Leaf (Split-Path $_)) -eq $version }
        if (-not $config) { throw "no user.config for vMix ${version}: start vMix once by hand, so that it writes one" }
        Set-VMixUserSetting $config $Setting
    }

    $id = [HiddenDesktop]::Start($Desktop, $VMix, "`"$VMix`" `"$Preset`"", (Split-Path -LiteralPath $VMix))
    Write-Verbose "vMix started on WinSta0\$Desktop as process $id"

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        if (-not (Get-Process -Id $id -ErrorAction SilentlyContinue)) { throw "vMix (process $id) exited while starting" }
        try {
            [xml]$state = (Invoke-WebRequest -Uri 'http://127.0.0.1:8088/api' -UseBasicParsing -TimeoutSec 2).Content
            if ($state.vmix.preset -eq $Preset -and $state.SelectNodes('/vmix/inputs/input').Count -ge $presetInputs) { break }
        } catch { }
        if ((Get-Date) -gt $deadline) {
            $windows = [HiddenDesktop]::Windows($Desktop) -join '; '
            throw "vMix's API didn't answer with the preset's $presetInputs inputs loaded within $TimeoutSeconds s. Visible windows on its desktop: $windows"
        }
        Start-Sleep -Seconds 1
    }
    $started = $true
} finally {
    if (-not $started) {
        # A warning, so that the failure that brought us here still shows.
        $stop = @{ Desktop = $Desktop }
        if ($id) { $stop.Id = $id }
        try { & (Join-Path $PSScriptRoot 'stop-vmix.ps1') @stop }
        catch { Write-Warning "stop-vmix.ps1 failed too: $_" }
    }
}
Get-Process -Id $id
