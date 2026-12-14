# run.ps1's and screenshots.ps1's setup, as SYSTEM in Windows Sandbox
# (Windows PowerShell 5.1).
# Turns Smart App Control off, which blocks a build that isn't signed, and
# sets DO_NOT_TRACK, so that an MSI built with a DSN reports nothing.

$ErrorActionPreference = 'Stop'
$out = 'C:\out'
Start-Transcript -Path "$out\setup.txt" | Out-Null
try {
    # VerifiedAndReputablePolicyState 0, then a policy refresh.
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -Name VerifiedAndReputablePolicyState -Value 0 -Type DWord
    & CiTool.exe -r | Out-Null
    "CiTool exit $LASTEXITCODE"

    # For the custom actions, in Windows Installer's service's environment,
    # which it reads as it starts, and in the machine's, for whatever else
    # runs.
    Stop-Service msiserver
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\msiserver' -Name Environment -Value @('DO_NOT_TRACK=1') -Type MultiString
    [Environment]::SetEnvironmentVariable('DO_NOT_TRACK', '1', 'Machine')
    'setup finished'
} catch {
    "FAILED: $_"
} finally {
    Stop-Transcript | Out-Null
    New-Item -ItemType File -Force "$out\setup.done" | Out-Null
}
