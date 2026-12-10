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

# Sets settings in a vMix user.config, by name, as vMix writes them, adding
# any it doesn't hold: the file holds only settings vMix has saved, and vMix
# takes its defaults for the rest (vMix 30.0.0.38 started with 76, and wrote
# them all, over 200, when its Settings window's OK was pressed, 2026-12-10).
# start-vmix.ps1 calls it after backing the file up.
function Set-VMixUserSetting([string] $Path, [hashtable] $Setting) {
    $config = [xml]::new(); $config.PreserveWhitespace = $true; $config.Load($Path)
    $section = $config.SelectSingleNode('/configuration/userSettings/vMix.My.MySettings')
    if (-not $section) { throw "$Path holds no vMix.My.MySettings" }
    foreach ($name in $Setting.Keys) {
        $node = $section.SelectSingleNode("setting[@name='$name']")
        if (-not $node) {
            $node = $section.AppendChild($config.CreateElement('setting'))
            $node.SetAttribute('name', $name); $node.SetAttribute('serializeAs', 'String')
            [void] $node.AppendChild($config.CreateElement('value'))
        }
        $node['value'].InnerText = [string] $Setting[$name]
    }
    # UTF-8 without a byte order mark, as vMix writes it.
    $writer = [IO.StreamWriter]::new($Path, $false, [Text.UTF8Encoding]::new($false))
    try { $config.Save($writer) } finally { $writer.Dispose() }
}
