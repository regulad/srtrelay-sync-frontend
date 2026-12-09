# The audio marks, which measure how far apart vMix keeps its inputs' audio,
# and each input's audio from its video (AGENTS.md, "Measuring vMix").
# Dot-source it.
#
# send-srt.ps1 gives output i of Count an audio track of its own: silence,
# but for a tone of $MarkLength seconds that starts exactly with video frame
# n, for every n where n mod $MarkEvery is i * Get-MarkStep(Count). So output
# i marks its frames a step after output i - 1 does, and in a mix of every
# output, a mark's place in the cycle names its output.
#
# Read-Mark finds where each mark starts, to the sample, and
# Measure-MarkSync pairs each mark with the frame of its input's video that
# shows the same number: how far its audio is from its video, and from the
# other inputs' audio.

$MarkEvery = 60
$MarkHertz = 1000
$MarkLength = 0.02

function Get-MarkStep([int] $Count) { [int][Math]::Floor($MarkEvery / $Count) }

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
    "aevalsrc=exprs='if(lt(mod(t+$phase,$MarkEvery*$frame),$MarkLength),0.5*sin(2*PI*$MarkHertz*t),0)':sample_rate=48000:channel_layout=stereo"
}

# The start of each mark in -Stream of -Path, in seconds of the file's own
# timestamps, as read-tiles.ps1 gives a frame's: where a silence of at least
# 0.05 s ends (FFmpeg's silencedetect, which reports it to the sample), if
# another starts after it. silencedetect also ends a silence at the end of
# the file. Marks of nine inputs in one mix, the most measure-srt.ps1 takes,
# are 6 frames apart, 80 ms of silence between them.
function Read-Mark([string] $Path, [string] $Stream = 'a:0') {
    $log = & ffmpeg -hide_banner -nostats -loglevel info -nostdin -copyts -i $Path -map "0:$Stream" -af 'silencedetect=noise=-30dB:duration=0.05' -f null - 2>&1
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE reading the marks in $Path" }
    $end = $null
    foreach ($line in $log) {
        if ("$line" -match 'silence_end: (-?[\d.]+)') { $end = [double] $Matches[1] }
        elseif ("$line" -match 'silence_start: ' -and $null -ne $end) { $end; $end = $null }
    }
}

# One row per mark: the input it belongs to (-InputIndex, or, for a mix of every
# input, the one whose place in the cycle is nearest), the frame number it
# marks, when it starts (Audio, in seconds), when that input's video first
# shows that number (Video, the frame's time plus -VideoOffset), AvMs, how
# far the audio follows the video in milliseconds, and Clock, the audio's
# time less the number's time on the sender's clock, which is the same for
# every input whose audio is in step. -Frames are read-tiles.ps1's rows;
# with -SharedVideo, every input's video is Tile0.
function Measure-MarkSync {
    param(
        [Parameter(Mandatory)] [object[]] $Frames,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [double[]] $Marks,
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
    $inputs = if ($InputIndex -ge 0) { @($InputIndex) } else { 0..($Count - 1) }
    function Get-Shown([int] $j, [int] $c) { if ($SharedVideo) { $Frames[$j].Tile0 } else { $Frames[$j]."Tile$c" } }
    foreach ($audio in $Marks) {
        $j = [Array]::BinarySearch($times, $audio)
        if ($j -lt 0) { $j = [Math]::Min(-$j - 1, $times.Count - 1) }
        $shown = @($inputs | ForEach-Object { Get-Shown $j $_ } | Where-Object { $null -ne $_ } | Sort-Object)
        if (-not $shown) { continue }
        $near = $shown[[int][Math]::Floor($shown.Count / 2)]
        # The marked number nearest to what the video shows, for each input
        # the mark may belong to.
        $best = $null
        foreach ($c in $inputs) {
            $below = $near - ((($near - $c * $step) % $MarkEvery) + $MarkEvery) % $MarkEvery
            foreach ($n in $below, ($below + $MarkEvery)) {
                if ($null -eq $best -or [Math]::Abs($n - $near) -lt [Math]::Abs($best.Number - $near)) { $best = @{ Input = $c; Number = $n } }
            }
        }
        if ([Math]::Abs($best.Number - $near) -gt $step / 2) { continue }
        $video = $null
        for ($k = [Math]::Max(0, $j - $MarkEvery); $k -lt [Math]::Min($times.Count, $j + $MarkEvery); $k++) {
            if ((Get-Shown $k $best.Input) -eq $best.Number) { $video = $times[$k]; break }
        }
        [pscustomobject]@{
            Input = $best.Input; Number = $best.Number; Cycle = [Math]::Floor($best.Number / $MarkEvery)
            Audio = $audio; Video = $video
            AvMs = if ($null -ne $video) { [Math]::Round(($audio - $video) * 1000, 2) } else { $null }
            Clock = $audio - $best.Number * $frameLength
        }
    }
}

# Prints each input's audio-to-video offsets, and how far apart the inputs'
# marks of each cycle were, from Measure-MarkSync's rows.
function Write-MarkSummary([object[]] $Rows, [int] $Count, [string] $Title) {
    Write-Host "$Title`: $($Rows.Count) marks"
    function Format-Stat($values) {
        $sorted = @($values | Sort-Object)
        if (-not $sorted) { return 'none' }
        '{0:N1} ms median, {1:N1} to {2:N1}' -f $sorted[[int][Math]::Floor($sorted.Count / 2)], $sorted[0], $sorted[-1]
    }
    foreach ($group in $Rows | Group-Object Input | Sort-Object { [int] $_.Name }) {
        $av = @($group.Group | Where-Object { $null -ne $_.AvMs } | ForEach-Object AvMs)
        Write-Host "  input $($group.Name): $($group.Count) marks; audio after video: $(Format-Stat $av)"
    }
    $spreads = foreach ($cycle in $Rows | Group-Object Cycle) {
        $clocks = @($cycle.Group | ForEach-Object Clock)
        if (@($cycle.Group | Select-Object -ExpandProperty Input -Unique).Count -eq $Count) {
            (($clocks | Measure-Object -Maximum).Maximum - ($clocks | Measure-Object -Minimum).Minimum) * 1000
        }
    }
    Write-Host "  audio spread across inputs, in cycles with every input marked ($(@($spreads).Count)): $(Format-Stat $spreads)"
}
