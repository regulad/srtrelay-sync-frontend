# beamdump (regulad/beamdump), the speaker that plays nowhere, for vMix's
# Master Output and Headphones (AGENTS.md, "Measuring vMix"). Dot-source it.
#
# Start-Beamdump attaches the speaker, `Speakers (beamdump)`, and puts back
# Windows' default playback devices, which Windows moves to the speaker as it
# appears (beamdump's AGENTS.md): Parker had that done by whoever attaches
# it, not by beamdump (2026-12-10). Stop-Beamdump detaches it, whether
# beamdump stops when asked or has to be killed, and checks the defaults
# again. Everything Start-Beamdump took, it gives back if it fails.

# The default devices, and setting them. Windows documents reading them
# (IMMDeviceEnumerator) but not setting them: IPolicyConfig, which every tool
# that sets them uses, is undocumented. Its class and interface IDs, and the
# order of its methods, are com-policy-config's (sidit77/com-policy-config,
# MIT, src/lib.rs at 55f092d8). Only SetDefaultEndpoint, the eleventh after
# IUnknown's, is called, so the ten before it hold only their places.
#
# Also which devices a process plays to: its audio sessions on each, through
# IAudioSessionManager2, whose interfaces and the order of their methods are
# the Windows SDK's (10.0.26100.0, audiopolicy.h and mmdeviceapi.h). A
# method that isn't called holds only its place, as in IPolicyConfig.
if (-not ('Interposer.DefaultPlayback' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace Interposer {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumerator {}

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int Item(int index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        [PreserveSig] int OpenPropertyStore(int access, out IntPtr store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    }

    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionManager2 {
        void GetAudioSessionControl();
        void GetSimpleAudioVolume();
        [PreserveSig] int GetSessionEnumerator(out IAudioSessionEnumerator sessions);
    }

    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionEnumerator {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int GetSession(int index, [MarshalAs(UnmanagedType.IUnknown)] out object session);
    }

    [ComImport, Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionControl2 {
        [PreserveSig] int GetState(out int state);
        void GetDisplayName();
        void SetDisplayName();
        void GetIconPath();
        void SetIconPath();
        void GetGroupingParam();
        void SetGroupingParam();
        void RegisterAudioSessionNotification();
        void UnregisterAudioSessionNotification();
        void GetSessionIdentifier();
        void GetSessionInstanceIdentifier();
        [PreserveSig] int GetProcessId(out int processId);
    }

    [ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")] class PolicyConfigClient {}

    [ComImport, Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPolicyConfig {
        void GetMixFormat();
        void GetDeviceFormat();
        void ResetDeviceFormat();
        void SetDeviceFormat();
        void GetProcessingPeriod();
        void SetProcessingPeriod();
        void GetShareMode();
        void SetShareMode();
        void GetPropertyValue();
        void SetPropertyValue();
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, int role);
    }

    public static class DefaultPlayback {
        // eRender, and the roles: eConsole 0, eMultimedia 1, eCommunications 2.
        internal const int Render = 0;

        internal static void Check(int hr) { if (hr < 0) Marshal.ThrowExceptionForHR(hr); }

        // The default playback device's ID for a role, or null if there's none.
        public static string Get(int role) {
            var devices = (IMMDeviceEnumerator) new MMDeviceEnumerator();
            IMMDevice device;
            if (devices.GetDefaultAudioEndpoint(Render, role, out device) != 0) return null;
            string id;
            Check(device.GetId(out id));
            return id;
        }

        public static void Set(string id, int role) {
            Check(((IPolicyConfig) new PolicyConfigClient()).SetDefaultEndpoint(id, role));
        }
    }

    public static class PlaybackSessions {
        // Each audio session of the process on an active playback device
        // (DEVICE_STATE_ACTIVE), as "<device ID>\t<AudioSessionState>".
        public static List<string> Of(int processId) {
            var found = new List<string>();
            IMMDeviceCollection devices;
            DefaultPlayback.Check(((IMMDeviceEnumerator) new MMDeviceEnumerator()).EnumAudioEndpoints(DefaultPlayback.Render, 1, out devices));
            int count;
            DefaultPlayback.Check(devices.GetCount(out count));
            for (int i = 0; i < count; i++) {
                IMMDevice device;
                DefaultPlayback.Check(devices.Item(i, out device));
                string id;
                DefaultPlayback.Check(device.GetId(out id));
                var iid = typeof(IAudioSessionManager2).GUID;
                object manager;
                // CLSCTX_INPROC_SERVER.
                DefaultPlayback.Check(device.Activate(ref iid, 1, IntPtr.Zero, out manager));
                IAudioSessionEnumerator sessions;
                DefaultPlayback.Check(((IAudioSessionManager2) manager).GetSessionEnumerator(out sessions));
                int n;
                DefaultPlayback.Check(sessions.GetCount(out n));
                for (int j = 0; j < n; j++) {
                    object control;
                    DefaultPlayback.Check(sessions.GetSession(j, out control));
                    var session = (IAudioSessionControl2) control;
                    int owner, state;
                    // A session of several processes answers with a success
                    // code that isn't S_OK, and no single process.
                    if (session.GetProcessId(out owner) != 0 || owner != processId) continue;
                    DefaultPlayback.Check(session.GetState(out state));
                    found.Add(id + "\t" + state);
                }
            }
            return found;
        }
    }
}
'@
}

$PlaybackRoles = [ordered] @{ Console = 0; Multimedia = 1; Communications = 2 }

# The default playback device of each role, by its ID.
function Get-DefaultPlayback {
    $defaults = [ordered] @{}
    foreach ($role in $PlaybackRoles.Keys) { $defaults[$role] = [Interposer.DefaultPlayback]::Get($PlaybackRoles[$role]) }
    $defaults
}

# A playback device's name, from its ID (`{0.0.0.00000000}.{GUID}`), which
# ends its endpoint's PnP instance ID.
function Get-PlaybackName([string] $Id) {
    if (-not $Id) { return '(none)' }
    $endpoint = Get-PnpDevice -Class AudioEndpoint -ErrorAction SilentlyContinue | Where-Object InstanceId -like "*\$Id"
    if ($endpoint) { $endpoint.FriendlyName } else { $Id }
}

# Puts back each role's default that differs from -Defaults, and says which.
function Restore-DefaultPlayback([System.Collections.IDictionary] $Defaults) {
    $now = Get-DefaultPlayback
    foreach ($role in $PlaybackRoles.Keys) {
        if ($Defaults[$role] -and $now[$role] -ne $Defaults[$role]) {
            [Interposer.DefaultPlayback]::Set($Defaults[$role], $PlaybackRoles[$role])
            "$role $(Get-PlaybackName $now[$role]) -> $(Get-PlaybackName $Defaults[$role])"
        }
    }
}

# The playback devices a process has an audio session on, by name, each with
# the session's state: Inactive, Active (playing) or Expired.
function Get-PlaybackSession([int] $ProcessId) {
    foreach ($session in [Interposer.PlaybackSessions]::Of($ProcessId)) {
        $id, $state = $session -split "`t"
        [pscustomobject] @{ Device = Get-PlaybackName $id; State = @('Inactive', 'Active', 'Expired')[[int] $state] }
    }
}

function Get-BeamdumpSpeaker {
    Get-PnpDevice -Class AudioEndpoint -PresentOnly -ErrorAction SilentlyContinue | Where-Object FriendlyName -like '*(beamdump)'
}

# Fails unless the process plays to beamdump's speaker, -Speaker, within
# -TimeoutSeconds, and to no other device: for vMix, started with
# New-VMixAudioOutputSetting's setting (vmix.psm1), before anything it plays
# is audible. vMix 30.0.0.38 played its master mix, silent or not, from its
# first second, to the device that setting named, and without the setting, to
# Windows' default (2026-12-10).
function Assert-PlaysOnlyToBeamdump([int] $ProcessId, [string] $Speaker, [int] $TimeoutSeconds = 10) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $sessions = @(Get-PlaybackSession $ProcessId | Where-Object State -ne 'Expired')
        $elsewhere = @($sessions | Where-Object Device -ne $Speaker | ForEach-Object Device | Sort-Object -Unique)
        if ($elsewhere) { throw "process $ProcessId plays to $($elsewhere -join ', '), not only to $Speaker" }
        if ($sessions) { return }
        if ((Get-Date) -gt $deadline) { throw "process $ProcessId didn't play to $Speaker within $TimeoutSeconds s" }
        Start-Sleep -Milliseconds 250
    }
}

# beamdump.exe: an installed one, else the clone beside the interposer's,
# built.
function Find-Beamdump {
    $installed = Get-Command beamdump.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($installed) { return $installed.Source }
    $manifest = Join-Path $PSScriptRoot '..\..\..\beamdump\Cargo.toml'
    if (-not (Test-Path -LiteralPath $manifest)) { throw "beamdump isn't installed, nor cloned beside the interposer (regulad/beamdump)" }
    $built = @(& cargo build --release --quiet --manifest-path $manifest --message-format=json-render-diagnostics)
    if ($LASTEXITCODE -ne 0) { throw "cargo couldn't build beamdump ($LASTEXITCODE)" }
    $built | ForEach-Object { ConvertFrom-Json -InputObject $_ } |
        Where-Object { $_.reason -eq 'compiler-artifact' -and $_.executable } | Select-Object -Last 1 -ExpandProperty executable
}

# Attaches the speaker, and returns once it's there and Windows' defaults are
# back: an object for Stop-Beamdump, with the process (Process), its
# usbip-win2 port (Port), the speaker's name as Windows gives it (Speaker),
# the defaults as they were (Defaults), the stop file (StopFile), and what
# was put back (Restored). beamdump's output goes to -Log, its errors beside
# it, in .err.log.
function Start-Beamdump {
    param(
        [Parameter(Mandatory)] [string] $Log,
        [int] $TimeoutSeconds = 30,
        # How long the defaults must stay put before the speaker counts as
        # settled. Windows moved them within 2 s of the speaker's appearing
        # (2026-12-10).
        [int] $SettleSeconds = 3
    )
    if (Get-Process beamdump -ErrorAction SilentlyContinue) { throw 'beamdump is already running' }
    $program = Find-Beamdump
    $defaults = Get-DefaultPlayback
    $stopFile = Join-Path ([IO.Directory]::CreateTempSubdirectory('beamdump-')).FullName 'stop'
    $errors = [IO.Path]::ChangeExtension($Log, '.err.log')
    $process = Start-Process -FilePath $program -ArgumentList "--stop-file `"$stopFile`"" -NoNewWindow -PassThru `
        -RedirectStandardOutput $Log -RedirectStandardError $errors
    # Without its handle held, the process may lose its exit code.
    $null = $process.Handle
    $beamdump = [pscustomobject] @{ Process = $process; Port = $null; Speaker = $null; Defaults = $defaults; StopFile = $stopFile; Restored = @() }
    $started = $false
    try {
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while (-not $beamdump.Port) {
            Start-Sleep -Milliseconds 200
            if ((Get-Content -LiteralPath $Log -Raw -ErrorAction SilentlyContinue) -match "usbip-win2's port (\d+)") { $beamdump.Port = [int] $Matches[1] }
            elseif ($process.HasExited) { throw "beamdump exited ($($process.ExitCode)): $(Get-Content -LiteralPath $errors -Raw)" }
            elseif ((Get-Date) -gt $deadline) { throw "beamdump didn't attach within $TimeoutSeconds s" }
        }
        while (-not ($beamdump.Speaker = (Get-BeamdumpSpeaker | Select-Object -First 1).FriendlyName)) {
            if ((Get-Date) -gt $deadline) { throw "Windows didn't show beamdump's speaker within $TimeoutSeconds s" }
            Start-Sleep -Milliseconds 200
        }
        $still = Get-Date
        while (((Get-Date) - $still).TotalSeconds -lt $SettleSeconds) {
            if ((Get-Date) -gt $deadline) { throw "Windows' default playback devices didn't settle within $TimeoutSeconds s" }
            $put = @(Restore-DefaultPlayback $defaults)
            if ($put) { $beamdump.Restored += $put; $still = Get-Date }
            Start-Sleep -Milliseconds 200
        }
        $started = $true
        $beamdump
    } finally {
        if (-not $started) { Stop-Beamdump $beamdump | Out-Null }
    }
}

# Detaches the speaker: asks beamdump to stop, kills it if it doesn't, and
# then detaches its port itself. Puts back any default that moved. Says what
# it did.
function Stop-Beamdump($Beamdump, [int] $TimeoutSeconds = 15) {
    $process = $Beamdump.Process
    if (-not $process.HasExited) {
        New-Item -ItemType File -Path $Beamdump.StopFile -Force | Out-Null
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            $process.WaitForExit(5000) | Out-Null
            "killed beamdump: it didn't stop within $TimeoutSeconds s"
        }
    }
    # beamdump detaches its port when it stops. Killed, it can't, but
    # usbip-win2 then drops the device itself, within 2 s (2026-12-10): this
    # is in case it ever doesn't. Only beamdump's own port, as usbip-audio
    # asks of everything sharing usbip-win2's driver.
    if ($Beamdump.Port -and $process.ExitCode -ne 0) {
        $usbip = Join-Path $env:ProgramFiles 'USBip\usbip.exe'
        $detached = (& $usbip detach --port $Beamdump.Port 2>&1) -join ' '
        if ($detached -notmatch 'not connected') { "usbip detach --port $($Beamdump.Port): $detached" }
    }
    Remove-Item -LiteralPath (Split-Path $Beamdump.StopFile) -Recurse -Force -ErrorAction SilentlyContinue
    Restore-DefaultPlayback $Beamdump.Defaults
}
