<#
.SYNOPSIS
Installs, or uninstalls, the media source of the interposer's virtual cameras.

.DESCRIPTION
Windows' camera service (LocalService, in session 0) loads the cameras'
media source, interposer_vcam_source.dll (test/measure/vcam-source), as a COM
class under HKEY_LOCAL_MACHINE, from a folder LocalService can read: so its
install takes Administrator rights (win-vcam-rs's AGENTS.md, "Installing an
app's source"). This script builds the DLL, then runs itself again elevated,
behind one UAC prompt, which copies the DLL to %ProgramData%\Interposer,
grants LocalService (S-1-5-19) read and execute on it, and registers it with
regsvr32. The elevated run writes its progress to a file, which this one
prints. Ported from Koala's tools/vcam.ps1.

Windows' camera services (FrameServer and FrameServerMonitor) are stopped
only where they hold the installed copy, which a call's camera would lose;
Windows starts them again when an app next wants a camera.

.EXAMPLE
./test/measure/vcam.ps1
./test/measure/vcam.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch] $Uninstall,
    # The DLL to install, rather than the one this builds.
    [string] $Dll,
    # Where the elevated run writes its progress; given only to that run.
    [string] $Log
)
$ErrorActionPreference = 'Stop'
$folder = Join-Path $env:ProgramData 'Interposer'
$installed = Join-Path $folder 'interposer_vcam_source.dll'

$principal = [Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if (-not $Uninstall -and -not $Dll) {
        Push-Location -LiteralPath (Join-Path $PSScriptRoot '..\..')
        try {
            & cargo build --release --quiet -p vcam-source
            if ($LASTEXITCODE -ne 0) { throw "cargo couldn't build vcam-source ($LASTEXITCODE)" }
            $Dll = (Resolve-Path 'target\release\interposer_vcam_source.dll').Path
        } finally {
            Pop-Location
        }
    }
    $progress = New-TemporaryFile
    try {
        $arguments = @('-NoProfile', '-NonInteractive', '-File', "`"$PSCommandPath`"", '-Log', "`"$progress`"")
        $arguments += if ($Uninstall) { '-Uninstall' } else { @('-Dll', "`"$Dll`"") }
        # The one UAC prompt. A declined prompt throws here.
        $run = Start-Process pwsh -Verb RunAs -WindowStyle Hidden -ArgumentList $arguments -Wait -PassThru
        Get-Content -LiteralPath $progress
        if ($run.ExitCode -ne 0) { throw "the elevated run failed ($($run.ExitCode)); its progress is above" }
    } finally {
        Remove-Item -LiteralPath $progress -ErrorAction SilentlyContinue
    }
    return
}

function Write-Step([string] $Text) {
    if ($Log) { Add-Content -LiteralPath $Log -Value $Text } else { $Text }
}

# Copies or deletes the installed DLL; where the camera services hold it,
# stops them, and does it again.
function Invoke-Released([scriptblock] $Action) {
    try {
        & $Action
    } catch {
        # A .NET method's exception may come wrapped.
        $cause = $_.Exception
        while ($cause.InnerException) { $cause = $cause.InnerException }
        if ($cause -isnot [IO.IOException] -and $cause -isnot [UnauthorizedAccessException]) { throw }
        Write-Step "$installed is in use ($($cause.Message)): stopping FrameServer and FrameServerMonitor"
        Stop-Service FrameServer, FrameServerMonitor -Force
        & $Action
    }
}

function Invoke-Regsvr32([string[]] $Arguments) {
    $run = Start-Process regsvr32.exe -ArgumentList $Arguments -Wait -PassThru -NoNewWindow
    if ($run.ExitCode -ne 0) { throw "regsvr32 $Arguments exited with $($run.ExitCode)" }
}

try {
    if ($Uninstall) {
        if (Test-Path -LiteralPath $installed) {
            Invoke-Regsvr32 @('/s', '/u', "`"$installed`"")
            Write-Step "unregistered $installed"
            Invoke-Released { [IO.File]::Delete($installed) }
            Write-Step "deleted $installed"
        } else {
            Write-Step "nothing to uninstall: no $installed"
        }
        exit 0
    }
    if (-not (Test-Path -LiteralPath $Dll)) { throw "no $Dll" }
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    Invoke-Released { [IO.File]::Copy($Dll, $installed, $true) }
    Write-Step "copied $Dll to $installed"
    # LocalService reads and runs it, whatever the folder allows.
    $acl = Get-Acl -LiteralPath $installed
    $service = [Security.Principal.SecurityIdentifier] 'S-1-5-19'
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($service, 'ReadAndExecute', 'Allow'))
    Set-Acl -LiteralPath $installed -AclObject $acl
    Write-Step 'granted LocalService (S-1-5-19) read and execute'
    Invoke-Regsvr32 @('/s', "`"$installed`"")
    Write-Step "registered $installed"
    exit 0
} catch {
    Write-Step "failed: $($_.Exception.Message)"
    exit 1
}
