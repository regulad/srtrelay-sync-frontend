# screenshots.ps1's screenshots, as the sandbox's signed-in user (Windows
# PowerShell 5.1). Installs the MSI through its pages, as someone installing
# it by hand does, beside install.ps1's stand-in for vMix, then opens setup
# again once the clock passes the check, for the page that repairs or removes
# it, and repairs it. Saves the Clock, vMix, Done and Repair or remove pages
# as PNGs in C:\out, with the MSI's logs. Modeled on ChronoTV's
# (test/sandbox/shots.ps1 in regulad/ChronoTV).
param(
    # The MSI's file name, in C:\msi.
    [Parameter(Mandatory)] [string] $Msi
)

. C:\kit\guest.ps1
Start-Transcript -Path "$out\shots.txt" | Out-Null

$package = "C:\msi\$Msi"
# The checkboxes' texts (installer/src/ui.rs).
$keep = "Keep this computer's clock accurate"

try {
    $env:DO_NOT_TRACK = '1'
    # A dialog starts with keyboard cues where the last input was the
    # keyboard's: ChronoTV's pages did until the pointer had moved.
    [Win]::SetCursorPos(0, 0) | Out-Null
    Install-FakeVMix

    # As Windows ships, the clock fails the check, so its checkbox is ticked,
    # and can be unticked. vMix is installed, so its two are ticked too.
    $setup = Start-Setup $package 'msi-install.log'
    foreach ($title in 'License', 'Privacy') { Push-Button (Wait-Page $setup $title) 'Next' }
    $clock = Wait-Page $setup 'Clock'
    Assert-Box $clock $keep $true
    Save-Window $clock 'installer-clock'
    Push-Button $clock 'Next'
    $vmix = Wait-Page $setup 'vMix'
    foreach ($label in 'Open srtrelay-sync-frontend when vMix starts', 'Close it when vMix closes') { Assert-Box $vmix $label $true }
    if ($null -eq (Find-Control $vmix "vMix is installed: $VMixExe")) { throw "the vMix page doesn't say where vMix is" }
    Save-Window $vmix 'installer-vmix'
    Push-Button $vmix 'Install'
    $done = Wait-Page $setup 'Done' 600
    if ($null -eq (Find-Control $done 'srtrelay-sync-frontend is installed.*')) { throw "the Done page doesn't say it's installed" }
    Assert-Box $done 'Open srtrelay-sync-frontend' $true
    Save-Window $done 'installer-done'
    # Unticked before Finish, as BM_CLICK unticks it, so that nothing of the
    # frontend's is on the screen when setup opens again.
    [Win]::SendMessage((Find-Control $done 'Open srtrelay-sync-frontend'), 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    Start-Sleep -Milliseconds 500
    Assert-Box $done 'Open srtrelay-sync-frontend' $false
    Complete-Setup $setup $done
    'installed'

    if (-not (Wait-Clock)) { throw 'the clock never passed the check' }

    # Opened again, once the clock passes: the clock's checkbox is grayed out,
    # ticked, over the note that the settings are sufficient, and vMix's two
    # are ticked, as the install left them.
    $setup = Start-Setup $package 'msi-maintenance.log'
    $page = Wait-Page $setup 'Repair or remove'
    Assert-Box $page $keep $true $true
    if ($null -eq (Find-Control $page 'The settings on this host are sufficient*')) { throw "the page doesn't say the clock's settings are sufficient" }
    foreach ($label in 'Open with vMix', 'Close with vMix') { Assert-Box $page $label $true }
    foreach ($label in 'Reset time settings (not recommended)', 'Disable auditing (not recommended)') { Assert-Box $page $label $false }
    Save-Window $page 'installer-maintenance'
    Push-Button $page 'Repair'
    $done = Wait-Page $setup 'Done' 600
    if ($null -eq (Find-Control $done 'srtrelay-sync-frontend is repaired.')) { throw "the Done page doesn't say it's repaired" }
    Complete-Setup $setup $done
    'repaired'
    'screenshots finished'
} catch {
    "FAILED: $_"
    try { Save-Screen 'screen-failed' } catch {}
} finally {
    Stop-Transcript | Out-Null
    New-Item -ItemType File -Force "$out\shots.done" | Out-Null
}
