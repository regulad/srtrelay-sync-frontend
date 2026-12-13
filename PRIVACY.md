# srtrelay-sync-frontend privacy policy

*Effective 13 December 2026. Publisher: Parker Wahle, regulad@regulad.xyz.*

srtrelay-sync-frontend is a program for the computer that runs vMix. It calls SRT sources, lines their frames up by the time each frame carries, and relays them to vMix on this computer. It comes as two programs: the frontend itself, and its installer.

## The streams go only to vMix

The frontend reads the streams it calls only to line their frames up and relay them to vMix on this computer. It doesn't keep them or send them anywhere else. It publishes the time of the frames it relays to other programs on this computer, and accepts no connection from the network for it.

## The frontend sends nothing

The frontend sends no diagnostics or statistics anywhere. It keeps its settings, your sources, and a log of its last two runs on this computer, in your account's local application data folder.

## The installer's diagnostics

To find and fix problems, the installer of srtrelay-sync-frontend's releases sends crash reports and diagnostics (one built from the source code sends none) to Sentry (Functional Software, Inc., sentry.io), a service that stores them on our behalf, in the United States:

- **Errors and crash reports:** what went wrong and where in the installer's code, with the warnings that came before, and the names (not the folders) of the program files that were loaded. A crash is reported only if it happens while the installer is running its own code, at its next step or the next time it runs.
- **Usage statistics:** each install, upgrade, repair, or removal: its steps, how it ended, whether it showed its pages, and the options chosen. For each, also whether it found an x86-64 processor with AVX2, which srtrelay-sync-frontend needs, and why it refused to install, if it did.
- **This computer:** srtrelay-sync-frontend's version, the Windows version, the processor, and the amount of memory.
- **This computer's clock:** whether something keeps it on time; if that's Windows Time, how it starts, how often it checks the time, whether Group Policy sets it, how many time sources it counts, and how far off it reckons the clock is; and where the time comes from: one of the public time services by name (Microsoft, Cloudflare, the NTP Pool, or NIST), or only that it's another server, the organization's domain, or another program.

The installer doesn't send names (yours, this computer's, or your servers'), user, account, or device IDs, network (MAC or IP) addresses, your sources' addresses and stream IDs, or anything else that identifies you or your organization, and our diagnostics service is set not to store IP addresses. It does note roughly where each report came from (the city, region, and country), which it works out from the connection before discarding the address.

This is used only to diagnose and improve srtrelay-sync-frontend. It isn't sold, shared for advertising, or combined with other data. Sentry keeps it for up to 90 days.

## Turning diagnostics off

Set the environment variable `DO_NOT_TRACK` to `1` (any value but empty, `0`, or `false` will do), and the installer sends nothing. It reads what Windows Installer runs it with: set `DO_NOT_TRACK` system-wide before installing, for instance with `setx /M DO_NOT_TRACK 1` as an administrator.

## Children

srtrelay-sync-frontend isn't directed at children and doesn't knowingly collect children's personal information.

## Contact

Questions: regulad@regulad.xyz.

## Changes

We'll update this page, and its effective date, if any of it changes.
