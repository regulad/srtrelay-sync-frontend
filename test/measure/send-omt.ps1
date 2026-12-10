<#
.SYNOPSIS
Sends the same numbered frames to several OMT sources at once, from one process.

.DESCRIPTION
The OMT counterpart of send-srt.ps1 (AGENTS.md, "Measuring vMix"). It builds
omt-send (test/measure/omt-send) and starts it, its output going to -Log,
and returns once every source has its address: an object with the process
(Process), when it started (Started), and the sources' OMT addresses
(Addresses), `HOSTNAME (name)`, by which a vMix OMT input names its source
(New-VMixOmtPreset, in vmix.psm1).
The caller stops the process when it's done, or calls this with -Stop.

omt-send runs the frames' filtergraph itself: send-srt.ps1's QR code of each
frame's number, on white at 1920x1080, in UYVY, which libomt encodes to its
own codec, and each source's own audio marks (audio-marks.ps1), in planar
float. It hands every source frame n at the same instant, on one clock, its
own, and each source's thread sends it. Every 5 s, it writes to -Log how
many receivers each source has, how late it handed frames over, and each
source's slowest send. With -Sends, it logs every send, which read-sends.ps1
reads.

With -Stop, it stops every omt-send started this way instead: an
interrupted caller may not have the process to stop.

.EXAMPLE
$sender = ./test/measure/send-omt.ps1 -Count 4 -Log E:\measure\send.log
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 16)] [int] $Count = 4,
    # Frames per second, as FFmpeg takes a rate: match vMix's own, as
    # send-srt.ps1's -Rate says.
    [string] $Rate = '60000/1001',
    # How long to send; 0 sends until omt-send is stopped.
    [int] $Seconds = 0,
    # Each source's name, {} being its index.
    [string] $Name = 'interposer {}',
    # Where omt-send's output goes; its errors go beside it, in .err.log.
    [string] $Log,
    # Where libomt keeps its settings and logs, rather than
    # C:\ProgramData\OMT.
    [string] $Storage,
    # A CSV file to log every send to (omt-send's --sends).
    [string] $Sends,
    # How long to wait for every source's address.
    [int] $TimeoutSeconds = 60,
    [switch] $Stop
)
$ErrorActionPreference = 'Stop'

if ($Stop) {
    # Only this script's omt-send has a QR code in its graph.
    Get-CimInstance Win32_Process -Filter "Name = 'omt-send.exe'" |
        Where-Object { $_.CommandLine -match 'qrencodesrc' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    return
}
if (-not $Log) { throw '-Log is needed: the sources'' addresses are read from it' }

# Cargo reads .cargo/config.toml, which says where FFmpeg and libomt are,
# from the folder it runs in.
Push-Location -LiteralPath (Join-Path $PSScriptRoot '..\..')
try {
    $built = @(& cargo build --release --quiet -p omt-send --message-format=json-render-diagnostics)
    if ($LASTEXITCODE -ne 0) { throw "cargo couldn't build omt-send ($LASTEXITCODE): tools/ffmpeg.ps1 and tools/libomt.ps1 fetch what it links" }
} finally {
    Pop-Location
}
$program = $built | ForEach-Object { ConvertFrom-Json -InputObject $_ } |
    Where-Object { $_.reason -eq 'compiler-artifact' -and $_.executable } | Select-Object -Last 1 -ExpandProperty executable

. (Join-Path $PSScriptRoot 'audio-marks.ps1')
# The code is 720 pixels across, as send-srt.ps1's, in the middle of the
# frame.
$graph = @("qrencodesrc=text='%{n}':rate=${Rate}:q=720:Q=800:level=M,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:white,format=uyvy422[v]") +
    @(foreach ($i in 0..($Count - 1)) { "$(Get-MarkSource -Index $i -Count $Count -Rate $Rate),aformat=sample_fmts=fltp[a$i]" })
# Start-Process joins its arguments as they are, so each is quoted here; the
# graph holds no double quote.
$arguments = @("--graph `"$($graph -join ';')`"", "--count $Count", "--name `"$Name`"", "--seconds $Seconds")
if ($Storage) { $arguments += "--storage `"$Storage`"" }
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
        $addresses = @(Get-Content -LiteralPath $Log -ErrorAction SilentlyContinue | Select-String '^source (\d+): (.+)$' |
            Sort-Object { [int] $_.Matches[0].Groups[1].Value } | ForEach-Object { $_.Matches[0].Groups[2].Value })
        if ($process.HasExited) { throw "omt-send exited ($($process.ExitCode)): $(Get-Content -LiteralPath $errors -Raw)" }
        if ((Get-Date) -gt $deadline) { throw "omt-send gave $($addresses.Count) of $Count addresses within $TimeoutSeconds s" }
    } while ($addresses.Count -lt $Count)
    $started = $true
    [pscustomobject] @{ Process = $process; Started = $process.StartTime; Addresses = $addresses }
} finally {
    if (-not $started) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue; $process.WaitForExit(10000) | Out-Null }
}
