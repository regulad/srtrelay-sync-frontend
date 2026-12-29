# <img src="cmd/srtrelay-sync-frontend/icons/app.svg" alt="" height="32"> srtrelay-sync-frontend

Relays SRT streams that carry MISB ST 0604 timestamps, such as those of OBS
machines running [ChronoTV](https://github.com/regulad/ChronoTV), to vMix,
lined up by the time each frame carries, so that the frames vMix takes
together are from the same instant. Other programs on the machine can read
that time from it.

![srtrelay-sync-frontend's window, with three sources aligned and played by vMix](screenshots/window-running.png)

| vMix calling three publishers, 20, 70 and 200 ms away | vMix calling them through srtrelay-sync-frontend |
| --- | --- |
| ![vMix's output of three publishers it calls itself, each showing a different time](screenshots/vmix-output-direct.png) | ![vMix's output of the same publishers through srtrelay-sync-frontend, each showing the same time](screenshots/vmix-output-relayed.png) |

> srtrelay-sync-frontend lines the streams up as best it can, but they may
> not be perfectly aligned: in testing, vMix's inputs could still be a few
> frames apart. The screenshots above were captured with the testing tools
> in `test/`.

> This project is intended as a workaround for those that rely on vMix in
> their productions and are not at liberty to use a more extensible piece of
> switching software, like OBS, instead. It works at publishing time against
> vMix 30.0.0.38 and Windows 11 26300.10248, but long-term support is not
> guaranteed.

> Consider [OBS](https://obsproject.com/) with
> [ChronoTV](https://github.com/regulad/ChronoTV) for new productions.

## Installing

srtrelay-sync-frontend runs on Windows 11, on an x86-64 processor with AVX2
(x86-64-v3). Some Intel Celeron and Pentium models that run Windows 11 lack
AVX2, and the installer refuses them.

Run `srtrelay-sync-frontend-<version>-x64.msi`, which Building makes. It
installs srtrelay-sync-frontend for every account on the computer, adds it
to the Start menu, and opens it when it's done. Unless you clear
`Keep this computer's clock accurate`, it sets Windows Time to keep the
clock synchronized, since srtrelay-sync-frontend holds each frame until this
computer's clock, slid back by the clock slide, reaches the time the frame
was rendered, by the publisher's clock.

Unless you clear `Open srtrelay-sync-frontend when vMix starts` and
`Close it when vMix closes`, Windows opens srtrelay-sync-frontend, which
starts your sources, whenever vMix starts, and closes it when vMix closes.
Each is a scheduled task, which runs as Windows logs vMix starting or
exiting, so the installer turns on Windows' auditing of programs starting
and exiting. If you install vMix afterward, repair srtrelay-sync-frontend
from Settings' installed apps to set them up.

A version is its release date: 2026.12.13, and 2026.12.13_1 for a later
release on the same day. Installing a newer version replaces the one
installed, and a running copy quits first. Removing it removes the tasks,
and leaves your settings and sources files, and the auditing unless you
tick `Disable auditing (not recommended)`.

## Using it

srtrelay-sync-frontend runs in the tray: click its icon to open its window.

A source is any SRT stream of H.264 or HEVC video whose frames carry MISB ST
0604 timestamps, from OBS with ChronoTV or any other publisher. The
timestamps are in MISP time, as the standard has them, not UTC.

1. Set the clock slide, how far behind real time vMix gets the frames, as
   in ChronoTV: `-2.0 s` hands vMix each frame two seconds after it was
   rendered. It has to be further back than every source's delay.
2. Add each source as you would add it to vMix: its Hostname, Port, and
   Source Stream ID. A source is named `cam1`, `cam2`, and so on, by its
   place in the list, unless you name it.
3. Press Start/Restart, and again after any change, which only it
   applies, and which saves the sources. Each source then shows its delay,
   and how many inputs play it, as
   `aligned: delay of -1.6 s; 1 caller connected`.
4. In vMix, add each source with Add Input > Stream / SRT: Stream Type
   `SRT (Caller)`, Hostname `127.0.0.1`, Port `1337`, Latency `120`, and
   as its Stream ID, the source's Relay Stream ID, `play/` and its name.
   Turn off Use Hardware Decoder for an input that Instant Replay records.

Closing the window leaves it running in the tray.

File saves the clock slide and the sources to a `.srtsf.toml` file, and
opens one. srtrelay-sync-frontend opens the file that was open when it last
closed, and starts its sources. To move a production you already have onto
srtrelay-sync-frontend, adopt its preset, as the next section says.

A client of the named pipe `\\.\pipe\srtrelay-sync-frontend` stays
connected, and reads 60 lines a second: this computer's time and the clock
slide, as ChronoTV's status bar writes them, as
`2026-12-12 05:04:48.942Z-2s`. That's when the frames it is handing vMix
were rendered: 2 s before 05:04:48.942. A client that stops reading for a
second is disconnected.

## Adopting a vMix production

Tools > Adopt SRT callers moves a production onto srtrelay-sync-frontend
from a preset that vMix 30.0.0.38 saved. It takes the preset's SRT inputs
whose Stream Type is Caller, whether they call your publishers or a relay
they publish to, such as [srtrelay](https://github.com/voc/srtrelay).

1. In vMix, save the preset, then open another preset or close vMix.
   srtrelay-sync-frontend changes nothing while vMix has the preset open,
   since vMix would save its own copy over it, nor while vMix runs and its
   [Web Controller](https://www.vmix.com/help29/WebController.html) doesn't
   answer on port 8088.
2. In srtrelay-sync-frontend, choose Tools > Adopt SRT callers, then the
   preset: `Show.vmix`, for example.
3. It saves a source for each distinct Hostname, Port, and Stream ID the
   inputs call to `Show.srtsf.toml`, beside the preset, and points each
   input at itself: Hostname `127.0.0.1`, Port `1337`, Latency `120`, and
   its source's Relay Stream ID. It places a backup of the preset in
   `Show.bak.vmix`, opens `Show.srtsf.toml`, starts its sources, and lists
   what it changed.

   ![srtrelay-sync-frontend's list of the three inputs it adopted](screenshots/adopt-summary.png)

4. Open the preset in vMix. Each source shows its delay, and how many inputs
   play it, as in the picture at the top of this page.
5. If a source is late, slide the clock further back than the longest delay,
   and press Start/Restart. Until then, a late source plays as it arrives,
   out of step with the others. A relay between your publishers and
   srtrelay-sync-frontend adds its own delay, which the clock slide covers
   too.
6. Turn off Use Hardware Decoder for each input that Instant Replay records:
   adopting leaves that setting as it was.

Inputs that listen or rendezvous, inputs with a passphrase, and inputs that
already call srtrelay-sync-frontend stay as they are.

To go back, open another preset in vMix, then put `Show.bak.vmix` in the
place of `Show.vmix`.

To add a camera to a production you've adopted, add it by hand, as Using it
says. Adopting the preset again would replace `Show.srtsf.toml` with only the
inputs that don't call srtrelay-sync-frontend yet.

## Building

With the Go that `go.mod` names:

```powershell
go generate ./...
go build -ldflags "-H windowsgui" ./cmd/srtrelay-sync-frontend
```

The installer also takes Rust, CMake, Visual Studio's C++ build tools,
LLVM, and [cargo-about](https://github.com/EmbarkStudios/cargo-about) 0.9.3.
It builds srtrelay-sync-frontend as above, and writes
`target\msi\srtrelay-sync-frontend-<version>-x64.msi`:

```powershell
git submodule update --init
cargo run --locked -p srtrelay-sync-frontend-msi
```

`pwsh test/sandbox/run.ps1` tests it in Windows Sandbox.

## SRT

Its SRT support matches or exceeds that of upstream
[srtrelay](https://github.com/voc/srtrelay), whose code it builds on. Like
srtrelay, it doesn't support SRT's encryption.

## Privacy

srtrelay-sync-frontend's releases, the frontend and its installer, send
crash reports, errors, and usage statistics to Sentry, with roughly where
each came from (its city, region, and country) and nothing else that
identifies you; a build from source sends none. [PRIVACY.md](./PRIVACY.md)
says what's sent, and how to turn it off with `DO_NOT_TRACK`.

## LLM usage

<!--AI_USAGE_DISCLOSED-->
Anthropic's Claude Code using the models Claude Opus 5.5 and Claude Sonnet 5.6 was used to accelerate the iteration of this project.

## License

All original work in this repository is licensed under the GNU Affero
General Public License, version 3 or (at your option) any later version; see
[LICENSE.md](./LICENSE.md).

The icon is Font Awesome Free 7.3.1's
[`arrow-down-up-lock`](https://fontawesome.com/icons/arrow-down-up-lock),
copyright 2026 Fonticons, Inc., under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
srtrelay-sync-frontend draws it in colors of its own, and frames the copy at
the top of this page to the whole of its path.
