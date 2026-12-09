<#
.SYNOPSIS
Sends the same numbered frames to several SRT inputs at once, from one FFmpeg.

.DESCRIPTION
The baseline of AGENTS.md's "Measuring vMix": one FFmpeg process makes each
frame once, a QR code of its number (FFmpeg's qrencodesrc, `%{n}`) on white,
and encodes and sends it to every output as it's made, so every input gets
frame n at the same instant, from one clock. Each output is MPEG-TS over SRT,
as OBS's SRT output is, with a silent stereo AAC track beside the video.

With -Mode Listener (the default), each output listens on
<Address>:<port>, from -BasePort up, and vMix's SRT inputs call it, as they
call srtrelay in Parker's productions. FFmpeg opens its outputs in order and
starts sending once every one has been called. With -Mode Caller, each
output calls vMix's SRT input in listener mode, which must be listening
first: FFmpeg stops if a call isn't answered.

.EXAMPLE
./test/measure/send-srt.ps1 -Count 4 -Seconds 120
#>
[CmdletBinding()]
param(
    # How many SRT outputs.
    [ValidateRange(1, 16)] [int] $Count = 4,
    # Who calls whom: Listener, FFmpeg listens and vMix calls; Caller,
    # FFmpeg calls vMix.
    [ValidateSet('Listener', 'Caller')] [string] $Mode = 'Listener',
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
    [int] $Seconds = 0
)
$ErrorActionPreference = 'Stop'

# 1920x1080, as OBS sends, with a 720-pixel code in the middle; in a 2x2
# tile it's 360 pixels across, which quirc reads (AGENTS.md).
$labels = 0..($Count - 1)
$graph = '[0:v]format=yuv420p,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:white,' +
    "split=$Count$(($labels | ForEach-Object { "[v$_]" }) -join '');" +
    "[1:a]asplit=$Count$(($labels | ForEach-Object { "[a$_]" }) -join '')"

# -re paces each input at its own rate, so the two are lavfi inputs rather
# than sources inside the graph, which -re can't reach. -t goes on the
# inputs: before an output, it would end that output alone.
$duration = if ($Seconds -gt 0) { @('-t', "$Seconds") } else { @() }
$arguments = @(
    '-hide_banner', '-loglevel', 'warning', '-stats'
    @('-re') + $duration + @('-f', 'lavfi', '-i', "qrencodesrc=text='%{n}':rate=${Rate}:q=720:Q=800:level=M")
    @('-re') + $duration + @('-f', 'lavfi', '-i', 'anullsrc=r=48000:cl=stereo')
    '-filter_complex', $graph
)
foreach ($i in $labels) {
    $url = "srt://${Address}:$($BasePort + $i)?mode=$($Mode.ToLowerInvariant())&latency=$($LatencyMs * 1000)&pkt_size=1316"
    $arguments += @(
        '-map', "[v$i]", '-map', "[a$i]",
        '-c:v', 'libx264', '-preset', 'veryfast', '-tune', 'zerolatency',
        '-b:v', '6M', '-maxrate', '6M', '-bufsize', '6M', '-g', '120',
        '-c:a', 'aac', '-b:a', '128k',
        '-f', 'mpegts', $url
    )
}
Write-Verbose "ffmpeg $($arguments -join ' ')"
& ffmpeg @arguments
if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE" }
