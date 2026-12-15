<#
.SYNOPSIS
Takes the screenshots in screenshots/: srtrelay-sync-frontend adopting a vMix
preset's SRT callers, and vMix's output before and after.

.DESCRIPTION
The README shows them, and pages elsewhere use them, such as a post on
regulad.net. Everything runs out of sight, on Win32 desktops that nothing
shows (AGENTS.md, "Measuring vMix"):

1. Starts three of ChronoTV's test publishers in WSL, with Podman, each
   streaming ChronoTV's card, its clock on top, over SRT as a listener
   (ChronoTV's README), on ports 9001 to 9003 at WSL's address. Each one's
   packets leave it after a delay of its own, as a network's latency
   (-Delays): netem's, which tc sets in its network namespace, from
   netshoot's image.
2. Starts vMix (start-vmix.ps1) with an SRT input calling each publisher,
   tiles them, and saves its output as vmix-output-direct.png. Then saves the
   preset, as vMix writes it (SavePreset), and stops vMix.
3. Starts srtrelay-sync-frontend on a desktop of its own, with Untitled open
   and empty, and adopts that preset through Tools > Adopt SRT callers
   (shots.ps1), saving the summary it shows as adopt-summary.png.
4. Starts vMix with the adopted preset, and saves its output as
   vmix-output-relayed.png. Then saves the frontend's window, once each source
   has a caller, as window-running.png, and quits the frontend.

If every step does what it should, it copies the PNGs into screenshots/, and
prints their paths. Otherwise it fails, copies nothing, and keeps the run's
folder, whose path it prints, for finding out what went wrong.

However it ends, it stops vMix (stop-vmix.ps1, which puts back the files vMix
writes in the user's profile), the frontend and the publishers. It puts back
the frontend's settings.toml and logs, which it backs up beside themselves
first, and checks that the frontend's desktop is gone. It refuses to start
while the frontend or vMix runs, or over what an earlier run left.

.EXAMPLE
pwsh test/screenshots/screenshots.ps1
#>
[CmdletBinding()]
param(
    # A build of srtrelay-sync-frontend. One is built from this checkout
    # otherwise, as CI builds it.
    [string] $Exe,
    # ChronoTV's test publisher: its 33.2026.12.13_1 release, the first whose
    # publishers play the card in step, by the digest of its image's index
    # (podman image inspect's RepoDigests).
    [string] $Image = 'ghcr.io/regulad/chronotv-publisher:33.2026.12.13_1@sha256:38c6d0ea600349fb802c3cb1324e780e840fd348aad7499b3acaaa696572dc1f',
    # How long each publisher's packets take to leave it, in milliseconds,
    # one publisher for each: what networks' latencies might be, as Parker
    # chose them, so that vMix calling the publishers shows them apart.
    [ValidateCount(1, 4)] [int[]] $Delays = @(20, 70, 200),
    # netshoot (nicolaka/netshoot, Apache-2.0), for its tc: its v0.17
    # release, by the digest of its image's index (podman manifest inspect).
    [string] $Tc = 'docker.io/nicolaka/netshoot:v0.17@sha256:7c6d613e96cbd29bc74f2d1d35035eeb2ec5e7b1cfbbc3277bd697bc3db7b40a'
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).ProviderPath
$measure = Join-Path $repo 'test\measure'
. (Join-Path $measure 'hidden-desktop.ps1')
. (Join-Path $measure 'beamdump.ps1')
Import-Module (Join-Path $measure 'vmix.psm1') -Force
Add-Type -AssemblyName System.Drawing

$desktop = 'srtrelay-sync-frontend-shots'
$count = $Delays.Count
$ports = 9001..(9000 + $count)
$publishers = $ports | ForEach-Object { "srtrelay-sync-frontend-shots-$_" }
$shots = 'adopt-summary', 'window-running', 'vmix-output-direct', 'vmix-output-relayed'
$data = Join-Path $env:LOCALAPPDATA 'srtrelay-sync-frontend'
$kept = 'settings.toml', 'log.txt', 'log.old.txt' | ForEach-Object { Join-Path $data $_ }
$backup = '.screenshots-backup'

if (Get-Process -Name srtrelay-sync-frontend -ErrorAction SilentlyContinue) {
    throw 'srtrelay-sync-frontend is running: quit it first, since one copy runs at a time.'
}
if ([HiddenDesktop]::Exists($desktop)) { throw "WinSta0\$desktop still exists, so something from an earlier run is still on it." }
foreach ($f in $kept) { if (Test-Path -LiteralPath "$f$backup") { throw "$f$backup is left from an earlier run: put it back first." } }
$taken = @(wsl -e podman ps --format '{{.Names}} {{.Ports}}' | Where-Object { $line = $_; $ports | Where-Object { $line -match ":$_->" } })
if ($taken) { throw "WSL's ports $($ports -join ', ') are taken: $($taken -join '; ')" }

# Fails unless each tile of the first $count, in a grid of 2 by 2, shows
# something other than one color, by the spread of its pixels' brightness.
function Test-Tiles([string] $Path) {
    $image = [Drawing.Bitmap]::new($Path)
    try {
        foreach ($n in 0..($count - 1)) {
            $x0 = ($n % 2) * $image.Width / 2; $y0 = [Math]::Floor($n / 2) * $image.Height / 2
            $values = foreach ($i in 1..15) { foreach ($j in 1..15) {
                $p = $image.GetPixel([int]($x0 + $i * $image.Width / 32), [int]($y0 + $j * $image.Height / 32))
                0.2126 * $p.R + 0.7152 * $p.G + 0.0722 * $p.B
            } }
            $mean = ($values | Measure-Object -Average).Average
            $spread = [Math]::Sqrt(($values | ForEach-Object { ($_ - $mean) * ($_ - $mean) } | Measure-Object -Average).Average)
            if ($spread -lt 20) { return $false }
        }
        $true
    } finally {
        $image.Dispose()
    }
}

# Saves vMix's output to -Path once each tile shows its publisher's card.
function Save-Output([string] $Path, [int] $Seconds = 90) {
    $check = Join-Path $work 'check.png'
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ($true) {
        Remove-Item -LiteralPath $check -ErrorAction SilentlyContinue
        Invoke-VMixFunction Snapshot @{ Value = $check }
        Start-Sleep -Seconds 2
        if ((Test-Path -LiteralPath $check) -and (Test-Tiles $check)) { break }
        if ((Get-Date) -gt $deadline) {
            $states = ((Get-VMixState).vmix.inputs.input | ForEach-Object { "$($_.number) $($_.title): $($_.state)" }) -join '; '
            throw "vMix's tiles didn't all show a card within $Seconds s. Inputs: $states"
        }
    }
    # A few seconds more, past any frame vMix held from before.
    Start-Sleep -Seconds 3
    Invoke-VMixFunction Snapshot @{ Value = $Path }
    $deadline = (Get-Date).AddSeconds(10)
    while (-not (Test-Path -LiteralPath $Path)) {
        if ((Get-Date) -gt $deadline) { throw "vMix saved no snapshot as $Path" }
        Start-Sleep -Milliseconds 500
    }
    Start-Sleep -Seconds 1
    "$(Split-Path -Leaf $Path): saved"
}

function Start-VMix([string] $Preset) {
    $vmix = & (Join-Path $measure 'start-vmix.ps1') -Preset $Preset -TimeoutSeconds 150 `
        -Setting (New-VMixAudioOutputSetting -MasterOutput None -Headphones None)
    $script:vmixStarted = $true
    $script:vmixId = $vmix.Id
    # Its outputs play to no device, so the publishers' beeps aren't heard.
    Assert-PlaysNowhere $vmix.Id
}

function Stop-VMix {
    & (Join-Path $measure 'stop-vmix.ps1') -Id $script:vmixId
    $script:vmixStarted = $false
}

$work = [IO.Directory]::CreateTempSubdirectory('ssf-screenshots-').FullName
$out = (New-Item -ItemType Directory (Join-Path $work 'out')).FullName
$helperLog = Join-Path $work 'shots.log'
$build = $null
$vmixStarted = $false
$publishing = $false
$frontend = $null
$backedUp = @()
$absent = @()
$succeeded = $false
"run folder: $work"
try {
    if (-not $Exe) {
        $build = [IO.Directory]::CreateTempSubdirectory('ssf-screenshots-build-').FullName
        $Exe = Join-Path $build 'srtrelay-sync-frontend.exe'
        Push-Location -LiteralPath $repo
        try {
            $env:GOAMD64 = 'v3'
            go generate ./...
            if ($LASTEXITCODE -ne 0) { throw "go generate exited with $LASTEXITCODE" }
            go build -ldflags '-H windowsgui' -o $Exe ./cmd/srtrelay-sync-frontend
            if ($LASTEXITCODE -ne 0) { throw "go build exited with $LASTEXITCODE" }
        } finally {
            Pop-Location
        }
    }
    $Exe = (Resolve-Path -LiteralPath $Exe).ProviderPath
    "frontend: $Exe"

    # The publishers, as ChronoTV's README runs one in WSL: rendering on the
    # GPU through Direct3D 12.
    $publishing = $true
    foreach ($i in 0..($count - 1)) {
        wsl -e podman run -d --rm --name $publishers[$i] -p "$($ports[$i]):9000/udp" --device /dev/dxg `
            -v /usr/lib/wsl:/usr/lib/wsl:ro -e LD_LIBRARY_PATH=/usr/lib/wsl/lib -e GALLIUM_DRIVER=d3d12 $Image | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "podman couldn't start $($publishers[$i])" }
    }
    foreach ($name in $publishers) {
        $deadline = (Get-Date).AddSeconds(120)
        while (-not (wsl -e podman logs $name 2>&1 | Select-String -SimpleMatch 'listening for a connection' -Quiet)) {
            if ((Get-Date) -gt $deadline) { throw "$name didn't listen within 120 s: $((wsl -e podman logs --tail 5 $name 2>&1) -join ' | ')" }
            Start-Sleep -Seconds 1
        }
    }
    # The delay, on what leaves through the publisher's default route. A
    # container that shares its network namespace and holds CAP_NET_ADMIN
    # there sets it, rootless, and the kernel loads sch_netem as tc asks for
    # it. It goes with the namespace, when the publisher stops.
    foreach ($i in 0..($count - 1)) {
        $set = 'dev=$(ip -o route show default | awk "{print \$5}"); tc qdisc add dev "$dev" root netem delay ' +
            "$($Delays[$i])ms" + ' && tc qdisc show dev "$dev"'
        $shown = wsl -e podman run --rm --network "container:$($publishers[$i])" --cap-add NET_ADMIN $Tc sh -c $set 2>&1
        if ($LASTEXITCODE -ne 0 -or "$shown" -notmatch "netem .*delay $($Delays[$i])ms") {
            throw "tc set no delay of $($Delays[$i]) ms on $($publishers[$i]): $shown"
        }
    }
    $address = if ((wsl -e ip -4 -o addr show eth0) -match 'inet (\d+\.\d+\.\d+\.\d+)/') { $Matches[1] } else { throw "WSL's eth0 has no IPv4 address" }
    "publishers: $address, ports $($ports -join ', '), delays $($Delays -join ', ') ms"

    # vMix calling the publishers itself.
    $direct = Join-Path $work 'direct.vmix'
    $show = Join-Path $work 'Show.vmix'
    New-VMixSrtPreset -Path $direct -Count $count -BasePort $ports[0] -Hostname $address
    Start-VMix $direct
    [void] (Add-VMixTiler -Count $count -Columns 2 -Rows 2 -Colour '#000000')
    Save-Output (Join-Path $out 'vmix-output-direct.png')
    Invoke-VMixFunction SavePreset @{ Value = $show }
    $deadline = (Get-Date).AddSeconds(10)
    while (-not (Test-Path -LiteralPath $show)) {
        if ((Get-Date) -gt $deadline) { throw "vMix saved no preset as $show" }
        Start-Sleep -Milliseconds 500
    }
    Start-Sleep -Seconds 1
    Stop-VMix

    # The frontend, with Untitled open and empty, which shows its window as
    # it starts.
    foreach ($f in $kept) {
        if (Test-Path -LiteralPath $f) { Copy-Item -LiteralPath $f -Destination "$f$backup"; $backedUp += $f } else { $absent += $f }
    }
    [void] (New-Item -ItemType Directory -Force $data)
    [IO.File]::WriteAllText((Join-Path $data 'settings.toml'), "clock_slide = -2.0`nsources = []`n")
    $id = [HiddenDesktop]::Start($desktop, $Exe, "`"$Exe`"", (Split-Path -LiteralPath $Exe))
    $frontend = Get-Process -Id $id
    & (Join-Path $measure 'ui\invoke-helper.ps1') -Script (Join-Path $PSScriptRoot 'shots.ps1') -Log $helperLog -Desktop $desktop `
        -TimeoutSeconds 120 -Arguments @{ Phase = 'Adopt'; Out = $out; Preset = $show; Sources = $count }
    $adopted = ([xml] (Get-Content -LiteralPath $show -Raw)).SelectNodes("/XML/Input[@Type='10000']")
    foreach ($n in 1..$count) {
        $in = $adopted[$n - 1]
        if ($in.InnerText -ne '127.0.0.1' -or $in.SRTPort -ne '1337' -or $in.SRTStreamID -ne "play/cam$n") {
            throw "Adopting left input $n calling $($in.InnerText):$($in.SRTPort) $($in.SRTStreamID)"
        }
    }
    foreach ($f in 'Show.srtsf.toml', 'Show.bak.vmix') { if (-not (Test-Path -LiteralPath (Join-Path $work $f))) { throw "Adopting saved no $f" } }

    # vMix calling the frontend.
    Start-VMix $show
    $tiler = (Get-VMixInput | Where-Object type -eq 'Colour' | Select-Object -First 1).number
    if (-not $tiler) { throw "the adopted preset has no color input: $((Get-VMixInput | ForEach-Object type) -join ', ')" }
    Invoke-VMixFunction CutDirect @{ Input = $tiler }
    Save-Output (Join-Path $out 'vmix-output-relayed.png')
    & (Join-Path $measure 'ui\invoke-helper.ps1') -Script (Join-Path $PSScriptRoot 'shots.ps1') -Log $helperLog -Desktop $desktop `
        -TimeoutSeconds 150 -Arguments @{ Phase = 'Window'; Out = $out; Sources = $count }
    if (-not $frontend.WaitForExit(15000)) { throw "srtrelay-sync-frontend didn't quit" }
    Stop-VMix

    foreach ($name in $shots) { if (-not (Test-Path -LiteralPath (Join-Path $out "$name.png"))) { throw "no $name.png" } }
    $succeeded = $true
} finally {
    if (Test-Path -LiteralPath $helperLog) {
        '--- shots.log'
        Get-Content -LiteralPath $helperLog
    }
    if ($frontend -and -not $frontend.HasExited) {
        "stopping srtrelay-sync-frontend ($($frontend.Id)), which was left running"
        Stop-Process -Id $frontend.Id -Force
        [void] $frontend.WaitForExit(10000)
    }
    if ($vmixStarted) {
        try { Stop-VMix } catch { Write-Warning "stop-vmix.ps1 failed: $_" }
    }
    if ($publishing) { wsl -e podman rm -f --ignore @publishers 2>&1 | Out-Null }
    foreach ($f in $backedUp) { Move-Item -LiteralPath "$f$backup" -Destination $f -Force }
    foreach ($f in $absent) { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue }
    $deadline = (Get-Date).AddSeconds(15)
    while ([HiddenDesktop]::Exists($desktop) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    if ([HiddenDesktop]::Exists($desktop)) {
        $succeeded = $false
        Write-Warning "WinSta0\$desktop is still there: $([HiddenDesktop]::Windows($desktop) -join '; ')"
    }
    if ($build) { Remove-VMixWorkFolder -Path $build }
}
if (-not $succeeded) { throw "Something was left running, so nothing was copied: the run's folder is $work" }

$folder = New-Item -ItemType Directory -Force (Join-Path $repo 'screenshots')
foreach ($name in $shots) {
    Copy-Item -LiteralPath (Join-Path $out "$name.png") -Destination $folder -PassThru | ForEach-Object FullName
}
Remove-VMixWorkFolder -Path $work
