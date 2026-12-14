<#
.SYNOPSIS
Tests the MSI in a fresh Windows Sandbox: installed through its pages,
repaired, removed and upgraded, with the frontend running.

.DESCRIPTION
In the sandbox:

1. setup.ps1, as SYSTEM, turns Smart App Control off and sets DO_NOT_TRACK,
   so that an MSI built with a DSN reports nothing.
2. install.ps1, as the sandbox's user, makes a stand-in for vMix (ping, as
   vMix64.exe, with vMix's uninstall entry), installs the MSI through its
   pages, whose Done page opens the frontend, checks the tasks that open and
   close it with vMix, and waits for the clock to pass the check. Then, with
   the frontend running each time, it repairs the MSI and removes it, and
   the frontend has to quit first, for a run that needs no restart. Between
   them, the stand-in's start has to open the frontend and its exit close
   it, and silent repairs untick a task and keep it unticked; the removal
   disables the auditing the tasks took. With -From, an older MSI, it
   installs that one first, with its frontend running, so that the pages
   upgrade it, and checks that the older one then refuses to install over
   it.

It runs out of sight: it starts itself again on a desktop that nothing
shows, where Windows Sandbox's window opens too (host.ps1), and stops what
it started there however it ends. If it's ended before it can, stop.ps1
does. It refuses to start while Windows Sandbox runs.

It exits 1 unless every step passes, and leaves what the sandbox kept (the
scripts' transcripts, the MSI's logs, a screenshot where a step failed) in a
temporary folder, whose path it prints.

It needs Windows Sandbox, with its `wsb` command (Windows 11 24H2 or later),
cargo, which builds the clock probe, and the MSI, from
`cargo run -p srtrelay-sync-frontend-msi`, unless -Msi names another.

.EXAMPLE
pwsh test/sandbox/run.ps1

.EXAMPLE
pwsh test/sandbox/run.ps1 -From E:\older\srtrelay-sync-frontend-2026.12.12-x64.msi
#>
param(
    # The MSI. The newest in target\msi otherwise.
    [string] $Msi,
    # An older MSI, to upgrade from.
    [string] $From
)

. (Join-Path $PSScriptRoot 'host.ps1')
Enter-HiddenDesktop $PSCommandPath $PSBoundParameters

if (-not $Msi) {
    $Msi = (Get-ChildItem (Join-Path $repo 'target\msi') -Filter 'srtrelay-sync-frontend-*-x64.msi' -ErrorAction Ignore |
        Sort-Object LastWriteTime | Select-Object -Last 1).FullName
}
if (-not $Msi -or -not (Test-Path $Msi)) { throw 'No MSI: build it, or name one with -Msi.' }
$Msi = (Resolve-Path $Msi).Path
if ($From) { $From = (Resolve-Path $From).Path }
Get-Command wsb -CommandType Application | Out-Null
$probe = 'srtrelay-sync-frontend-timesync-probe'
# With the C runtime linked in, as the custom actions are: Windows Sandbox has
# no Visual C++ runtime. For the target named, so that it's built apart from
# the workspace's own builds, whose flags this replaces.
$env:CARGO_ENCODED_RUSTFLAGS = '-Ctarget-feature=+crt-static'
try {
    cargo build --locked --manifest-path (Join-Path $repo 'Cargo.toml') --package srtrelay-sync-frontend-timesync --example $probe --target x86_64-pc-windows-msvc | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'The clock probe failed to build.' }
} finally {
    Remove-Item Env:CARGO_ENCODED_RUSTFLAGS
}

$work = [IO.Directory]::CreateTempSubdirectory('srtrelay-sync-frontend-sandbox-').FullName
"MSI: $Msi"
if ($From) { "upgrading from: $From" }
"kept in: $work"

$map = [Collections.Generic.List[object]]::new()
$map.Add(@($PSScriptRoot, 'C:\kit', 'true'))
$map.Add(@((Split-Path $Msi), 'C:\msi', 'true'))
if ($From) { $map.Add(@((Split-Path $From), 'C:\from', 'true')) }
$map.Add(@((Join-Path $repo 'target\x86_64-pc-windows-msvc\debug\examples'), 'C:\probe', 'true'))
$map.Add(@($work, 'C:\out', 'false'))
$folders = ($map | ForEach-Object {
        "<MappedFolder><HostFolder>$([Security.SecurityElement]::Escape($_[0]))</HostFolder><SandboxFolder>$($_[1])</SandboxFolder><ReadOnly>$($_[2])</ReadOnly></MappedFolder>"
    }) -join ''
# Networking, for Windows Time to sync.
$xml = "<Configuration><Networking>Enable</Networking><MemoryInMB>4096</MemoryInMB><MappedFolders>$folders</MappedFolders></Configuration>"

# Runs a script of this folder's in the sandbox, as $As, and waits up to
# $Minutes for it to finish. Returns whether it passed, by its transcript.
function Invoke-Guest([string] $id, [string] $As, [string] $Name, [string] $Arguments, [int] $Minutes) {
    wsb exec --id $id -r $As -c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\kit\$Name.ps1 $Arguments" | Out-Null
    if (-not (Wait-File "$work\$Name.done" $Minutes)) { throw "$Name.ps1 never finished." }
    Get-Content "$work\$Name.txt" | Where-Object { $_ -notmatch '^(\*{10,}|Windows PowerShell transcript|Start time|End time|Username|RunAs User|Configuration Name|Machine|Host Application|Process ID|PS(Version|Edition|CompatibleVersions|RemotingProtocolVersion)|BuildVersion|CLRVersion|WSManStackVersion|SerializationVersion|Transcript started)' } | Out-Host
    -not (Select-String -Path "$work\$Name.txt" -Pattern '^FAILED' -Quiet)
}

$passed = $false
$id = (wsb start --config $xml --raw | ConvertFrom-Json).Id
# For whatever stops this run, if this script can't (Stop-HiddenRun).
Add-Content $record $id
try {
    if (-not (Invoke-Guest $id System 'setup' '' 5)) { throw 'Setup failed.' }
    # What runs as the sandbox's user needs a desktop session.
    Connect-Sandbox $id
    $arguments = "-Msi $(Split-Path $Msi -Leaf)$($From ? " -From $(Split-Path $From -Leaf)" : '')"
    $passed = Invoke-Guest $id ExistingLogin 'install' $arguments 30
} finally {
    Stop-Sandbox $id
}
''
"kept in: $work"
if (-not $passed) { 'FAIL'; exit 1 }
'PASS'
