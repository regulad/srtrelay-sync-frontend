<#
.SYNOPSIS
Measures how far apart vMix composites several SRT, OMT or camera inputs' frames and audio.

.DESCRIPTION
The output measurement of AGENTS.md's "Measuring vMix", from start to
finish, of -Count inputs of one -Transport: SRT, the baseline, OMT, or
Camera, the interposer's virtual cameras, which vcam.ps1 installs.

1. It writes a preset of the inputs, in a temporary folder.
2. It attaches beamdump's speaker, which plays nowhere (beamdump.ps1), and
   starts vMix on the preset, out of sight (start-vmix.ps1), playing its
   Master Output to the speaker and its Headphones to none
   (New-VMixAudioOutputSetting), and checks that vMix plays to no other
   device, so that nothing it plays is heard. Then it starts the sender,
   which sends every input the same QR-numbered frames at the same instant,
   each with its own audio marks (audio-marks.ps1): send-srt.ps1 for SRT,
   send-omt.ps1 for OMT. OMT's sender starts first, since the preset names
   its sources by their addresses. A camera carries no audio: for Camera,
   send-vcam.ps1 starts first, since the preset names the cameras by their
   device paths, and vMix plays both outputs to none, without beamdump,
   which the run checks.
3. It adds a color input whose layers tile the inputs, a grid over its
   1920x1080 frame, and cuts it to the output. It turns every input's
   audio on (AudioOn), so that the output's audio mixes them all.
4. It checks that a snapshot of the output reads a frame number in every
   tile, waiting up to -WarmupSeconds for that.
5. It turns vMix's External output on, and records its DirectShow devices,
   `vMix Video` (1280x720 at 59.94, the only mode it offers) and `vMix
   Audio` (the master mix, 48 kHz stereo), losslessly for -Seconds, to
   capture.mkv in -OutputFolder.
6. However that goes, it stops the sender, vMix (stop-vmix.ps1), and then
   beamdump, which vMix mustn't outlive.
7. It reads the capture's tiles (read-tiles.ps1) into frames.csv, prints
   the summary, and writes the run's settings to run.json, with what
   beamdump took.
8. Except for Camera, it reads the audio marks in the mix, names each
   one's input by its place in the cycle, pairs it with the frame of that
   input's tile that shows its number, and prints how far each input's
   audio is from its video, and how far apart the inputs' audio is
   (marks.csv). For OMT and Camera, it prints what the sender put between
   the inputs (read-sends.ps1).

The other parameters are SRT's alone. -SenderMode says who listens, as
send-srt.ps1's -Mode does: Caller, the default, has FFmpeg call vMix's
inputs, which listen. Listener has FFmpeg
listen and vMix's inputs call it, which disturbs what's measured: every
few seconds, some inputs fell 12 to 14 frames behind the others. vMix's
inputs calling srtrelay didn't, so that came from FFmpeg's listener
(AGENTS.md, "What the measurements found"). With -SrtRelay, srtrelay listens
on -BasePort instead, and both call it, as in Parker's productions: FFmpeg
publishes each stream as `publish/tile<i>`, and vMix's inputs play them as
`play/tile<i>`.

.EXAMPLE
./test/measure/measure-output.ps1 -OutputFolder E:\measure\srt-1 -Seconds 60

.EXAMPLE
./test/measure/measure-output.ps1 -Transport OMT -OutputFolder E:\measure\omt-1 -Seconds 60

.EXAMPLE
./test/measure/measure-output.ps1 -Transport Camera -OutputFolder E:\measure\camera-1 -Seconds 60
#>
[CmdletBinding()]
param(
    # Where capture.mkv, frames.csv, marks.csv, run.json and beamdump.log go,
    # for OMT and Camera, the sender's log, send.log, and its sends,
    # sends.csv, and for OMT, libomt's, in omt. Never vMix's storage folder,
    # which Nextcloud syncs on Parker's machine.
    [Parameter(Mandatory)] [string] $OutputFolder,
    [ValidateSet('SRT', 'OMT', 'Camera')] [string] $Transport = 'SRT',
    [ValidateRange(1, 9)] [int] $Count = 4,
    [int] $Seconds = 60,
    [int] $WarmupSeconds = 30,
    # OMT's alone: each input's "Increase Buffer Size" (New-VMixOmtPreset).
    [switch] $OmtIncreaseBuffer,
    # SRT's alone, from here on.
    [ValidateSet('Listener', 'Caller')] [string] $SenderMode = 'Caller',
    [int] $LatencyMs = 200,
    # vMix's "Use Hardware Decoder" on each input; Replay needs it off.
    [switch] $HardwareDecoder,
    [int] $BasePort = 10001,
    # A built srtrelay (regulad/srtrelay) to relay the streams through.
    [string] $SrtRelay
)
$ErrorActionPreference = 'Stop'
$OutputFolder = (New-Item -ItemType Directory -Force -Path $OutputFolder).FullName
Import-Module (Join-Path $PSScriptRoot 'vmix.psm1') -Force
. (Join-Path $PSScriptRoot 'audio-marks.ps1')
. (Join-Path $PSScriptRoot 'beamdump.ps1')
# The sender's frame rate: vMix's own, 59.94 (AGENTS.md).
$rate = '60000/1001'

$columns = [int][Math]::Ceiling([Math]::Sqrt($Count))
$rows = [int][Math]::Ceiling($Count / $columns)
$tileWidth = [int](1920 / $columns)
$tileHeight = [int](1080 / $rows)

$folder = [IO.Directory]::CreateTempSubdirectory('interposer-')
$preset = Join-Path $folder.FullName 'measure-output.vmix'
$capture = Join-Path $OutputFolder 'capture.mkv'
$senderLog = Join-Path $OutputFolder 'send.log'
$senderJob = $null
$relay = $null
$beamdump = $null
$beamdumpLog = Join-Path $OutputFolder 'beamdump.log'
$vmixStarted = $false
$run = [ordered]@{ Started = (Get-Date).ToString('o'); Transport = $Transport; Count = $Count; Seconds = $Seconds; Columns = $columns; Rows = $rows }
if ($Transport -eq 'SRT') {
    if ($SrtRelay) { $SenderMode = 'Caller' }
    $run.SenderMode = $SenderMode; $run.Relay = [bool]$SrtRelay; $run.LatencyMs = $LatencyMs; $run.HardwareDecoder = [bool]$HardwareDecoder
}
# The sender's last words, for an error.
function Get-SenderTail {
    if ($senderJob) { (Receive-Job $senderJob -Keep | Select-Object -Last 2) -join ' ' }
    elseif (Test-Path -LiteralPath $senderLog) { (Get-Content -LiteralPath $senderLog -Tail 2) -join ' ' }
}
try {
    if ($Transport -eq 'OMT') {
        $omt = & (Join-Path $PSScriptRoot 'send-omt.ps1') -Count $Count -Rate $rate -Log $senderLog -Storage (Join-Path $OutputFolder 'omt') `
            -Sends (Join-Path $OutputFolder 'sends.csv')
        $run.Sources = $omt.Addresses
        $run.IncreaseBuffer = [bool]$OmtIncreaseBuffer
        New-VMixOmtPreset -Path $preset -Address $omt.Addresses -IncreaseBuffer:$OmtIncreaseBuffer
    } elseif ($Transport -eq 'Camera') {
        $cameras = & (Join-Path $PSScriptRoot 'send-vcam.ps1') -Count $Count -Rate $rate -Log $senderLog -Sends (Join-Path $OutputFolder 'sends.csv')
        $run.Cameras = $cameras.Names
        New-VMixCameraPreset -Path $preset -Camera $cameras.Paths -Rate $rate
    } else {
        # vMix's inputs listen when the sender calls them, and call it (or
        # srtrelay) otherwise.
        New-VMixSrtPreset -Path $preset -Count $Count -BasePort $BasePort -LatencyMs $LatencyMs -HardwareDecoder:$HardwareDecoder `
            -Listen:($SenderMode -eq 'Caller' -and -not $SrtRelay) -SamePort:([bool]$SrtRelay) -StreamIdFormat $(if ($SrtRelay) { 'play/tile{0}' } else { '' })
        $send = {
            param($script, $count, $mode, $port, $latency, $streamIds, $rate)
            & $script -Count $count -Mode $mode -BasePort $port -LatencyMs $latency -StreamIdFormat $streamIds -Rate $rate *>&1
        }
        $streamIds = if ($SrtRelay) { 'publish/tile{0}' } else { '' }
        $senderArguments = (Join-Path $PSScriptRoot 'send-srt.ps1'), $Count, $SenderMode, $BasePort, $LatencyMs, $streamIds, $rate
        if ($SrtRelay) {
            # srtrelay, on loopback, with any stream ID allowed and its HTTP
            # API off. It inherits this console, so no window of its own
            # opens.
            $config = Join-Path $folder.FullName 'srtrelay.toml'
            Set-Content -LiteralPath $config -Value @(
                '[app]', "addresses = [`"127.0.0.1:$BasePort`"]", "latency = $LatencyMs"
                '[api]', 'enabled = false', '[auth]', 'type = "static"', '[auth.static]', 'allow = ["*"]'
            )
            $relay = Start-Process -FilePath $SrtRelay -ArgumentList "-config `"$config`"" -NoNewWindow -PassThru `
                -RedirectStandardOutput (Join-Path $OutputFolder 'srtrelay.out.log') -RedirectStandardError (Join-Path $OutputFolder 'srtrelay.err.log')
            Start-Sleep -Seconds 1
            if ($relay.HasExited) { throw "srtrelay exited at once: $(Get-Content (Join-Path $OutputFolder 'srtrelay.err.log') -Raw)" }
            # The streams are published before vMix's inputs ask to play them.
            $senderJob = Start-Job -ScriptBlock $send -ArgumentList $senderArguments
            Start-Sleep -Seconds 2
        } elseif ($SenderMode -eq 'Listener') {
            # Whoever listens starts first.
            $senderJob = Start-Job -ScriptBlock $send -ArgumentList $senderArguments
            Start-Sleep -Seconds 2
        }
    }
    if ($Transport -eq 'Camera') {
        $vmix = & (Join-Path $PSScriptRoot 'start-vmix.ps1') -Preset $preset -Setting (New-VMixAudioOutputSetting -MasterOutput None -Headphones None)
        $vmixStarted = $true
        # With both outputs at None, vMix plays to no device at all.
        Start-Sleep -Seconds 3
        $playing = @(Get-PlaybackSession $vmix.Id | Where-Object State -ne 'Expired' | ForEach-Object Device | Sort-Object -Unique)
        if ($playing) { throw "vMix plays to $($playing -join ', '), though both its outputs are None" }
    } else {
        $beamdump = Start-Beamdump -Log $beamdumpLog
        $vmix = & (Join-Path $PSScriptRoot 'start-vmix.ps1') -Preset $preset `
            -Setting (New-VMixAudioOutputSetting -MasterOutput $beamdump.Speaker -Headphones None)
        $vmixStarted = $true
        Assert-PlaysOnlyToBeamdump $vmix.Id $beamdump.Speaker
    }
    if ($Transport -eq 'SRT' -and $SenderMode -eq 'Caller' -and -not $SrtRelay) { $senderJob = Start-Job -ScriptBlock $send -ArgumentList $senderArguments }
    $state = Get-VMixState
    $run.VMix = "$($state.vmix.version) $($state.vmix.edition)"

    Invoke-VMixFunction AddInput @{ Value = 'Colour|#FFFFFF' }
    $tiler = @((Get-VMixState).vmix.inputs.input)[-1].number
    foreach ($n in 1..$Count) {
        Invoke-VMixFunction SetLayer @{ Input = $tiler; Value = "$n,$n" }
        $x = (($n - 1) % $columns) * $tileWidth
        $y = [Math]::Floor(($n - 1) / $columns) * $tileHeight
        Invoke-VMixFunction "SetLayer${n}Rectangle" @{ Input = $tiler; Value = "$x,$y,$tileWidth,$tileHeight" }
    }
    Invoke-VMixFunction CutDirect @{ Input = $tiler }
    if ($Transport -ne 'Camera') { foreach ($n in 1..$Count) { Invoke-VMixFunction AudioOn @{ Input = $n } } }

    # Every tile shows a frame number before the capture starts.
    $deadline = (Get-Date).AddSeconds($WarmupSeconds)
    Push-Location -LiteralPath $OutputFolder
    try {
        while ($true) {
            Invoke-VMixFunction Snapshot @{ Value = (Join-Path $OutputFolder 'check.png') }
            Start-Sleep -Seconds 2
            $read = if (Test-Path check.png) {
                @(& ffmpeg -hide_banner -loglevel error -nostdin -i check.png -vf 'quirc,metadata=print:file=-' -f null - 2>&1 |
                    Select-String '\.payload=\d+$').Count
            } else { 0 }
            if ($read -ge $Count) { break }
            if ((Get-Date) -gt $deadline) {
                $states = ((Get-VMixState).vmix.inputs.input | ForEach-Object { "$($_.number) $($_.title): $($_.state)" }) -join '; '
                throw "Only $read of $Count tiles showed a frame number within $WarmupSeconds s. Inputs: $states. Sender: $(Get-SenderTail)"
            }
        }
    } finally {
        Pop-Location
    }

    Invoke-VMixFunction StartExternal
    Start-Sleep -Seconds 2
    $run.CaptureStarted = (Get-Date).ToString('o')
    # A capture that falls behind holds up vMix's renderer, not just itself:
    # with FFmpeg's default muxer queue, a write that blocked for about 230 ms
    # every 4.8 s left gaps of 13 to 15 frames in the capture, and after each
    # one some inputs composited that many frames behind the others. To null,
    # or with this queue (-thread_queue_size, which in FFmpeg 9.1 is the
    # muxer's, an output option), every frame arrived (2026-12-09).
    # One DirectShow input of both devices, so that their timestamps are on
    # one clock, its graph's.
    & ffmpeg -hide_banner -loglevel error -nostdin -y -f dshow -video_size 1280x720 -framerate $rate -rtbufsize 512M `
        -i 'video=vMix Video:audio=vMix Audio' -t $Seconds -c:v libx264 -preset ultrafast -qp 0 -pix_fmt yuv420p `
        -c:a pcm_s16le -thread_queue_size 4096 $capture
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE capturing vMix's External output" }
    Invoke-VMixFunction StopExternal
} finally {
    if ($senderJob) { Stop-Job $senderJob -ErrorAction SilentlyContinue; Remove-Job $senderJob -Force -ErrorAction SilentlyContinue }
    if ($Transport -eq 'OMT') { & (Join-Path $PSScriptRoot 'send-omt.ps1') -Stop }
    elseif ($Transport -eq 'Camera') { & (Join-Path $PSScriptRoot 'send-vcam.ps1') -Stop }
    else { & (Join-Path $PSScriptRoot 'send-srt.ps1') -Stop -BasePort $BasePort }
    if ($vmixStarted) { & (Join-Path $PSScriptRoot 'stop-vmix.ps1') }
    if ($beamdump) {
        $stopped = @(Stop-Beamdump $beamdump)
        $run.Beamdump = @(Get-Content -LiteralPath $beamdumpLog -Tail 1) + $stopped
    }
    if ($relay) { Stop-Process -Id $relay.Id -Force -ErrorAction SilentlyContinue; $relay.WaitForExit(10000) | Out-Null }
    Remove-VMixWorkFolder -Path $folder.FullName
}

$frames = & (Join-Path $PSScriptRoot 'read-tiles.ps1') -Path $capture -Columns $columns -Rows $rows -Summary
$frames | Export-Csv -LiteralPath (Join-Path $OutputFolder 'frames.csv') -NoTypeInformation
if ($Transport -ne 'Camera') {
    $marks = @(Measure-MarkSync -Frames $frames -Marks @(Read-Mark $capture) -Count $Count -Rate $rate)
    Write-MarkSummary -Rows $marks -Count $Count -Title "vMix's output audio"
    $marks | Export-Csv -LiteralPath (Join-Path $OutputFolder 'marks.csv') -NoTypeInformation
}
if ($Transport -ne 'SRT') {
    # What the sender put between the inputs while the capture ran.
    $sender = if ($Transport -eq 'OMT') { $omt } else { $cameras }
    $from = ([datetime] $run.CaptureStarted - $sender.Started).TotalSeconds
    & (Join-Path $PSScriptRoot 'read-sends.ps1') -Path (Join-Path $OutputFolder 'sends.csv') -Rate $rate -From $from -To ($from + $Seconds)
}
$run | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutputFolder 'run.json')
