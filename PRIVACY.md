# srtrelay-sync-frontend privacy policy

*Effective 14 December 2026. Publisher: Parker Wahle, regulad@regulad.xyz.*

srtrelay-sync-frontend is a program for the computer that runs vMix. It calls SRT sources, lines their frames up by the time each frame carries, and relays them to vMix on this computer. It comes as two programs: the frontend itself, and its installer.

## The streams go only to vMix

The frontend reads the streams it calls only to line their frames up and relay them to vMix on this computer. It doesn't keep them or send them anywhere else. It publishes the time of the frames it relays to other programs on this computer, and accepts no connection from the network for it.

## What the frontend keeps

The frontend keeps its settings, your sources, a log of its last two runs, and what it wrote as it last crashed, if it did, on this computer, in your account's local application data folder.

## Diagnostics

To find and fix problems, srtrelay-sync-frontend's releases send crash reports and diagnostics (a build from the source code sends none) to Sentry (Functional Software, Inc., sentry.io), a service that stores them on our behalf, in the United States:

- **Errors and crash reports:** what went wrong and where in srtrelay-sync-frontend's code, with what it logged before, and for the installer, the names (not the folders) of the program files that were loaded. The frontend reports a crash the next time it starts. The installer reports one only if it happens while the installer is running its own code, at its next step or the next time it runs.
- **Usage statistics:**
  - Each time the frontend starts: whether it crashed the time before, whether it opened a sources file or Untitled (not which file), how many sources it has, and whether it showed its window, or that it couldn't start because another program held the name of its pipe.
  - Each time it runs your sources, from Start/Restart until they stop: the clock slide and how many sources there are. For each source, how many of the frontend's calls to it got through and how many didn't, how many times it came later than the clock slide or with time stamps ahead of this computer's clock, how many times srtrelay refused it, how many calls ended on an error, its delay and its longest delay, how far its alignment had got at the end, and the most receivers that played it at once. And how many programs read the time from the frontend's pipe, and the most at once. Where Windows stopped your sources, also whether it was signing you out, shutting down, or closing the frontend to service this computer.
  - Each time you adopt a vMix preset's SRT callers: how it ended, whether vMix was running, vMix's version and edition, how many inputs were adopted, how many were left as they were and why (such as a listener, or a passphrase), and how many sources were made.
  - Each install, upgrade, repair, or removal: its steps, how it ended, whether it showed its pages, and the options chosen. For each, also whether it found an x86-64 processor with AVX2, which srtrelay-sync-frontend needs, whether it found vMix (not where), what Windows audited of programs starting and exiting before setup changed it, and why it refused to install, if it did.
- **This computer:** srtrelay-sync-frontend's version, the Windows version, the processor, and the amount of memory.
- **This computer's clock:** whether something keeps it on time; if that's Windows Time, how it starts and how often it checks the time. The installer also sends whether Group Policy sets Windows Time, how many time sources it counts, and how far off it reckons the clock is, and where the time comes from: one of the public time services by name (Microsoft, Cloudflare, the NTP Pool, or NIST), or only that it's another server, the organization's domain, or another program.

Neither program sends names (yours, this computer's, or your servers'), user, account, or device IDs, network (MAC or IP) addresses, your sources' addresses, stream IDs, and names, the names of your files, or anything else that identifies you or your organization. Our diagnostics service is set not to store IP addresses, though it notes roughly where each report came from (the city, region, and country), which it works out from the connection before discarding the address.

This is used only to diagnose and improve srtrelay-sync-frontend. It isn't sold, shared for advertising, or combined with other data. Sentry keeps it for up to 90 days.

## Turning diagnostics off

Set the environment variable `DO_NOT_TRACK` to `1` (any value but empty, `0`, or `false` will do), and a program that sees it sends nothing. Each reads its own environment:

- **The frontend** reads your account's: `setx DO_NOT_TRACK 1` is enough, then quit the frontend from its File menu and start it again.
- **The installer** reads what Windows Installer runs it with: set `DO_NOT_TRACK` system-wide before installing, for instance with `setx /M DO_NOT_TRACK 1` as an administrator, and it sends nothing either.

Set system-wide, it turns off both.

## Children

srtrelay-sync-frontend isn't directed at children and doesn't knowingly collect children's personal information.

## Contact

Questions: regulad@regulad.xyz.

## Changes

We'll update this page, and its effective date, if any of it changes.
