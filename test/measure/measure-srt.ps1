<#
.SYNOPSIS
Measures how far apart vMix composites several SRT inputs' frames.

.DESCRIPTION
The SRT baseline of AGENTS.md's "Measuring vMix", from start to finish:

1. It writes a preset of -Count SRT inputs, in a temporary folder.
2. It starts vMix on it, out of sight (start-vmix.ps1), and send-srt.ps1,
   which sends every input the same QR-numbered frames at the same instant.
3. It adds a color input whose layers tile the SRT inputs, a grid over its
   1920x1080 frame, and cuts it to the output.
4. It checks that a snapshot of the output reads a frame number in every
   tile, waiting up to -WarmupSeconds for that.
5. It turns vMix's External output on, and records its DirectShow device,
   `vMix Video` (1280x720 at 59.94, the only mode it offers), losslessly
   for -Seconds, to capture.mkv in -OutputFolder.
6. However that goes, it stops the sender and vMix (stop-vmix.ps1).
7. It reads the capture's tiles (read-tiles.ps1) into frames.csv, prints
   the summary, and writes the run's settings to run.json.

-SenderMode says who listens, as send-srt.ps1's -Mode does: Caller, the
default, has FFmpeg call vMix's inputs, which listen. Listener has FFmpeg
listen and vMix's inputs call it, which disturbs what's measured: every
few seconds, some inputs fell 12 to 14 frames behind the others. vMix's
inputs calling srtrelay didn't, so that came from FFmpeg's listener
(AGENTS.md, "What the measurements found"). With -SrtRelay, srtrelay listens
on -BasePort instead, and both call it, as in Parker's productions: FFmpeg
publishes each stream as `publish/tile<i>`, and vMix's inputs play them as
`play/tile<i>`.

.EXAMPLE
./test/measure/measure-srt.ps1 -OutputFolder E:\measure\srt-1 -Seconds 60
#>
[CmdletBinding()]
param(
    # Where capture.mkv, frames.csv and run.json go. Never vMix's storage
    # folder, which Nextcloud syncs on Parker's machine.
    [Parameter(Mandatory)] [string] $OutputFolder,
    [ValidateRange(1, 9)] [int] $Count = 4,
    [ValidateSet('Listener', 'Caller')] [string] $SenderMode = 'Caller',
    [int] $Seconds = 60,
    [int] $WarmupSeconds = 30,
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

$columns = [int][Math]::Ceiling([Math]::Sqrt($Count))
$rows = [int][Math]::Ceiling($Count / $columns)
$tileWidth = [int](1920 / $columns)
$tileHeight = [int](1080 / $rows)

# The preset. StreamType is 200 for a caller and 201 for a listener (AGENTS.md).
# The clipping attributes are vMix's crop of each input: one it doesn't find
# is 0, which crops the input to nothing, so it shows black (measured with
# vMix 30.0.0.38, 2026-12-09).
$folder = [IO.Directory]::CreateTempSubdirectory('interposer-')
$preset = Join-Path $folder.FullName 'measure-srt.vmix'
if ($SrtRelay) { $SenderMode = 'Caller' }
$streamType = if ($SenderMode -eq 'Listener' -or $SrtRelay) { 200 } else { 201 }
$inputs = foreach ($i in 0..($Count - 1)) {
    $port = if ($SrtRelay) { $BasePort } else { $BasePort + $i }
    $streamId = if ($SrtRelay) { " SRTStreamID=`"play/tile$i`"" } else { '' }
    "  <Input Type=`"10000`" Key=`"$([guid]::NewGuid())`" OriginalTitle=`"tile $i`" StreamType=`"$streamType`"$streamId" +
    " SRTPort=`"$port`" SRTLatencyMS=`"$LatencyMs`" SRTHardwareDecoder=`"$([bool]$HardwareDecoder)`"" +
    ' SRTDecoderDelay="0" SRTAudioTrack="-1" SRTKeyLength="32" SRTIPv6="False"' +
    ' VideoShader_ClippingX1="0" VideoShader_ClippingX2="1" VideoShader_ClippingY1="0" VideoShader_ClippingY2="1">127.0.0.1</Input>'
}
Set-Content -LiteralPath $preset -Value (@('<XML>', '  <Version>9</Version>') + $inputs + '</XML>')

function Stop-Sender {
    # Stop-Job doesn't stop the FFmpeg the job started: stop that by its
    # command line, which only send-srt.ps1's FFmpeg has.
    Get-CimInstance Win32_Process -Filter "Name = 'ffmpeg.exe'" |
        Where-Object { $_.CommandLine -match 'qrencodesrc' -and $_.CommandLine -match "srt://127\.0\.0\.1:$BasePort" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

$capture = Join-Path $OutputFolder 'capture.mkv'
$senderJob = $null
$relay = $null
$vmixStarted = $false
$run = [ordered]@{
    Started = (Get-Date).ToString('o'); Count = $Count; SenderMode = $SenderMode; Relay = [bool]$SrtRelay
    Seconds = $Seconds; LatencyMs = $LatencyMs; HardwareDecoder = [bool]$HardwareDecoder; Columns = $columns; Rows = $rows
}
try {
    $send = {
        param($script, $count, $mode, $port, $latency, $streamIds)
        & $script -Count $count -Mode $mode -BasePort $port -LatencyMs $latency -StreamIdFormat $streamIds *>&1
    }
    $streamIds = if ($SrtRelay) { 'publish/tile{0}' } else { '' }
    $senderArguments = (Join-Path $PSScriptRoot 'send-srt.ps1'), $Count, $SenderMode, $BasePort, $LatencyMs, $streamIds
    if ($SrtRelay) {
        # srtrelay, on loopback, with any stream ID allowed and its HTTP API
        # off. It inherits this console, so no window of its own opens.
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
    & (Join-Path $PSScriptRoot 'start-vmix.ps1') -Preset $preset | Out-Null
    $vmixStarted = $true
    if ($SenderMode -eq 'Caller' -and -not $SrtRelay) { $senderJob = Start-Job -ScriptBlock $send -ArgumentList $senderArguments }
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
                throw "Only $read of $Count tiles showed a frame number within $WarmupSeconds s. Inputs: $states. Sender: $((Receive-Job $senderJob -Keep | Select-Object -Last 2) -join ' ')"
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
    & ffmpeg -hide_banner -loglevel error -nostdin -y -f dshow -video_size 1280x720 -framerate 60000/1001 -rtbufsize 512M `
        -i 'video=vMix Video' -t $Seconds -c:v libx264 -preset ultrafast -qp 0 -pix_fmt yuv420p -thread_queue_size 4096 $capture
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE capturing vMix's External output" }
    Invoke-VMixFunction StopExternal
} finally {
    if ($senderJob) { Stop-Job $senderJob -ErrorAction SilentlyContinue; Remove-Job $senderJob -Force -ErrorAction SilentlyContinue }
    Stop-Sender
    if ($vmixStarted) { & (Join-Path $PSScriptRoot 'stop-vmix.ps1') }
    if ($relay) { Stop-Process -Id $relay.Id -Force -ErrorAction SilentlyContinue; $relay.WaitForExit(10000) | Out-Null }
    Remove-Item -LiteralPath $folder.FullName -Recurse -Force -ErrorAction SilentlyContinue
}

$frames = & (Join-Path $PSScriptRoot 'read-tiles.ps1') -Path $capture -Columns $columns -Rows $rows -Summary
$frames | Export-Csv -LiteralPath (Join-Path $OutputFolder 'frames.csv') -NoTypeInformation
$run | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutputFolder 'run.json')
