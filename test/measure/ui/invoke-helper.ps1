<#
.SYNOPSIS
Runs a helper script on vMix's hidden desktop, where it can reach vMix's windows.

.DESCRIPTION
Starts -Script in PowerShell, with no console window, on the desktop that
start-vmix.ps1 made (it never makes one), and waits for it. It holds the
desktop open while the helper runs. However this ends, at the helper's exit,
at -TimeoutSeconds, at an error or at an interruption, it stops the helper if
it still runs and closes the desktop's handle, so that nothing is left on a
desktop nobody sees. It fails if the helper exits with anything but 0,
naming the error the helper logged.

The helper gets -Log, the file it logs to, and each of -Arguments as a
parameter.

.EXAMPLE
./test/measure/ui/invoke-helper.ps1 -Script ./test/measure/ui/add-replay.ps1 -Log E:\run\ui.log -Arguments @{ SessionFolder = 'E:\run\session' }
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Script,
    [Parameter(Mandatory)] [string] $Log,
    [hashtable] $Arguments = @{},
    [string] $Desktop = 'interposer-measure',
    [int] $TimeoutSeconds = 90
)
$ErrorActionPreference = 'Stop'
$Script = (Resolve-Path -LiteralPath $Script).ProviderPath
. (Join-Path $PSScriptRoot '..\hidden-desktop.ps1')

$pwsh = (Get-Process -Id $PID).Path
$commandLine = "`"$pwsh`" -NoProfile -File `"$Script`" -Log `"$Log`""
foreach ($key in $Arguments.Keys) { $commandLine += " -$key `"$($Arguments[$key])`"" }

$handle = [HiddenDesktop]::Open($Desktop)
$helper = $null
try {
    $id = [HiddenDesktop]::StartConsoleless($Desktop, $pwsh, $commandLine, (Split-Path -LiteralPath $Script))
    $helper = Get-Process -Id $id
    # A handle, so that its exit code stays readable after it exits.
    [void] $helper.Handle
    # In short waits, so that an interruption reaches finally at once.
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while (-not $helper.WaitForExit(250)) {
        if ((Get-Date) -gt $deadline) { throw "$(Split-Path -Leaf $Script) didn't finish within $TimeoutSeconds s" }
    }
    if ($helper.ExitCode -ne 0) {
        $logged = Get-Content -LiteralPath $Log -ErrorAction SilentlyContinue | Where-Object { $_ -match ' error: ' } | Select-Object -Last 1
        throw "$(Split-Path -Leaf $Script) failed ($($helper.ExitCode)): $logged"
    }
} finally {
    if ($helper -and -not $helper.HasExited) {
        Stop-Process -Id $helper.Id -Force -ErrorAction SilentlyContinue
        $helper.WaitForExit(5000) | Out-Null
    }
    [HiddenDesktop]::Close($handle)
}
