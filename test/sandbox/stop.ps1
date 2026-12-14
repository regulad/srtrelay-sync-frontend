<#
.SYNOPSIS
Stops what a run of run.ps1 or screenshots.ps1 left behind, where the run was
ended before it could.

.DESCRIPTION
Stops the sandboxes the run started, their windows and Windows Sandbox's
server, on the desktop that nothing shows. run.ps1 and screenshots.ps1 refuse
to start until they're gone. It stops only what a run recorded as its own (host.ps1), and
fails if anything of a run is still there afterward.

.EXAMPLE
pwsh test/sandbox/stop.ps1
#>

. (Join-Path $PSScriptRoot 'host.ps1')
Stop-HiddenRun
'Nothing of a run is left.'
