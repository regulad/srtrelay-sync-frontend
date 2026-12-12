# beamdump (regulad/beamdump), the speaker that plays nowhere, for vMix's
# Master Output (AGENTS.md, "Measuring vMix"). Dot-source it.
#
# beamdump's package installs it as the beamdump service, which keeps the
# speaker, `Speakers (beamdump)`, attached while Windows runs, and puts back
# Windows' default playback devices, which Windows moves to the speaker as it
# appears. So a measurement attaches nothing: Get-Beamdump checks that the
# service runs and Windows shows its speaker.

# Which devices a process plays to: its audio sessions on each, through
# IAudioSessionManager2, whose interfaces and the order of their methods are
# the Windows SDK's (10.0.26100.0, audiopolicy.h and mmdeviceapi.h). A method
# that isn't called holds only its place.
if (-not ('Interposer.PlaybackSessions' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace Interposer {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumerator {}

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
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

    public static class PlaybackSessions {
        // eRender.
        const int Render = 0;

        static void Check(int hr) { if (hr < 0) Marshal.ThrowExceptionForHR(hr); }

        // Each audio session of the process on an active playback device
        // (DEVICE_STATE_ACTIVE), as "<device ID>\t<AudioSessionState>".
        public static List<string> Of(int processId) {
            var found = new List<string>();
            IMMDeviceCollection devices;
            Check(((IMMDeviceEnumerator) new MMDeviceEnumerator()).EnumAudioEndpoints(Render, 1, out devices));
            int count;
            Check(devices.GetCount(out count));
            for (int i = 0; i < count; i++) {
                IMMDevice device;
                Check(devices.Item(i, out device));
                string id;
                Check(device.GetId(out id));
                var iid = typeof(IAudioSessionManager2).GUID;
                object manager;
                // CLSCTX_INPROC_SERVER.
                Check(device.Activate(ref iid, 1, IntPtr.Zero, out manager));
                IAudioSessionEnumerator sessions;
                Check(((IAudioSessionManager2) manager).GetSessionEnumerator(out sessions));
                int n;
                Check(sessions.GetCount(out n));
                for (int j = 0; j < n; j++) {
                    object control;
                    Check(sessions.GetSession(j, out control));
                    var session = (IAudioSessionControl2) control;
                    int owner, state;
                    // A session of several processes answers with a success
                    // code that isn't S_OK, and no single process.
                    if (session.GetProcessId(out owner) != 0 || owner != processId) continue;
                    Check(session.GetState(out state));
                    found.Add(id + "\t" + state);
                }
            }
            return found;
        }
    }
}
'@
}

# A playback device's name, from its ID (`{0.0.0.00000000}.{GUID}`), which
# ends its endpoint's PnP instance ID.
function Get-PlaybackName([string] $Id) {
    if (-not $Id) { return '(none)' }
    $endpoint = Get-PnpDevice -Class AudioEndpoint -ErrorAction SilentlyContinue | Where-Object InstanceId -like "*\$Id"
    if ($endpoint) { $endpoint.FriendlyName } else { $Id }
}

# The playback devices a process has an audio session on, by name, each with
# the session's state: Inactive, Active (playing) or Expired.
function Get-PlaybackSession([int] $ProcessId) {
    foreach ($session in [Interposer.PlaybackSessions]::Of($ProcessId)) {
        $id, $state = $session -split "`t"
        [pscustomobject] @{ Device = Get-PlaybackName $id; State = @('Inactive', 'Active', 'Expired')[[int] $state] }
    }
}

# Fails if the process plays to any device -WaitSeconds from now: for vMix
# with both its outputs at None (a camera run), which then plays to no device
# at all.
function Assert-PlaysNowhere([int] $ProcessId, [int] $WaitSeconds = 3) {
    Start-Sleep -Seconds $WaitSeconds
    $playing = @(Get-PlaybackSession $ProcessId | Where-Object State -ne 'Expired' | ForEach-Object Device | Sort-Object -Unique)
    if ($playing) { throw "process $ProcessId plays to $($playing -join ', '), though it should play to none" }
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

# The beamdump service's speaker: its name as Windows gives it (Speaker), and
# the installed beamdump's version (Version), for a run's record. Fails unless
# the service runs and Windows shows the speaker.
function Get-Beamdump {
    $service = Get-CimInstance Win32_Service -Filter "Name = 'beamdump'"
    if (-not $service) { throw "beamdump isn't installed: install its package, from https://github.com/regulad/beamdump/releases" }
    if ($service.State -ne 'Running') { throw "beamdump's service is $($service.State), not running" }
    $speaker = (Get-BeamdumpSpeaker | Select-Object -First 1).FriendlyName
    if (-not $speaker) { throw "beamdump's service runs, but Windows shows no speaker of it" }
    # The service's command line is its program, quoted, and `service`.
    # --version prints the version and exits, before anything attaches.
    $program = ($service.PathName -split '"')[1]
    [pscustomobject] @{ Speaker = $speaker; Version = (& $program --version) -join ' ' }
}
