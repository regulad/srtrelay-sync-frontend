<#
.SYNOPSIS
Stops the vMix that start-vmix.ps1 started, puts back the user's files, and
checks that nothing is left on its desktop.

.DESCRIPTION
Stops the helpers of ui/invoke-helper.ps1 still running, vMix and every
process it started, and waits for them to exit, then moves each
.interposer-backup that start-vmix.ps1 made back over the file vMix wrote
(see start-vmix.ps1 for which, and why). It stops only what a run started:
the vMix of -Id, any process with a window on the run's desktop, which
nothing else uses, the processes those started, and the helpers, which it
knows by their command line naming ui/. A vMix the user started elsewhere is
left alone.

Then it checks that the desktop is gone, which it is once nothing runs on
it. If anything still has a window there, it stops that process too. It
fails, naming what's left, if the desktop outlives that, so that nothing
keeps running where nobody can see it.

.EXAMPLE
./test/measure/stop-vmix.ps1 -Id $vmix.Id
#>
[CmdletBinding()]
param(
    # The desktop start-vmix.ps1 used.
    [string] $Desktop = 'interposer-measure',
    # The process ID of the vMix that start-vmix.ps1 started, where known.
    [int] $Id = 0
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'hidden-desktop.ps1')

# A helper of ui/invoke-helper.ps1's still running on the desktop: it has
# no window, so the windows below wouldn't name it.
$helpers = Join-Path $PSScriptRoot 'ui'
Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe'" |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine.Contains($helpers) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -Confirm:$false -ErrorAction SilentlyContinue }

# The run's vMix, and anything with a window on its desktop, then any
# process those started, such as vMix's capture helpers. -Id counts only
# while it's still vMix, since Windows reuses the ID of a process that has
# exited.
$running = @([HiddenDesktop]::Windows($Desktop) | ForEach-Object { [int]($_ -split "`t")[0] } | Sort-Object -Unique |
    ForEach-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
if ($Id) {
    $running += @(Get-Process -Id $Id -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -in 'vMix64', 'vMix' -and $running.Id -notcontains $_.Id })
}
foreach ($process in @($running)) {
    $running += @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($process.Id)" |
        ForEach-Object { Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue })
}
if ($running) {
    $running | Stop-Process -Force -Confirm:$false -ErrorAction SilentlyContinue
    # Each one: Wait-Process over several returned while vMix still ran.
    foreach ($process in $running) { try { [void] $process.WaitForExit(30000) } catch { } }
}

# Each backup, found where vmix-files.ps1's files are, so that a file vMix
# removed while it ran comes back too.
$suffix = '.interposer-backup'
$backups = @(
    Get-Item -LiteralPath (Join-Path $env:APPDATA "last.vmix$suffix") -ErrorAction SilentlyContinue
    Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA "StudioCoast_Pty_Ltd\vMix64.exe_Url_*\*\user.config$suffix") -ErrorAction SilentlyContinue
    Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA "vMix\Replay\*\*$suffix") -File -ErrorAction SilentlyContinue
)
foreach ($backup in $backups) {
    $file = $backup.FullName.Substring(0, $backup.FullName.Length - $suffix.Length)
    Move-Item -LiteralPath $backup.FullName -Destination $file -Force
    Write-Verbose "put back $file"
}

function Wait-DesktopGone {
    $deadline = (Get-Date).AddSeconds(10)
    while ([HiddenDesktop]::Exists($Desktop) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250 }
    -not [HiddenDesktop]::Exists($Desktop)
}
if (-not (Wait-DesktopGone)) {
    $left = [HiddenDesktop]::Windows($Desktop) | ForEach-Object { [int]($_ -split "`t")[0] } | Sort-Object -Unique
    foreach ($process in $left) {
        Write-Warning "stopping $((Get-Process -Id $process -ErrorAction SilentlyContinue).Name) ($process), left on WinSta0\$Desktop"
        Stop-Process -Id $process -Force -Confirm:$false -ErrorAction SilentlyContinue
    }
    if (-not (Wait-DesktopGone)) {
        throw "WinSta0\$Desktop is still there, held by a process with no visible window. Its windows: $([HiddenDesktop]::Windows($Desktop) -join '; ')"
    }
}
