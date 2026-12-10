<#
.SYNOPSIS
Measures how far apart vMix's Instant Replay records several SRT or OMT inputs' frames and audio.

.DESCRIPTION
The Replay measurement of AGENTS.md's "Measuring vMix", from start to
finish, of -Count inputs of one -Transport: SRT, the baseline, or OMT.

1. In a temporary folder, it writes a preset of the inputs (SRT's listen,
   with the hardware decoder off, as Replay needs), and a Replay session
   folder holding a session file that sets only the recording format:
   vMix's own output size and frame interval, read from its user.config
   (below).
2. It attaches beamdump's speaker, which plays nowhere (beamdump.ps1), and
   starts vMix on the preset, out of sight (start-vmix.ps1), playing its
   Master Output to the speaker and its Headphones to none
   (New-VMixAudioOutputSetting), and checks that vMix plays to no other
   device, so that nothing it plays is heard. Then it starts the
   sender, which sends every input the same QR-numbered frames at the same
   instant, at vMix's own frame rate, each with its own audio marks
   (audio-marks.ps1): send-srt.ps1, which calls SRT's inputs, or
   send-omt.ps1, which starts first, since the preset names OMT's sources
   by their addresses.
3. It waits, up to -WarmupSeconds, for every input to show a frame number,
   and turns every input's audio on (AudioOn).
4. Through vMix's windows, from a helper on its desktop
   (ui/invoke-helper.ps1), it adds a Replay input on the session folder
   (ui/add-replay.ps1), and chooses the inputs as its cameras
   (ui/configure-replay.ps1): vMix's API can do neither.
5. It records for -Seconds (ReplayStartRecording, ReplayStopRecording).
6. However that goes, it stops the sender, vMix (stop-vmix.ps1), and then
   beamdump, which vMix mustn't outlive.
7. It tiles the cameras' recordings into recorded.mkv in -OutputFolder,
   frame i of each side by side: Replay starts every camera's file at the
   same instant (the session file gives them one start), so frame i of each
   is the same moment to Replay. It reads the tiles (read-tiles.ps1) into
   frames.csv, prints the summary, and writes the run's settings to run.json,
   with what beamdump took, and the session file vMix wrote to replay2.xml.
8. It reads the audio marks in each camera's file, pairs each with the
   frame of that camera that shows its number, and prints how far each
   camera's audio is from its video, and how far apart the cameras' audio
   is (marks.csv).
9. It removes the temporary folder, recordings and all.

The session file: in an empty folder, Replay made a session that recorded
PAL 25p, though its settings window then showed NTSC 59.94p chosen; with a
session file holding only the format, it recorded that (vMix 30.0.0.38,
2026-12-09).

.EXAMPLE
./test/measure/measure-replay.ps1 -OutputFolder E:\measure\replay-1 -Seconds 60

.EXAMPLE
./test/measure/measure-replay.ps1 -Transport OMT -OutputFolder E:\measure\replay-omt-1 -Seconds 60
#>
[CmdletBinding()]
param(
    # Where recorded.mkv, frames.csv, marks.csv, run.json, replay2.xml,
    # ui.log and beamdump.log go, and for OMT, the sender's log, send.log,
    # and libomt's, in omt. Never vMix's storage folder, which Nextcloud
    # syncs on Parker's machine.
    [Parameter(Mandatory)] [string] $OutputFolder,
    [ValidateSet('SRT', 'OMT')] [string] $Transport = 'SRT',
    # Replay's settings window offers six cameras; FFmpeg's xstack, which
    # tiles them, takes two or more.
    [ValidateRange(2, 6)] [int] $Count = 4,
    [int] $Seconds = 60,
    [int] $WarmupSeconds = 30,
    # OMT's alone: each input's "Increase Buffer Size" (New-VMixOmtPreset).
    [switch] $OmtIncreaseBuffer,
    # SRT's alone.
    [int] $LatencyMs = 200,
    [int] $BasePort = 10001,
    # Replay's recording bit rate in Mbps: 100 is what vMix chose for a new
    # session.
    [int] $BitRate = 100,
    # Keeps the cameras' recordings, Replay's own files, in -OutputFolder:
    # at 100 Mbps, 750 MB a minute each.
    [switch] $KeepRecordings
)
$ErrorActionPreference = 'Stop'
$OutputFolder = (New-Item -ItemType Directory -Force -Path $OutputFolder).FullName
Import-Module (Join-Path $PSScriptRoot 'vmix.psm1') -Force
. (Join-Path $PSScriptRoot 'vmix-files.ps1')
. (Join-Path $PSScriptRoot 'audio-marks.ps1')
. (Join-Path $PSScriptRoot 'beamdump.ps1')

# vMix's output format, from its settings: FrameRate is a frame's length in
# 100 ns units, and OutputSize its width x height (AGENTS.md).
$config = Get-VMixUserFile | Where-Object { $_ -like '*\user.config' } | ForEach-Object { Get-Item -LiteralPath $_ } | Sort-Object LastWriteTime | Select-Object -Last 1
if (-not $config) { throw "no vMix user.config: start vMix once, and set its output format" }
[xml] $settings = Get-Content -LiteralPath $config.FullName -Raw
function Get-Setting([string] $name) { $settings.SelectSingleNode("//setting[@name='$name']/value").InnerText }
$interval = [int64] (Get-Setting 'FrameRate')
$width, $height = (Get-Setting 'OutputSize') -split 'x' | ForEach-Object { [int] $_ }
$rate = "10000000/$interval"

$columns = [int][Math]::Ceiling([Math]::Sqrt($Count))
$rows = [int][Math]::Ceiling($Count / $columns)
$tileWidth = [int]($width / $columns)
$tileHeight = [int]($height / $rows)

$work = [IO.Directory]::CreateTempSubdirectory('interposer-').FullName
$log = Join-Path $OutputFolder 'ui.log'
$recorded = Join-Path $OutputFolder 'recorded.mkv'
$run = [ordered]@{
    Started = (Get-Date).ToString('o'); Transport = $Transport; Count = $Count; Seconds = $Seconds
    Format = "${width}x$height, $interval x 100 ns"; BitRate = $BitRate; Columns = $columns; Rows = $rows
}
if ($Transport -eq 'SRT') { $run.LatencyMs = $LatencyMs }
$senderLog = Join-Path $OutputFolder 'send.log'
try {
    $preset = Join-Path $work 'measure-replay.vmix'
    $session = (New-Item -ItemType Directory -Path (Join-Path $work 'session')).FullName
    # The elements and the version are those vMix 30.0.0.38 wrote in a
    # session's replay2.xml.
    Set-Content -LiteralPath (Join-Path $session 'replay2.xml') -NoNewline -Value (
        "<replay><version>3</version><video><width>$width</width><height>$height</height><interval>$interval</interval>" +
        "<bitRate>$BitRate</bitRate><fieldOrder>0</fieldOrder><fileFormat>0</fileFormat></video></replay>")

    $senderJob = $null
    $beamdump = $null
    $beamdumpLog = Join-Path $OutputFolder 'beamdump.log'
    $vmixStarted = $false
    try {
        if ($Transport -eq 'OMT') {
            $omt = & (Join-Path $PSScriptRoot 'send-omt.ps1') -Count $Count -Rate $rate -Log $senderLog -Storage (Join-Path $OutputFolder 'omt') `
                -Sends (Join-Path $OutputFolder 'sends.csv')
            $run.Sources = $omt.Addresses
            $run.IncreaseBuffer = [bool]$OmtIncreaseBuffer
            New-VMixOmtPreset -Path $preset -Address $omt.Addresses -IncreaseBuffer:$OmtIncreaseBuffer
        } else {
            New-VMixSrtPreset -Path $preset -Count $Count -BasePort $BasePort -LatencyMs $LatencyMs -Listen
        }
        $beamdump = Start-Beamdump -Log $beamdumpLog
        $vmix = & (Join-Path $PSScriptRoot 'start-vmix.ps1') -Preset $preset `
            -Setting (New-VMixAudioOutputSetting -MasterOutput $beamdump.Speaker -Headphones None)
        $vmixStarted = $true
        Assert-PlaysOnlyToBeamdump $vmix.Id $beamdump.Speaker
        $state = Get-VMixState
        $run.VMix = "$($state.vmix.version) $($state.vmix.edition)"
        if ($Transport -eq 'SRT') {
            $senderJob = Start-Job -ArgumentList (Join-Path $PSScriptRoot 'send-srt.ps1'), $Count, $BasePort, $LatencyMs, $rate -ScriptBlock {
                param($script, $count, $port, $latency, $rate)
                & $script -Count $count -Mode Caller -BasePort $port -LatencyMs $latency -Rate $rate *>&1
            }
        }

        # Every input shows a frame number before Replay is added.
        # The preset's inputs, numbered from 1 in its order.
        $inputs = @(Get-VMixInput | Where-Object { [int] $_.number -le $Count -and $_.type -eq $Transport } | Sort-Object { [int] $_.number })
        if ($inputs.Count -ne $Count) { throw "vMix has $($inputs.Count) of the preset's $Count inputs" }
        $run.Cameras = $inputs.title
        $deadline = (Get-Date).AddSeconds($WarmupSeconds)
        Push-Location -LiteralPath $work
        try {
            do {
                Start-Sleep -Seconds 2
                $live = @($inputs | Where-Object {
                    Invoke-VMixFunction SnapshotInput @{ Input = $_.key; Value = (Join-Path $work 'check.png') }
                    Start-Sleep -Milliseconds 300
                    (Test-Path check.png) -and (& ffmpeg -hide_banner -loglevel error -nostdin -i check.png -vf 'quirc,metadata=print:file=-' -f null - 2>&1 |
                        Select-String '\.payload=\d+$')
                    Remove-Item check.png -ErrorAction SilentlyContinue
                })
                if ($live.Count -eq $Count) { break }
                if ((Get-Date) -gt $deadline) {
                    throw "Only $($live.Count) of $Count inputs showed a frame number within $WarmupSeconds s. Sender: $(if ($senderJob) { (Receive-Job $senderJob -Keep | Select-Object -Last 2) -join ' ' } else { (Get-Content -LiteralPath $senderLog -Tail 2) -join ' ' })"
                }
            } while ($true)
        } finally {
            Pop-Location
        }
        foreach ($camera in $inputs) { Invoke-VMixFunction AudioOn @{ Input = $camera.key } }

        $helper = Join-Path $PSScriptRoot 'ui\invoke-helper.ps1'
        & $helper -Script (Join-Path $PSScriptRoot 'ui\add-replay.ps1') -Log $log -Arguments @{ SessionFolder = $session }
        if (-not (Get-VMixInput | Where-Object type -eq 'Replay')) { throw 'vMix has no Replay input after Add Input' }
        & $helper -Script (Join-Path $PSScriptRoot 'ui\configure-replay.ps1') -Log $log -Arguments @{ Cameras = ($inputs.title -join '|') }

        # Replay may take a moment to take its cameras after OK.
        $deadline = (Get-Date).AddSeconds(10)
        while ($true) {
            try { Invoke-VMixFunction ReplayStartRecording; break }
            catch { if ((Get-Date) -gt $deadline) { throw }; Start-Sleep -Seconds 1 }
        }
        $run.RecordingStarted = (Get-Date).ToString('o')
        Start-Sleep -Seconds $Seconds
        Invoke-VMixFunction ReplayStopRecording
    } finally {
        if ($senderJob) { Stop-Job $senderJob -ErrorAction SilentlyContinue; Remove-Job $senderJob -Force -ErrorAction SilentlyContinue }
        if ($Transport -eq 'OMT') { & (Join-Path $PSScriptRoot 'send-omt.ps1') -Stop }
        else { & (Join-Path $PSScriptRoot 'send-srt.ps1') -Stop -BasePort $BasePort }
        if ($vmixStarted) { & (Join-Path $PSScriptRoot 'stop-vmix.ps1') }
        if ($beamdump) {
            $stopped = @(Stop-Beamdump $beamdump)
            $run.Beamdump = @(Get-Content -LiteralPath $beamdumpLog -Tail 1) + $stopped
        }
    }

    # Camera n records to stream-<start>-<n>.mpg, in the session folder.
    Copy-Item -LiteralPath (Join-Path $session 'replay2.xml') -Destination $OutputFolder
    $files = foreach ($n in 1..$Count) {
        $file = Get-ChildItem -LiteralPath $session -Filter "stream-*-$n.mpg" | Sort-Object Name | Select-Object -First 1
        if (-not $file) { throw "no recording of camera $n in $session" }
        if ($KeepRecordings) { Copy-Item -LiteralPath $file.FullName -Destination $OutputFolder }
        $file.FullName
    }
    # Frame i of each file at the same time, i frame lengths in; each scaled
    # to its tile.
    $graph = @(for ($i = 0; $i -lt $Count; $i++) { "[$($i):v]setpts=N*$interval/10000000/TB,scale=${tileWidth}:$tileHeight[t$i]" })
    $layout = @(for ($i = 0; $i -lt $Count; $i++) { "$(($i % $columns) * $tileWidth)_$([Math]::Floor($i / $columns) * $tileHeight)" })
    $tiles = (0..($Count - 1) | ForEach-Object { "[t$_]" }) -join ''
    $graph += "${tiles}xstack=inputs=${Count}:layout=$($layout -join '|'):fill=black"
    & ffmpeg -hide_banner -loglevel error -nostdin -y @($files | ForEach-Object { '-i'; $_ }) -filter_complex ($graph -join ';') `
        -c:v libx264 -preset ultrafast -qp 0 -pix_fmt yuv420p $recorded
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg exited with $LASTEXITCODE tiling the recordings" }
    # Each camera's audio marks, and where its video and audio start, in its
    # file's timestamps.
    $cameraMarks = @(foreach ($file in $files) {
        $starts = @(& ffprobe -v error -show_entries stream=codec_type,start_time -of csv=p=0 $file)
        if ($LASTEXITCODE -ne 0) { throw "FFprobe couldn't read $file" }
        $video, $audio = 'video', 'audio' | ForEach-Object { $type = $_; [double] ((@($starts) -like "$type,*")[0] -split ',')[1] }
        @{ VideoStart = $video; AudioStart = $audio; Marks = @(Read-Mark $file) }
    })
    $run.CameraStarts = @($cameraMarks | ForEach-Object { "video $($_.VideoStart) s, audio $($_.AudioStart) s" })
} finally {
    Remove-VMixWorkFolder -Path $work
}

$frames = @(& (Join-Path $PSScriptRoot 'read-tiles.ps1') -Path $recorded -Columns $columns -Rows $rows -Summary)
if ($frames.Count) {
    $frames | Export-Csv -LiteralPath (Join-Path $OutputFolder 'frames.csv') -NoTypeInformation
    # recorded.mkv counts each camera's frames rather than timing them, in
    # whole milliseconds: frame i of a camera is i frame lengths after its
    # video's start.
    $counted = @($frames | ForEach-Object { $row = $_.PSObject.Copy(); $row.Time = $row.Frame * $interval / 10000000; $row })
    $marks = @(for ($i = 0; $i -lt $Count; $i++) {
        Measure-MarkSync -Frames $counted -Marks $cameraMarks[$i].Marks -Count $Count -Rate $rate -InputIndex $i -VideoOffset $cameraMarks[$i].VideoStart
    })
} else {
    # Replay's files of OMT inputs hold video that FFmpeg doesn't decode
    # (AGENTS.md), but their audio reads. Replay starts every camera's file
    # at the same instant, so their marks are on one timeline.
    Write-Warning 'No frame number could be read from the cameras'' recordings: only their audio is measured, against each other.'
    $origin = @($cameraMarks[0].Marks | Where-Object { [Math]::Abs($_.Length - (Get-MarkLength 0)) -le $MarkLengthStep / 2 })[0].Start
    $marks = @(for ($i = 0; $i -lt $Count; $i++) {
        Measure-MarkClock -Marks $cameraMarks[$i].Marks -Count $Count -Rate $rate -InputIndex $i -Origin $origin
    })
}
Write-MarkSummary -Rows $marks -Count $Count -Title 'Replay''s audio'
$marks | Export-Csv -LiteralPath (Join-Path $OutputFolder 'marks.csv') -NoTypeInformation
if ($Transport -eq 'OMT') {
    # What the sender put between the sources while Replay recorded.
    $from = ([datetime] $run.RecordingStarted - $omt.Started).TotalSeconds
    & (Join-Path $PSScriptRoot 'read-sends.ps1') -Path (Join-Path $OutputFolder 'sends.csv') -Rate $rate -From $from -To ($from + $Seconds)
}
$run | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutputFolder 'run.json')
