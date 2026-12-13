# <img src="cmd/srtrelay-sync-frontend/icons/app.svg" alt="" height="32"> srtrelay-sync-frontend

Relays the SRT streams of several OBS machines running
[ChronoTV](https://github.com/regulad/ChronoTV) to vMix, lined up by the time
each frame carries, so that the frames vMix takes together were rendered at
the same instant. Other programs on the machine can read that time from it.

> This project is intended as a workaround for those that rely on vMix in
> their productions and are not at liberty to use a more extensible piece of
> switching software, like OBS, instead. It works at publishing time against
> vMix 30.0.0.38 and Windows 11 26300.10248, but long-term support is not
> guaranteed.

> Consider [OBS](https://obsproject.com/) with
> [ChronoTV](https://github.com/regulad/ChronoTV) for new productions.

## Using it

srtrelay-sync-frontend runs in the tray: click its icon to open its window.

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
4. In vMix, add each source with Add Input, Stream / SRT: Stream Type
   `SRT (Caller)`, Hostname `127.0.0.1`, Port `1337`, Latency `120`, and
   as its Stream ID, the source's Relay Stream ID, `play/` and its name.
   Turn off Use Hardware Decoder for an input that Instant Replay records.

Closing the window leaves it running in the tray.

File saves the clock slide and the sources to a `.srtsf.toml` file, and
opens one. srtrelay-sync-frontend opens the file that was open when it last
closed, and starts its sources.

<!-- LTeX: rules-=DID_BASEFORM -->
Tools, Adopt SRT callers does steps 2 to 4 for a preset that vMix 30.0.0.38
saved, whose SRT inputs call your sources. It saves each input's source to
`<name>.srtsf.toml` beside `<name>.vmix`, points the input at
srtrelay-sync-frontend, saves the preset, keeping the one it replaced beside
it as `<name>.bak.vmix`, and opens the sources file and starts its sources.
Nothing changes while vMix has the preset open, or while vMix runs and its
[Web Controller](https://www.vmix.com/help29/WebController.html) doesn't
answer on port 8088.
<!-- LTeX: rules#=DID_BASEFORM -->

A client of the named pipe `\\.\pipe\srtrelay-sync-frontend` stays
connected, and reads 60 lines a second: this computer's time and the clock
slide, as ChronoTV's status bar writes them, as
`2026-12-12 05:04:48.942Z-2s`. That's when the frames it is handing vMix
were rendered: 2 s before 05:04:48.942. A client that stops reading for a
second is disconnected.

## Building

With the Go that `go.mod` names:

```powershell
go generate ./...
go build -ldflags "-H windowsgui" ./cmd/srtrelay-sync-frontend
```

## SRT

Its SRT support matches or exceeds that of upstream
[srtrelay](https://github.com/voc/srtrelay), whose code it builds on. Like
srtrelay, it doesn't support SRT's encryption.

## LLM usage

<!--AI_USAGE_DISCLOSED-->
Anthropic's Claude Code using the model Claude Opus 5.5 was used to accelerate the iteration of this project.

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
