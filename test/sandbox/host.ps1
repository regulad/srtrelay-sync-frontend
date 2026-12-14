# What run.ps1, screenshots.ps1 and stop.ps1 share on the host, in
# PowerShell 7: dot-sourced by each, after its parameters. Adapted from
# ChronoTV's
# (test/sandbox/host.ps1 in regulad/ChronoTV), which found what it says about
# Windows Sandbox.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $repo 'test\measure\hidden-desktop.ps1')

# The desktop a run is on, which nothing shows.
$desktop = 'srtrelay-sync-frontend-sandbox'
# Windows Sandbox's programs: its server, and the window of a sandbox.
$sandboxServer = 'WindowsSandboxServer'
$sandboxWindow = 'WindowsSandboxRemoteSession'
# A run's record, while it lasts: when it started, then the ID of each sandbox
# it started, a line each. Whatever stops a run's leftovers stops only these.
$record = Join-Path $repo 'target\sandbox-run.txt'

# One word of a command line, as CommandLineToArgvW reads it back.
function Format-Word([string] $word) {
    '"' + ($word -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

# The IDs of the sandboxes that Windows Sandbox's server runs.
function Get-Sandboxes {
    @((wsb list --raw | ConvertFrom-Json).WindowsSandboxEnvironments | ForEach-Object Id)
}

# The programs of the sandboxes' windows, for the IDs given: `wsb connect`
# starts each with its sandbox's ID.
function Get-SandboxWindows([string[]] $ids) {
    Get-CimInstance Win32_Process -Filter "Name = '$sandboxWindow.exe'" | Where-Object {
        $line = $_.CommandLine
        $ids | Where-Object { $line -like "*$_*" }
    }
}

function Close-SandboxWindow([string] $id) {
    Get-SandboxWindows $id | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction Ignore }
}

# Stops a sandbox, through its server, and closes its window, whose program
# stays when its sandbox stops.
function Stop-Sandbox([string] $id) {
    wsb stop --id $id | Out-Null
    Close-SandboxWindow $id
}

# Opens a sandbox's window, which gives its user the desktop session that
# what runs as them needs, and waits for them to be signed in. The window
# opens on this desktop, where nothing shows it (Enter-HiddenDesktop); should
# Windows Sandbox open it on the desktop the screen shows instead, it's closed
# there, and this throws. A window may never sign its user in, so one that
# hasn't after a minute is closed, and another opened, three times at most.
function Connect-Sandbox([string] $id) {
    foreach ($attempt in 1..3) {
        Start-Process wsb -ArgumentList 'connect', '--id', $id -WindowStyle Hidden
        $sw = [Diagnostics.Stopwatch]::StartNew()
        do {
            Start-Sleep -Milliseconds 250
            $windows = @(Get-SandboxWindows $id | ForEach-Object { "$($_.ProcessId)`t" })
            $on = @{}
            foreach ($name in 'Default', $desktop) {
                $on[$name] = [HiddenDesktop]::Windows($name) | Where-Object { $line = $_; $windows | Where-Object { $line.StartsWith($_) } }
            }
            if ($on['Default']) {
                Close-SandboxWindow $id
                throw 'Windows Sandbox opened its window on the desktop the screen shows, where it was closed.'
            }
        } until ($on[$desktop] -or $sw.Elapsed.TotalSeconds -gt 30)

        $sw.Restart()
        do {
            Start-Sleep -Seconds 5
            wsb exec --id $id -r ExistingLogin -c 'cmd.exe /c exit 0' *> $null
        } until ($LASTEXITCODE -eq 0 -or $sw.Elapsed.TotalSeconds -gt 60)
        if ($LASTEXITCODE -eq 0) { return }
        $left = [HiddenDesktop]::Windows($desktop) -join '; '
        "Window $attempt of the sandbox didn't sign its user in. This desktop's windows: $left" | Out-Host
        Close-SandboxWindow $id
    }
    throw "The sandbox's user never signed in."
}

# Stops what a run started and left: its sandboxes, their windows, and
# Windows Sandbox's server, then checks that its desktop is gone, which says
# that nothing is left on it, as a list of processes can't. A run ends with
# this, and stop.ps1 is this, for a run that was ended before it could.
#
# The sandboxes go first, through the server (`wsb stop`), which is the only
# thing that can stop one: a server ended while a sandbox runs leaves the
# sandbox's virtual machine running, which no later server lists, and only an
# administrator can end. So the server is ended only once it runs nothing,
# and stays if it runs a sandbox that no run recorded: someone else's.
function Stop-HiddenRun {
    if (-not (Test-Path $record) -and -not [HiddenDesktop]::Exists($desktop)) { return }
    $lines = @(if (Test-Path $record) { Get-Content $record | Where-Object { $_ } })
    $ids = @($lines | Select-Object -Skip 1)
    if (Get-Process -Name $sandboxServer -ErrorAction Ignore) {
        $running = Get-Sandboxes
        foreach ($id in $ids | Where-Object { $_ -in $running }) { Stop-Sandbox $id }
        $others = Get-Sandboxes
        if ($others) {
            throw "Windows Sandbox's server runs what no run recorded ($($others -join ', ')), so it stays, and WinSta0\$desktop may with it."
        }
        Get-Process -Name $sandboxServer -ErrorAction Ignore | Stop-Process -Force
    } elseif ($lines) {
        $orphans = Get-CimInstance Win32_Process -Filter "Name = 'vmmemWindowsSandbox'" |
            Where-Object CreationDate -GT ([datetime] $lines[0])
        if ($orphans) {
            "A sandbox's virtual machine outlived its server ($(($orphans | ForEach-Object { "vmmemWindowsSandbox $($_.ProcessId)" }) -join ', ')): only an administrator's ``hcsdiag kill`` ends it."
        }
    }
    if ($ids) { Get-SandboxWindows $ids | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction Ignore } }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ([HiddenDesktop]::Exists($desktop) -and $sw.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 250 }
    if ([HiddenDesktop]::Exists($desktop)) {
        throw "WinSta0\$desktop is still there. Its windows: $([HiddenDesktop]::Windows($desktop) -join '; ')"
    }
    Remove-Item -Force $record -ErrorAction Ignore
}

# Runs the calling script again, with the parameters it was given, on a
# desktop that nothing shows, and exits with its exit code; there, it returns,
# and the script carries on. So Windows Sandbox's window, which `wsb connect`
# opens and the sandbox's user needs for a session, never covers the screen:
# `wsb` starts that window's program, and the first `wsb` command the
# sandbox's server, on the desktop of the process that starts them.
#
# It refuses to start over what an earlier run left, and while Windows
# Sandbox runs: afterward, it couldn't tell that server from its own.
# Whichever way the run ends, Stop-HiddenRun stops what it left.
function Enter-HiddenDesktop([string] $Script, [Collections.IDictionary] $Bound) {
    if ([HiddenDesktop]::Current() -eq $desktop) { return }
    if ([HiddenDesktop]::Exists($desktop) -or (Test-Path $record)) {
        throw "An earlier run left something behind (WinSta0\$desktop, or $record). Stop it: pwsh test/sandbox/stop.ps1"
    }
    $running = Get-Process -Name $sandboxServer, $sandboxWindow -ErrorAction Ignore
    if ($running) {
        throw "Windows Sandbox is running ($(($running | ForEach-Object { "$($_.Name) $($_.Id)" }) -join ', ')). Close it first; its server stays a few minutes after its last sandbox."
    }

    $pwsh = (Get-Process -Id $PID).Path
    $words = @((Format-Word $pwsh), '-NoProfile', '-File', (Format-Word $Script))
    foreach ($entry in $Bound.GetEnumerator()) {
        if ($entry.Value -is [switch]) {
            if ($entry.Value) { $words += "-$($entry.Key)" }
        } else {
            $words += "-$($entry.Key)", (Format-Word "$($entry.Value)")
        }
    }

    New-Item -ItemType File -Force $record | Out-Null
    Set-Content $record (Get-Date -Format o)
    $run = $null
    $code = 1
    try {
        $run = [HiddenDesktop]::Run($desktop, $pwsh, ($words -join ' '), (Get-Location).Path)
        while (-not $run.Wait(250)) {}
        $code = $run.ExitCode
    } finally {
        if ($run) { $run.Dispose() }
        Stop-HiddenRun
    }
    exit $code
}

function Wait-File([string] $path, [int] $minutes) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path $path) -and $sw.Elapsed.TotalMinutes -lt $minutes) { Start-Sleep -Seconds 5 }
    Test-Path $path
}

# The MSI a run installs: $Msi, or the newest in target\msi. Its name has to
# be the builder's, from which install.ps1 reads its version.
function Resolve-Msi([string] $Msi) {
    if (-not $Msi) {
        $Msi = (Get-ChildItem (Join-Path $repo 'target\msi') -Filter 'srtrelay-sync-frontend-*-x64.msi' -ErrorAction Ignore |
            Sort-Object LastWriteTime | Select-Object -Last 1).FullName
    }
    if (-not $Msi -or -not (Test-Path $Msi)) { throw 'No MSI: build it, or name one with -Msi.' }
    (Resolve-Path $Msi).Path
}

# Builds the clock probe, which Wait-Clock runs in the sandbox, with the C
# runtime linked in, as the custom actions are: Windows Sandbox has no Visual
# C++ runtime. For the target named, so that it's built apart from the
# workspace's own builds, whose flags this replaces.
function Build-Probe {
    $env:CARGO_ENCODED_RUSTFLAGS = '-Ctarget-feature=+crt-static'
    try {
        cargo build --locked --manifest-path (Join-Path $repo 'Cargo.toml') --package srtrelay-sync-frontend-timesync --example srtrelay-sync-frontend-timesync-probe --target x86_64-pc-windows-msvc | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'The clock probe failed to build.' }
    } finally {
        Remove-Item Env:CARGO_ENCODED_RUSTFLAGS
    }
}

# Starts a sandbox, with networking, for Windows Time to sync, and this
# folder as C:\kit, $Msi's as C:\msi, $From's as C:\from, the clock probe's
# as C:\probe, and $Work as C:\out, which the sandbox writes. Records its ID,
# for whatever stops this run (Stop-HiddenRun), and returns it.
function Start-KitSandbox([string] $Work, [string] $Msi, [string] $From) {
    Get-Command wsb -CommandType Application | Out-Null
    $map = [Collections.Generic.List[object]]::new()
    $map.Add(@($PSScriptRoot, 'C:\kit', 'true'))
    $map.Add(@((Split-Path $Msi), 'C:\msi', 'true'))
    if ($From) { $map.Add(@((Split-Path $From), 'C:\from', 'true')) }
    $map.Add(@((Join-Path $repo 'target\x86_64-pc-windows-msvc\debug\examples'), 'C:\probe', 'true'))
    $map.Add(@($Work, 'C:\out', 'false'))
    $folders = ($map | ForEach-Object {
            "<MappedFolder><HostFolder>$([Security.SecurityElement]::Escape($_[0]))</HostFolder><SandboxFolder>$($_[1])</SandboxFolder><ReadOnly>$($_[2])</ReadOnly></MappedFolder>"
        }) -join ''
    $xml = "<Configuration><Networking>Enable</Networking><MemoryInMB>4096</MemoryInMB><MappedFolders>$folders</MappedFolders></Configuration>"
    $id = (wsb start --config $xml --raw | ConvertFrom-Json).Id
    Add-Content $record $id
    $id
}

# Runs a script of this folder's in sandbox $Id, as $As, and waits up to
# $Minutes for it to finish, printing its transcript from $Work. Returns
# whether it passed, by its transcript.
function Invoke-Guest([string] $Id, [string] $Work, [string] $As, [string] $Name, [string] $Arguments, [int] $Minutes) {
    wsb exec --id $Id -r $As -c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\kit\$Name.ps1 $Arguments" | Out-Null
    if (-not (Wait-File "$Work\$Name.done" $Minutes)) { throw "$Name.ps1 never finished." }
    Get-Content "$Work\$Name.txt" | Where-Object { $_ -notmatch '^(\*{10,}|Windows PowerShell transcript|Start time|End time|Username|RunAs User|Configuration Name|Machine|Host Application|Process ID|PS(Version|Edition|CompatibleVersions|RemotingProtocolVersion)|BuildVersion|CLRVersion|WSManStackVersion|SerializationVersion|Transcript started)' } | Out-Host
    -not (Select-String -Path "$Work\$Name.txt" -Pattern '^FAILED' -Quiet)
}
