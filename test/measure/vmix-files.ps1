# The files vMix writes in the user's profile while it runs, which
# start-vmix.ps1 backs up and stop-vmix.ps1 puts back: its settings
# (user.config, for the installed version), the preset it reopens
# (%APPDATA%\last.vmix), and the session files of the Replay sessions in its
# own Replay folder. Its Add Input window opens the session it proposes, the
# user's last, and saves the window's camera and quality choices into that
# session's replay2.xml as they're made, even when the window then creates
# the input in another folder (vMix 30.0.0.38, 2026-12-09).
function Get-VMixUserFile {
    Join-Path $env:APPDATA 'last.vmix'
    Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'StudioCoast_Pty_Ltd\vMix64.exe_Url_*\*\user.config') -ErrorAction SilentlyContinue |
        ForEach-Object FullName
    Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'vMix\Replay\*\*') -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'replay*.xml*' -and $_.Name -notlike '*.interposer-backup' } |
        ForEach-Object FullName
}
