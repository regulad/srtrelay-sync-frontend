<#
.SYNOPSIS
Reads the frame numbers in each tile of a recording, and how far apart they are.

.DESCRIPTION
The reading side of AGENTS.md's "Measuring vMix". FFmpeg's quirc filter
decodes every QR code in every frame of the recording; each code goes to the
tile its corners' center falls in, of a -Columns by -Rows grid over the
picture. A tile with no code decoded in a frame is empty there.

It returns one object per frame: its number, its time in the file's own
timestamps (FFmpeg's -copyts, so that a stream that starts later shows it),
and each tile's frame number (Tile0 to TileN, left to right, then top to
bottom). The
spread of a frame is the largest of its tiles' numbers less the smallest:
how many frames apart vMix composited its inputs. With -Summary, it prints
the spreads' counts, each tile's lag behind the frame's highest number, and
each tile's repeats and skips (the same number as the frame before, or more
than one ahead of it), which show where vMix's clock and the sender's slip.

.EXAMPLE
./test/measure/read-tiles.ps1 -Path capture.mp4 -Summary
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Path,
    [int] $Columns = 2,
    [int] $Rows = 2,
    # Prints the summary after the frames.
    [switch] $Summary
)
$ErrorActionPreference = 'Stop'
$Path = (Resolve-Path -LiteralPath $Path).ProviderPath

$size = & ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0 $Path
if ($LASTEXITCODE -ne 0) { throw "FFprobe couldn't read $Path" }
$width, $height = ($size -split ',') | ForEach-Object { [int]$_ }
$tileWidth = $width / $Columns
$tileHeight = $height / $Rows
$tiles = $Columns * $Rows

# A filtergraph takes a drive's colon as an option separator, so the
# metadata goes to a file named relative to FFmpeg's working directory.
$metadata = New-TemporaryFile
Push-Location -LiteralPath $metadata.DirectoryName
try {
    & ffmpeg -hide_banner -loglevel error -nostdin -copyts -i $Path -an -vf "quirc,metadata=print:file=$($metadata.Name)" -f null -
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE reading $Path" }
} finally {
    Pop-Location
}

$frames = [System.Collections.Generic.List[object]]::new()
$frame = $null
$codes = @{}
function Complete-Frame {
    if ($null -eq $frame) { return }
    $row = [ordered]@{ Frame = $frame.Number; Time = $frame.Time }
    $numbers = [object[]]::new($tiles)
    foreach ($code in $codes.Values) {
        if ($null -eq $code.Payload -or $code.Payload -notmatch '^\d+$') { continue }
        $column = [Math]::Min($Columns - 1, [Math]::Floor($code.X / $code.Corners / $tileWidth))
        $line = [Math]::Min($Rows - 1, [Math]::Floor($code.Y / $code.Corners / $tileHeight))
        $numbers[$line * $Columns + $column] = [long]$code.Payload
    }
    for ($t = 0; $t -lt $tiles; $t++) { $row["Tile$t"] = $numbers[$t] }
    $frames.Add([pscustomobject]$row)
}
switch -Regex -File $metadata.FullName {
    '^frame:(\d+)\s+pts:\S+\s+pts_time:(\S+)' {
        Complete-Frame
        $frame = @{ Number = [int]$Matches[1]; Time = [double]$Matches[2] }
        $codes = @{}
    }
    '^lavfi\.quirc\.(\d+)\.corner\.\d\.([xy])=(\d+)' {
        $code = $codes[$Matches[1]]
        if (-not $code) { $code = $codes[$Matches[1]] = @{ X = 0.0; Y = 0.0; Corners = 0; Payload = $null } }
        if ($Matches[2] -eq 'x') { $code.X += [int]$Matches[3]; $code.Corners++ } else { $code.Y += [int]$Matches[3] }
    }
    '^lavfi\.quirc\.(\d+)\.payload=(.*)$' {
        $code = $codes[$Matches[1]]
        if (-not $code) { $code = $codes[$Matches[1]] = @{ X = 0.0; Y = 0.0; Corners = 0; Payload = $null } }
        $code.Payload = $Matches[2]
    }
}
Complete-Frame
Remove-Item -LiteralPath $metadata.FullName

$frames

if ($Summary) {
    $names = 0..($tiles - 1) | ForEach-Object { "Tile$_" }
    $complete = @($frames | Where-Object { $row = $_; -not ($names | Where-Object { $null -eq $row.$_ }) })
    Write-Host ("{0} frames, {1} with every tile read" -f $frames.Count, $complete.Count)
    $spreads = $complete | ForEach-Object {
        $values = foreach ($n in $names) { $_.$n }
        ($values | Measure-Object -Maximum).Maximum - ($values | Measure-Object -Minimum).Minimum
    }
    Write-Host 'Spread, in frames (count):'
    $spreads | Group-Object | Sort-Object { [int]$_.Name } | ForEach-Object { Write-Host ("  {0,4}: {1}" -f $_.Name, $_.Count) }
    foreach ($n in $names) {
        $lags = $complete | ForEach-Object {
            $row = $_
            (($names | ForEach-Object { $row.$_ }) | Measure-Object -Maximum).Maximum - $row.$n
        }
        $lagText = ($lags | Group-Object | Sort-Object { [int]$_.Name } | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ', '
        $repeats = 0; $skips = 0; $previous = $null
        foreach ($row in $frames) {
            $value = $row.$n
            if ($null -ne $value -and $null -ne $previous) {
                if ($value -eq $previous) { $repeats++ } elseif ($value -gt $previous + 1) { $skips++ }
            }
            if ($null -ne $value) { $previous = $value }
        }
        Write-Host ("{0}: lag behind the highest {1}; {2} repeats, {3} skips" -f $n, $lagText, $repeats, $skips)
    }
}
