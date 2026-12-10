<#
.SYNOPSIS
Reads a sender's log of sends: how late it sent each input's frames, and how far apart.

.DESCRIPTION
For the file send-omt.ps1's or send-vcam.ps1's -Sends names (omt-send's or
vcam-send's --sends): what the sender itself put between its sources, OMT
sources or cameras, before vMix. A camera's send is its write to the
camera's shared memory. Of the video frames due from -From to -To seconds
on the sender's clock, it prints how late each source's sends ended, after
the frame was due, and how far apart the sources' sends of the same frame
ended, in milliseconds: the median, the 99th percentile and the most, and
how many frames' sends ended more than a frame apart.

With -PassThru, it returns a row per frame: its Number, counted from 0 at
the sender's start, when it was due (Due, in seconds), how far apart its
sends ended (SpreadMs), and how late each source's ended (Late0, Late1,
... in milliseconds).

.EXAMPLE
./test/measure/read-sends.ps1 -Path E:\measure\omt-1\sends.csv -Rate 60000/1001 -From 20 -To 80
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Path,
    # The video's frame rate, as FFmpeg takes it, which numbers the frames.
    [string] $Rate = '60000/1001',
    [double] $From = 0,
    [double] $To = [double]::MaxValue,
    [switch] $PassThru
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'audio-marks.ps1')
$numerator, $denominator = Split-Rate $Rate

# Each video frame's sends, by its timestamp.
$frames = [ordered]@{}
$count = 0
foreach ($row in Import-Csv -LiteralPath $Path) {
    if ($row.kind -ne 'v') { continue }
    $due = [double] $row.timestamp_us / 1e6
    if ($due -lt $From -or $due -gt $To) { continue }
    if (-not $frames.Contains($row.timestamp_us)) { $frames[$row.timestamp_us] = @{} }
    $source = [int] $row.source
    $frames[$row.timestamp_us][$source] = ([double] $row.ended_us - [double] $row.timestamp_us) / 1000
    $count = [Math]::Max($count, $source + 1)
}

function Format-Stat([double[]] $values) {
    if (-not $values) { return 'none' }
    $sorted = [double[]] ($values | Sort-Object)
    '{0:N1} ms median, {1:N1} at the 99th percentile, {2:N1} at most' -f `
        $sorted[[int][Math]::Floor($sorted.Count / 2)], $sorted[[int][Math]::Floor(($sorted.Count - 1) * 0.99)], $sorted[-1]
}
$frameMs = 1000 * $denominator / $numerator
$rows = foreach ($key in $frames.Keys) {
    $late = $frames[$key]
    if ($late.Count -lt $count) { continue }
    $values = [double[]] @(0..($count - 1) | ForEach-Object { $late[$_] })
    $row = [ordered]@{
        Number = [int][Math]::Round([double] $key / 1e6 * $numerator / $denominator)
        Due = [double] $key / 1e6
        SpreadMs = ($values | Measure-Object -Maximum).Maximum - ($values | Measure-Object -Minimum).Minimum
    }
    for ($i = 0; $i -lt $count; $i++) { $row["Late$i"] = $values[$i] }
    [pscustomobject] $row
}
$rows = @($rows | Sort-Object Due)
Write-Host "The sender's video sends, of $($rows.Count) frames from $From to $([Math]::Min($To, ($rows | Select-Object -Last 1).Due)) s:"
for ($i = 0; $i -lt $count; $i++) {
    Write-Host "  source $i ended: $(Format-Stat ($rows | ForEach-Object "Late$i")) after the frame was due"
}
$apart = @($rows | Where-Object SpreadMs -gt $frameMs).Count
Write-Host "  the sources' sends of a frame ended: $(Format-Stat ($rows | ForEach-Object SpreadMs)) apart; more than a frame apart in $apart frames"
if ($PassThru) { $rows }
