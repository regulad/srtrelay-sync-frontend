<#
.SYNOPSIS
Stops the vMix that start-vmix.ps1 started, puts back the user's files, and
checks that nothing is left on its desktop.

.DESCRIPTION
Stops vMix and every process it started, waits for them to exit, then moves
each .interposer-backup that start-vmix.ps1 made back over the file vMix
wrote (see start-vmix.ps1 for which, and why).

Then it checks that vMix's desktop is gone, which it is once nothing runs on
it. If anything still has a window there, it stops that process too. It
fails, naming what's left, if the desktop outlives that, so that nothing
keeps running where nobody can see it.

.EXAMPLE
./test/measure/stop-vmix.ps1
#>
[CmdletBinding()]
param(
    # The desktop start-vmix.ps1 used.
    [string] $Desktop = 'interposer-measure'
)
$ErrorActionPreference = 'Stop'

# A helper of ui/invoke-helper.ps1's still running on the desktop: it has
# no window, so the check below for windows left there wouldn't find it.
$helpers = Join-Path $PSScriptRoot 'ui'
Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe'" |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine.Contains($helpers) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -Confirm:$false -ErrorAction SilentlyContinue }

# vMix's own processes, then any they started, such as its capture helpers.
$running = @(Get-Process -Name vMix64, vMix -ErrorAction SilentlyContinue)
foreach ($process in @($running)) {
    $running += @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($process.Id)" |
        ForEach-Object { Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue })
}
if ($running) {
    $running | Stop-Process -Force -Confirm:$false -ErrorAction SilentlyContinue
    # Each one: Wait-Process over several returned while vMix still ran.
    foreach ($process in $running) { try { [void] $process.WaitForExit(30000) } catch { } }
}

. (Join-Path $PSScriptRoot 'vmix-files.ps1')
foreach ($file in Get-VMixUserFile) {
    $backup = "$file.interposer-backup"
    if (Test-Path -LiteralPath $backup) {
        Move-Item -LiteralPath $backup -Destination $file -Force
        Write-Verbose "put back $file"
    }
}

. (Join-Path $PSScriptRoot 'hidden-desktop.ps1')
function Wait-DesktopGone {
    $deadline = (Get-Date).AddSeconds(10)
    while ([HiddenDesktop]::Exists($Desktop) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250 }
    -not [HiddenDesktop]::Exists($Desktop)
}
if (-not (Wait-DesktopGone)) {
    $left = [HiddenDesktop]::Windows($Desktop) | ForEach-Object { [int]($_ -split "`t")[0] } | Sort-Object -Unique
    foreach ($id in $left) {
        Write-Warning "stopping $((Get-Process -Id $id -ErrorAction SilentlyContinue).Name) ($id), left on WinSta0\$Desktop"
        Stop-Process -Id $id -Force -Confirm:$false -ErrorAction SilentlyContinue
    }
    if (-not (Wait-DesktopGone)) {
        throw "WinSta0\$Desktop is still there, held by a process with no visible window. Its windows: $([HiddenDesktop]::Windows($Desktop) -join '; ')"
    }
}
