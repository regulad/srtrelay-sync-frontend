# The audio marks, which measure how far apart vMix keeps its inputs' audio,
# and each input's audio from its video (AGENTS.md, "Measuring vMix").
# Dot-source it.
#
# The senders (send-srt.ps1, send-omt.ps1) give output i of Count an audio
# track of its own: silence, but for a tone of Get-MarkLength(i) seconds that
# starts exactly with video frame n, for every n where n mod $MarkEvery is
# i * Get-MarkStep(Count). So output i marks its frames a step after output
# i - 1 does, and in a mix of every output, a mark's length names its output.
# Its place in the cycle once named it too, until vMix moved OMT inputs'
# audio by more than half a step (2026-12-09).
#
# Read-Mark finds where each mark starts, to the sample, and how long it
# lasts, and Measure-MarkSync pairs each mark with the frame of its input's
# video that shows the same number: how far its audio is from its video,
# and from the other inputs' audio.

$MarkEvery = 60
$MarkHertz = 1000
# Output i's mark lasts $MarkLength + i * $MarkLengthStep seconds. Through
# AAC, SRT and vMix's mix, a 20 ms mark measured 20.0 or 20.1 ms
# (2026-12-09). With nine outputs, the most measure-output.ps1 takes, marks
# are 6 frames (100 ms) apart, and the longest lasts 60 ms.
$MarkLength = 0.02
$MarkLengthStep = 0.005

function Get-MarkStep([int] $Count) { [int][Math]::Floor($MarkEvery / $Count) }
function Get-MarkLength([int] $Index) { $MarkLength + $Index * $MarkLengthStep }

# A rate as FFmpeg takes it (60, 60000/1001) as its numerator and denominator.
function Split-Rate([string] $Rate) {
    $parts = @($Rate -split '/')
    if ($parts.Count -eq 1) { $parts += '1' }
    [double] $parts[0], [double] $parts[1]
}

# The lavfi source of output -Index's marks, at the video's -Rate: the tone
# sounds while (t + phase) mod cycle < length, which first holds at the
# sample where frame k * $MarkEvery + Index * step starts.
function Get-MarkSource([int] $Index, [int] $Count, [string] $Rate) {
    $numerator, $denominator = Split-Rate $Rate
    $frame = "($denominator/$numerator)"
    $phase = "(($MarkEvery-$($Index * (Get-MarkStep $Count)))*$frame)"
    "aevalsrc=exprs='if(lt(mod(t+$phase,$MarkEvery*$frame),$(Get-MarkLength $Index)),0.5*sin(2*PI*$MarkHertz*t),0)':sample_rate=48000:channel_layout=stereo"
}

# Each mark in -Stream of -Path: where it starts (Start), in seconds of the
# file's own timestamps, as read-tiles.ps1 gives a frame's, and how long it
# lasts (Length). A mark is a sound between silences of at least 10 ms
# (FFmpeg's silencedetect, which reports where each starts and ends, to the
# sample): the tone falls below its threshold only for microseconds at a
# time. silencedetect also ends a silence at the end of the file, which
# starts no mark.
function Read-Mark([string] $Path, [string] $Stream = 'a:0') {
    $log = & ffmpeg -hide_banner -nostats -loglevel info -nostdin -copyts -i $Path -map "0:$Stream" -af 'silencedetect=noise=-30dB:duration=0.01' -f null - 2>&1
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE reading the marks in $Path" }
    $end = $null
    foreach ($line in $log) {
        if ("$line" -match 'silence_end: (-?[\d.]+)') { $end = [double] $Matches[1] }
        elseif ("$line" -match 'silence_start: (-?[\d.]+)' -and $null -ne $end) {
            [pscustomobject]@{ Start = $end; Length = [double] $Matches[1] - $end }
            $end = $null
        }
    }
}

# One row per mark: the input it belongs to, named by its length, the frame
# number it marks, when it starts (Audio, in seconds), when that input's
# video first shows that number (Video, the frame's time plus
# -VideoOffset), AvMs, how far the audio follows the video in milliseconds,
# and Clock, the audio's time less the number's time on the sender's clock,
# which is the same for every input whose audio is in step. The number is
# the one the input marks that is nearest to what its video shows at the
# mark, which holds while its audio is within half a cycle (30 frames) of
# its video. -Marks are Read-Mark's; a mark of no input's length (two that
# ran together, say) is left out, and with -InputIndex, so is one of another
# input's. -Frames are read-tiles.ps1's rows; with -SharedVideo, every
# input's video is Tile0.
function Measure-MarkSync {
    param(
        [Parameter(Mandatory)] [object[]] $Frames,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Marks,
        [Parameter(Mandatory)] [int] $Count,
        [Parameter(Mandatory)] [string] $Rate,
        [int] $InputIndex = -1,
        [double] $VideoOffset = 0,
        [switch] $SharedVideo
    )
    $numerator, $denominator = Split-Rate $Rate
    $frameLength = $denominator / $numerator
    $step = Get-MarkStep $Count
    $times = [double[]] @($Frames | ForEach-Object { [double] $_.Time + $VideoOffset })
    function Get-Shown([int] $j, [int] $c) { if ($SharedVideo) { $Frames[$j].Tile0 } else { $Frames[$j]."Tile$c" } }
    foreach ($mark in $Marks) {
        $c = [int][Math]::Round(($mark.Length - $MarkLength) / $MarkLengthStep)
        if ($c -lt 0 -or $c -ge $Count -or [Math]::Abs($mark.Length - (Get-MarkLength $c)) -gt $MarkLengthStep / 2) { continue }
        if ($InputIndex -ge 0 -and $c -ne $InputIndex) { continue }
        $audio = $mark.Start
        $j = [Array]::BinarySearch($times, $audio)
        if ($j -lt 0) { $j = [Math]::Min(-$j - 1, $times.Count - 1) }
        $shown = Get-Shown $j $c
        if ($null -eq $shown) { continue }
        # The number input c marks that is nearest to what its video shows.
        $below = $shown - ((($shown - $c * $step) % $MarkEvery) + $MarkEvery) % $MarkEvery
        $number = if ($shown - $below -le $MarkEvery / 2) { $below } else { $below + $MarkEvery }
        $video = $null
        for ($k = [Math]::Max(0, $j - $MarkEvery); $k -lt [Math]::Min($times.Count, $j + $MarkEvery); $k++) {
            if ((Get-Shown $k $c) -eq $number) { $video = $times[$k]; break }
        }
        [pscustomobject]@{
            Input = $c; Number = $number; Cycle = [Math]::Floor($number / $MarkEvery)
            Audio = $audio; Video = $video
            AvMs = if ($null -ne $video) { [Math]::Round(($audio - $video) * 1000, 2) } else { $null }
            Clock = $audio - $number * $frameLength
        }
    }
}

# Measure-MarkSync's rows for marks whose video can't be read, without Video
# or AvMs: each mark's number is the one its input marks that is nearest to
# its time, counting frames from -Origin, the start of an input 0 mark,
# which is numbered 0. So its Clock is relative to that mark's, which is
# enough to compare inputs' audio and to find steps, while every input's
# audio is within half a cycle of input 0's.
function Measure-MarkClock {
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Marks,
        [Parameter(Mandatory)] [int] $Count,
        [Parameter(Mandatory)] [string] $Rate,
        [Parameter(Mandatory)] [double] $Origin,
        [int] $InputIndex = -1
    )
    $numerator, $denominator = Split-Rate $Rate
    $frameLength = $denominator / $numerator
    $step = Get-MarkStep $Count
    foreach ($mark in $Marks) {
        $c = [int][Math]::Round(($mark.Length - $MarkLength) / $MarkLengthStep)
        if ($c -lt 0 -or $c -ge $Count -or [Math]::Abs($mark.Length - (Get-MarkLength $c)) -gt $MarkLengthStep / 2) { continue }
        if ($InputIndex -ge 0 -and $c -ne $InputIndex) { continue }
        $at = ($mark.Start - $Origin) / $frameLength
        $whole = [int][Math]::Floor($at)
        $below = $whole - ((($whole - $c * $step) % $MarkEvery) + $MarkEvery) % $MarkEvery
        $number = if ($at - $below -le $MarkEvery / 2) { $below } else { $below + $MarkEvery }
        [pscustomobject]@{
            Input = $c; Number = $number; Cycle = [Math]::Floor($number / $MarkEvery)
            Audio = $mark.Start; Video = $null; AvMs = $null
            Clock = $mark.Start - $number * $frameLength
        }
    }
}

# Prints each input's audio-to-video offsets, and its steps: each time its
# audio moved on the sender's clock (Clock) by more than -StepMs from one
# mark to its next, when (the mark's Audio, in seconds) and by how much. Then
# how far apart the inputs' marks of each cycle were. From Measure-MarkSync's
# rows.
function Write-MarkSummary([object[]] $Rows, [int] $Count, [string] $Title, [double] $StepMs = 2) {
    Write-Host "$Title`: $($Rows.Count) marks"
    function Format-Stat($values) {
        $sorted = @($values | Sort-Object)
        if (-not $sorted) { return 'none' }
        '{0:N1} ms median, {1:N1} to {2:N1}' -f $sorted[[int][Math]::Floor($sorted.Count / 2)], $sorted[0], $sorted[-1]
    }
    foreach ($group in $Rows | Group-Object Input | Sort-Object { [int] $_.Name }) {
        $av = @($group.Group | Where-Object { $null -ne $_.AvMs } | ForEach-Object AvMs)
        $marks = @($group.Group | Sort-Object Audio)
        $steps = @(for ($k = 1; $k -lt $marks.Count; $k++) {
            $moved = ($marks[$k].Clock - $marks[$k - 1].Clock) * 1000
            if ([Math]::Abs($moved) -gt $StepMs) { '{0:N1} ms at {1:N1} s' -f $moved, $marks[$k].Audio }
        })
        $stepText = if ($steps) { "$($steps.Count) steps: $($steps -join ', ')" } else { 'no steps' }
        Write-Host "  input $($group.Name): $($group.Count) marks; audio after video: $(Format-Stat $av); $stepText"
    }
    $spreads = foreach ($cycle in $Rows | Group-Object Cycle) {
        $clocks = @($cycle.Group | ForEach-Object Clock)
        if (@($cycle.Group | Select-Object -ExpandProperty Input -Unique).Count -eq $Count) {
            (($clocks | Measure-Object -Maximum).Maximum - ($clocks | Measure-Object -Minimum).Minimum) * 1000
        }
    }
    Write-Host "  audio spread across inputs, in cycles with every input marked ($(@($spreads).Count)): $(Format-Stat $spreads)"
}
