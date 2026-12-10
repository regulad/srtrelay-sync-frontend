<#
.SYNOPSIS
Sends the same numbered frames to several virtual cameras at once, from one process.

.DESCRIPTION
The camera counterpart of send-omt.ps1 (AGENTS.md, "Measuring vMix"). It
builds vcam-send (test/measure/vcam-send) and starts it, its output going to
-Log, and returns once every camera is made: an object with the process
(Process), when it started (Started), the cameras' names (Names), which apps
list them by, and their DirectShow device paths (Paths), by which a vMix
camera input names its camera (New-VMixCameraPreset, in vmix.psm1). FFmpeg's
DirectShow device list gives each path, as its "Alternative name." The
cameras are of the interposer's media source, which vcam.ps1 installs. The caller stops the process when it's done, or calls this
with -Stop; Windows removes the cameras as it ends.

vcam-send runs the frames' filtergraph itself: send-srt.ps1's QR code of each
frame's number, on white at 1920x1080, in NV12. A camera carries no audio.
It hands every camera frame n at the same instant, on one clock, its own,
and each camera's thread writes it to the camera's shared memory, once an
app has started the camera. Every 5 s, it writes to -Log when each camera's
source last took a picture, how late it handed frames over, and each
camera's slowest write. With -Sends, it logs every write, which
read-sends.ps1 reads.

With -Stop, it stops every vcam-send started this way instead: an
interrupted caller may not have the process to stop.

.EXAMPLE
$sender = ./test/measure/send-vcam.ps1 -Count 4 -Log E:\measure\send.log
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 16)] [int] $Count = 4,
    # Frames per second, as FFmpeg takes a rate: match vMix's own, as
    # send-srt.ps1's -Rate says.
    [string] $Rate = '60000/1001',
    # How long to send; 0 sends until vcam-send is stopped.
    [int] $Seconds = 0,
    # Each camera's name, {} being its index.
    [string] $Name = 'interposer {}',
    # Where vcam-send's output goes; its errors go beside it, in .err.log.
    [string] $Log,
    # A CSV file to log every write to (vcam-send's --sends).
    [string] $Sends,
    # How long to wait for every camera.
    [int] $TimeoutSeconds = 60,
    [switch] $Stop
)
$ErrorActionPreference = 'Stop'

if ($Stop) {
    # Only this script's vcam-send has a QR code in its graph.
    Get-CimInstance Win32_Process -Filter "Name = 'vcam-send.exe'" |
        Where-Object { $_.CommandLine -match 'qrencodesrc' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    return
}
if (-not $Log) { throw '-Log is needed: the cameras'' names are read from it' }

# Cargo reads .cargo/config.toml, which says where FFmpeg is, from the folder
# it runs in.
Push-Location -LiteralPath (Join-Path $PSScriptRoot '..\..')
try {
    $built = @(& cargo build --release --quiet -p vcam-send --message-format=json-render-diagnostics)
    if ($LASTEXITCODE -ne 0) { throw "cargo couldn't build vcam-send ($LASTEXITCODE): tools/ffmpeg.ps1 fetches what it links" }
} finally {
    Pop-Location
}
$program = $built | ForEach-Object { ConvertFrom-Json -InputObject $_ } |
    Where-Object { $_.reason -eq 'compiler-artifact' -and $_.executable } | Select-Object -Last 1 -ExpandProperty executable

# The code is 720 pixels across, as send-srt.ps1's, in the middle of the
# frame.
$graph = "qrencodesrc=text='%{n}':rate=${Rate}:q=720:Q=800:level=M,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:white,format=nv12[v]"
# Start-Process joins its arguments as they are, so each is quoted here; the
# graph holds no double quote.
$arguments = @("--graph `"$graph`"", "--count $Count", "--name `"$Name`"", "--seconds $Seconds")
if ($Sends) { $arguments += "--sends `"$Sends`"" }
$errors = [IO.Path]::ChangeExtension($Log, '.err.log')
$process = Start-Process -FilePath $program -ArgumentList ($arguments -join ' ') -NoNewWindow -PassThru `
    -RedirectStandardOutput $Log -RedirectStandardError $errors
# Without its handle held, the process may lose its exit code.
$null = $process.Handle
$started = $false
try {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Milliseconds 250
        $names = @(Get-Content -LiteralPath $Log -ErrorAction SilentlyContinue | Select-String '^camera (\d+): (?!an app)(.+)$' |
            Sort-Object { [int] $_.Matches[0].Groups[1].Value } | ForEach-Object { $_.Matches[0].Groups[2].Value })
        if ($process.HasExited) { throw "vcam-send exited ($($process.ExitCode)): $(Get-Content -LiteralPath $errors -Raw)" }
        if ((Get-Date) -gt $deadline) { throw "vcam-send made $($names.Count) of $Count cameras within $TimeoutSeconds s" }
    } while ($names.Count -lt $Count)
    # Each camera's path: FFmpeg lists a device's name, then its moniker's,
    # with `_` for `:` in its `@device:pnp:` prefix.
    $listed = @(& ffmpeg -hide_banner -list_devices true -f dshow -i dummy 2>&1 | ForEach-Object { "$_" })
    $paths = foreach ($name in $names) {
        $at = [array]::FindIndex([string[]] $listed, [Predicate[string]] { param($l) $l -match "`"$([regex]::Escape($name)) \(Windows Virtual Camera\)`"" })
        if ($at -lt 0 -or $listed[$at + 1] -notmatch 'Alternative name "@device_pnp_(.+)"') { throw "FFmpeg lists no DirectShow path for $name" }
        "@device:pnp:$($Matches[1])"
    }
    $started = $true
    [pscustomobject] @{ Process = $process; Started = $process.StartTime; Names = $names; Paths = @($paths) }
} finally {
    if (-not $started) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue; $process.WaitForExit(10000) | Out-Null }
}
