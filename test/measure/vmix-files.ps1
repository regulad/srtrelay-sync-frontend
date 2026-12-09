# The files vMix writes in the user's profile while it runs, which
# start-vmix.ps1 backs up and stop-vmix.ps1 puts back: its settings
# (user.config, for the installed version) and the preset it reopens
# (%APPDATA%\last.vmix).
function Get-VMixUserFile {
    Join-Path $env:APPDATA 'last.vmix'
    Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'StudioCoast_Pty_Ltd\vMix64.exe_Url_*\*\user.config') -ErrorAction SilentlyContinue |
        ForEach-Object FullName
}
