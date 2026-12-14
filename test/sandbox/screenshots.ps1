<#
.SYNOPSIS
Takes the installer's screenshots in screenshots/, in a fresh Windows
Sandbox: its Clock, vMix, Done and Repair or remove pages.

.DESCRIPTION
Pages elsewhere use them, such as a post on regulad.net. In the sandbox:

1. setup.ps1, as SYSTEM, sets it up as for run.ps1.
2. shots.ps1, as the sandbox's user, makes install.ps1's stand-in for vMix,
   and installs the MSI through its pages, as someone installing it by hand
   does, saving the Clock page as installer-clock.png, the vMix page as
   installer-vmix.png, and the Done page as installer-done.png.
3. Once the clock passes the check, it opens setup again, saves the page that
   repairs or removes it as installer-maintenance.png, and repairs it.

If every page is as expected, it copies the PNGs into screenshots/, and
prints their paths. Otherwise it exits 1, and copies nothing. The scripts'
transcripts, the MSI's logs and a screenshot where a step failed stay in a
temporary folder, whose path it prints.

It runs out of sight as run.ps1 does, and needs what run.ps1 needs: the pages
are the sandbox's own screen's, which it draws whether or not anything shows
its window. If it's ended before it can stop what it started, stop.ps1 does.

.EXAMPLE
pwsh test/sandbox/screenshots.ps1
#>
param(
    # The MSI. The newest in target\msi otherwise.
    [string] $Msi
)

. (Join-Path $PSScriptRoot 'host.ps1')
Enter-HiddenDesktop $PSCommandPath $PSBoundParameters

$Msi = Resolve-Msi $Msi
Build-Probe
$shots = 'installer-clock', 'installer-vmix', 'installer-done', 'installer-maintenance'

$work = [IO.Directory]::CreateTempSubdirectory('srtrelay-sync-frontend-screenshots-').FullName
"MSI: $Msi"
"kept in: $work"

$passed = $false
$id = Start-KitSandbox $work $Msi
try {
    if (-not (Invoke-Guest $id $work System 'setup' '' 5)) { throw 'Setup failed.' }
    # What runs as the sandbox's user needs a desktop session.
    Connect-Sandbox $id
    $passed = Invoke-Guest $id $work ExistingLogin 'shots' "-Msi $(Split-Path $Msi -Leaf)" 20
} finally {
    Stop-Sandbox $id
}
''
"kept in: $work"
$missing = $shots | Where-Object { -not (Test-Path (Join-Path $work "$_.png")) }
if (-not $passed -or $missing) {
    if ($missing) { "missing: $($missing -join ', ')" }
    'FAIL'
    exit 1
}
$folder = New-Item -ItemType Directory -Force (Join-Path $repo 'screenshots')
$shots | ForEach-Object { Copy-Item (Join-Path $work "$_.png") -Destination $folder -PassThru } | ForEach-Object { $_.FullName }
