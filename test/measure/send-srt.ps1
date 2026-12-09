<#
.SYNOPSIS
Sends the same numbered frames to several SRT inputs at once, from one FFmpeg.

.DESCRIPTION
The baseline of AGENTS.md's "Measuring vMix": one FFmpeg process makes each
frame once, a QR code of its number (FFmpeg's qrencodesrc, `%{n}`) on white,
encodes it once, and its tee muxer writes the same packets to every output
as they're made. So every input gets the same bitstream, frame n at the same
instant, from one clock, and nothing that differs between the inputs comes
from the sender. Separate encoders per output put up to a few milliseconds
between them. Each output is MPEG-TS over SRT, as OBS's SRT output is, with
a stereo AAC track beside the video. The video is shared, but each output's
audio is its own: silence, with a short tone that starts with one of its
frames in every 60 (audio-marks.ps1), so that the tones say how far apart a
receiver keeps the inputs' audio, and each input's audio from its video.

With -Record, the same packets also go to that file, all of them: what the
outputs carried, to read the marks from without vMix in between.

With -Mode Caller (the default), each output calls vMix's SRT input in
listener mode, which must be listening first: FFmpeg stops if a call isn't
answered. With -StreamIdFormat, every output calls <Address>:<BasePort>
instead, with its own stream ID, as srtrelay takes them. With -Mode
Listener, each output listens on <Address>:<port>, from -BasePort up, and
vMix's SRT inputs call it. FFmpeg opens its outputs in order and starts
sending once every one has been called. Its listening disturbed vMix's
inputs every few seconds (AGENTS.md, "What the measurements found").

With -Stop, it stops the FFmpeg that an earlier call started for
-Address and -BasePort instead. A job running this script doesn't stop that
FFmpeg when the job is stopped.

.EXAMPLE
./test/measure/send-srt.ps1 -Count 4 -Seconds 120
#>
[CmdletBinding()]
param(
    # How many SRT outputs.
    [ValidateRange(1, 16)] [int] $Count = 4,
    # Who calls whom: Caller, FFmpeg calls vMix or a relay; Listener, FFmpeg
    # listens and vMix calls.
    [ValidateSet('Listener', 'Caller')] [string] $Mode = 'Caller',
    # Where FFmpeg listens, or where vMix's inputs listen.
    [string] $Address = '127.0.0.1',
    # The first output's port; the others count up from it.
    [int] $BasePort = 10001,
    # Frames per second, as FFmpeg takes a rate: 60, 60000/1001. Match
    # vMix's own (Settings, Outputs), so that the sender's clock and vMix's
    # differ only by their drift.
    [string] $Rate = '60000/1001',
    # SRT's latency, which caller and listener agree on by taking the larger.
    [int] $LatencyMs = 200,
    # How long to send; 0 sends until FFmpeg is stopped.
    [int] $Seconds = 0,
    # For a relay: every output goes to -BasePort, each with its own stream
    # ID, this format with the output's index for {0}, such as srtrelay's
    # `publish/tile{0}`. Without it, each output has a port of its own.
    [string] $StreamIdFormat,
    # A file to write every stream to as well, in MPEG-TS.
    [string] $Record,
    [switch] $Stop
)
$ErrorActionPreference = 'Stop'

if ($Stop) {
    # Only this script's FFmpeg has both in its command line.
    $target = "srt://$([regex]::Escape($Address)):$BasePort\b"
    Get-CimInstance Win32_Process -Filter "Name = 'ffmpeg.exe'" |
        Where-Object { $_.CommandLine -match 'qrencodesrc' -and $_.CommandLine -match $target } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    return
}

# One lavfi input makes the video and every output's audio: its graph's
# outputs, out0 for the video and out1 on for the audio, are the input's
# streams, so one -re paces them all, on one clock, and no difference in
# pacing between the outputs reaches vMix. -re can't reach a source inside
# -filter_complex, and -t goes on the input: before an output, it would end
# that output alone.
$duration = if ($Seconds -gt 0) { @('-t', "$Seconds") } else { @() }
. (Join-Path $PSScriptRoot 'audio-marks.ps1')
$sources = @("qrencodesrc=text='%{n}':rate=${Rate}:q=720:Q=800:level=M[out0]") +
    @(foreach ($i in 0..($Count - 1)) { "$(Get-MarkSource -Index $i -Count $Count -Rate $Rate)[out$($i + 1)]" })
# The tee muxer's outputs, in order: each its own MPEG-TS muxer, writing the
# video and its own audio track to its SRT port.
$outputs = foreach ($i in 0..($Count - 1)) {
    $port = if ($StreamIdFormat) { $BasePort } else { $BasePort + $i }
    $streamId = if ($StreamIdFormat) { "&streamid=$([uri]::EscapeDataString(($StreamIdFormat -f $i)))" } else { '' }
    "[f=mpegts:select=\'v:0,a:$i\']srt://${Address}:${port}?mode=$($Mode.ToLowerInvariant())&latency=$($LatencyMs * 1000)&pkt_size=1316$streamId"
}
# The tee muxer reads a backslash as an escape, and Windows takes a slash.
if ($Record) { $outputs += "[f=mpegts]$($Record -replace '\\', '/')" }
$arguments = @(
    '-hide_banner', '-loglevel', 'warning', '-stats'
    @('-re') + $duration + @('-f', 'lavfi', '-i', ($sources -join ';'))
    # 1920x1080, as OBS sends, with a 720-pixel code in the middle; in a 2x2
    # tile it's 360 pixels across, which quirc reads (AGENTS.md).
    '-filter_complex', '[0:v]format=yuv420p,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:white[v]'
    '-map', '[v]'
    foreach ($i in 0..($Count - 1)) { '-map', "0:a:$i" }
    '-c:v', 'libx264', '-preset', 'veryfast', '-tune', 'zerolatency',
    '-b:v', '6M', '-maxrate', '6M', '-bufsize', '6M', '-g', '120',
    '-c:a', 'aac', '-b:a', '128k',
    '-f', 'tee', ($outputs -join '|')
)
Write-Verbose "ffmpeg $($arguments -join ' ')"
& ffmpeg @arguments
if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE" }
