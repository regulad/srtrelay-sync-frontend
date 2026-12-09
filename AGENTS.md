# Agent notes for the interposer

The interposer is a program on the vMix machine. It takes in several SRT
streams from OBS machines running ChronoTV (`regulad/ChronoTV`), lines their
frames up by the time each frame carries, and hands each stream to vMix as an
input of its own, so that the frames vMix gets together were rendered at the
same instant. Parker named it the interposer (2026-12-09). The folder's name,
`vMixProjectWorkingName`, is a placeholder: the repository's name is Parker's
to give.

Until 2026-12-09 this work was planned inside ChronoTV. Parker moved it out
that day: ChronoTV is OBS-exclusive, and vMix ingest synchronization is this
project.

## Scope

- **Why:** productions are built on vMix, for its Replay above all, which
  takes each camera as an input of its own. One input that tiles every
  stream won't do.
- **Why not the relay:** alignment was first done in `regulad/srtrelay`
  (`feat/sync`, now `forktrunk`). It failed in production on two counts: the
  receivers that pulled its streams didn't start them at the same moment, and
  each stream came over a UDP socket of its own, so the jitter between them
  undid the alignment. So alignment moves to the machine that composites.
- **Parker's decisions** (all 2026-12-09):
  - The compositing machine lines the streams up itself, a target latency
    behind real time (120 frames, for example), by their stamps and the
    frame grid (below).
  - vMix itself isn't put on the frame grid. It renders when it does; what
    counts is that the frames going into it are aligned between themselves.
  - The interposer gets as close to vMix as vMix's inputs allow: a zero-copy
    GPU surface, if there is one.
  - vMix is worked with as it ships. It has no SDK for input sources, its
    EULA forbids anyone to "decompile, reverse engineer" it
    (`licenses\eula.txt` in vMix 30.0.0.38), and StudioCoast, its maker,
    isn't asked for anything. What vMix does is learned from its help and
    from measuring it. vMix may be run for experiments freely.
  - New low-level code is Rust.
  - ChronoTV's code isn't taken in unless something needs it. The interposer
    reads the stamps as a consumer of ChronoTV's published contract (below),
    not by linking `chronotv-core`.
  - A UI, if the interposer has one, is WinUI 3 through `windows-rs`'s
    Reactor (`windows-reactor`), as Koala's tray is (Koala's `Cargo.toml`
    pins it and says why).
  - If the interposer uses a virtual camera, Koala's (`koala-vcam` and
    `koala-vcam-source`) moves to a common repository that both use, rather
    than being copied. Only then.
- **Platform:** Windows 11 on x64, at the x86-64-v3 level, as ChronoTV's
  target. vMix runs on Windows only.
- **Not decided:** the repository's name, and where audio goes for an input
  that carries none, such as a captured window.

## What the streams carry

ChronoTV's AGENTS.md defines it; this file doesn't restate it.

- **"The bitstream contract"** is ChronoTV's public interface, under SemVer:
  MISB ST 0604's Precision Time Stamp, in a `user_data_unregistered` SEI
  message on every video frame of OBS's SRT output (MPEG-TS, H.264 or HEVC
  in Annex B). Its UUIDs, payload layout, timescale (MISP time) and status
  byte are there. The instant is when OBS composited the frame, not when a
  camera captured it.
- **"The frame grid"** says when frames occur: SMPTE ST 2059-1:2021's
  alignment points, counted from the PTP epoch. A frame off the grid is
  still nearest to one alignment time, so a receiver counts any stream's
  frames from its stamps alone. MXL's `mxlTimestampToIndex()`
  (`dmf-mxl/mxl`, `lib/include/mxl/time.h`) is the oracle. As of
  2026-12-09, this section and ChronoTV's Rust crates are only in Parker's
  clone (`D:\repositories\ChronoTV`), not committed.
- **Where a constant of the contract is needed here,** such as the offset
  from MISP time to PTP time, cite the contract's section beside it. That's
  the one place this project repeats a value defined elsewhere, because
  Parker keeps ChronoTV's code out.
- **How closely two publishers agree** is set by each machine's clock.
  ChronoTV's installer has Windows Time poll `time.cloudflare.com` every
  64 s; over internet NTP, a machine's offset is uncertain by up to half its
  round trip, 8.2 ms on Parker's machine (2026-12-08).
- **The interposer hands vMix every stream's frame `n - L` together,** `L`
  being the target latency in frames, and vMix shows them when it next
  renders.

## Ways into vMix

By vMix's help (version 29's, the newest online, read 2026-12-09). None of
them is a shared texture: the help names no Spout, which users on its forum
asked for in 2018 and 2024, and no SDK.

- **A window,** through `Local Desktop Capture`, whose default method is
  Windows Graphics Capture: the only way in that stays on the GPU. It carries
  no audio, and each frame passes through Windows' compositor (DWM), at the
  display's refresh rate. vMix 30.0.0.38 ships `vMixDesktopCapture.exe` and
  `vMixDesktopCaptureOMT.exe` beside `vMix64.exe` (file names only), so its
  capture may run in a process of its own.
- **A camera,** "supported Video Capture Devices," which a virtual camera
  would be. Windows 11's (`MFCreateVirtualCamera`) needs no driver. Frames
  are in system memory. Koala's virtual camera (`docs/virtual-camera.md` in
  `regulad/Koala`) found that DirectShow apps list such a camera by its name
  followed by `(Windows Virtual Camera)`, and that Windows converted its
  NV12 to YUY2 for FFmpeg's DirectShow input.
- **OMT or NDI,** through each one's codec and the network stack.
- **SRT or MPEG-TS,** which vMix decodes itself, with a `Latency` and a
  `Decoder Delay` on each input.

## Measuring vMix

The first work is to measure which way in keeps several inputs' frames
together, in vMix's output and in Replay. Parker confirmed the order
(2026-12-09): SRT on loopback first, the baseline, which takes nothing to
build, then window capture, then a virtual camera.

- **The method:** one process hands every input the same frame at the same
  instant, each frame carrying its number as a QR code. vMix shows the
  inputs as tiles of one output, and a recording of that output is read back
  frame by frame. The spread of the numbers in one output frame is how far
  apart vMix composited its inputs, in frames.
- **The codes are FFmpeg's:** `qrencodesrc` writes them (`text='%{n}'`, the
  frame's number) and `quirc` reads them, both in Parker's FFmpeg 9.1
  (`--enable-libqrencode`, `--enable-libquirc`). `quirc` exports each code's
  payload and corners (`lavfi.quirc.<i>.payload`,
  `lavfi.quirc.<i>.corner.<c>.x`), so a code's corners give its tile.
  Checked 2026-12-09: four 960x540 tiles of a 400-pixel code at 60 fps,
  through x264 at CRF 23, decoded in every frame, and a tile delayed by two
  frames read two behind.
- **The scripts,** in `test/measure/`, each with its use in its help:
  `measure-srt.ps1` runs the SRT baseline from start to finish, and
  `measure-replay.ps1` the Replay measurement. `send-srt.ps1` sends the
  numbered frames to several SRT inputs, encoded once, from one FFmpeg, and
  `read-tiles.ps1` reads a recording's tiles back, with the spreads, each
  tile's lag, and its repeats and skips. `start-vmix.ps1` and
  `stop-vmix.ps1` start and stop vMix, and `vmix.psm1` calls its API and
  writes its presets. `ui/` holds the helpers that work vMix's windows.
- **vMix runs out of sight,** as the `hidden-desktop` skill describes, on
  the desktop `interposer-measure`: `hidden-desktop.ps1` holds the desktop
  code that the scripts dot-source. The files vMix rewrites in Parker's
  profile are `%APPDATA%\last.vmix`, its `user.config`, and the session
  files of his Replay sessions (`vmix-files.ps1` lists them, and says why).
- **Its windows are worked from a helper on its desktop,** where a setting
  has no API: `ui/invoke-helper.ps1` starts a helper there and stops it
  however that ends, and the helper sends or posts window messages to vMix's
  controls. Input from outside can't reach a desktop that isn't shown, and
  `SwitchDesktop` would show it. `ui/window.ps1` says which messages vMix's
  controls answered.
- **vMix's API** answers on port 8088, which is why one vMix runs at a time.
  `AddInput` can't add an SRT input, so a measurement's inputs come from the
  preset `start-vmix.ps1` opens. In a preset, an SRT input is the element
  `<Input>` with `Type="10000"`, whose `StreamType` is 200 for a caller,
  201 for a listener (which binds every address, whatever host it names)
  and 202 for rendezvous (measured in vMix 30.0.0.38). An input shows black
  unless the preset sets its crop, `VideoShader_ClippingX2` and
  `VideoShader_ClippingY2`, to 1: one that's missing is 0. It's the Trial
  edition, which has Pro's features.
- **The tiles** are layers of a color input that `AddInput` adds
  (`Colour|#FFFFFF`): `SetLayer` puts an input on a layer, and
  `SetLayer<N>Rectangle` places it, in pixels of the 1920x1080 output.
- **vMix's output is read from its External output,** whose DirectShow
  device, `vMix Video`, offers only 1280x720 at 59.94. A capture of it that
  falls behind holds up vMix's renderer, and so changes what it measures:
  `measure-srt.ps1` says how, and how its capture avoids it. `quirc` can't
  read 720p frames as fast as they come, so they're recorded first.
- **vMix's own recorder can't be set up through its API:** no function sets
  its format, folder, or file name (vMix staff, on its forum, 2022), and a
  preset's `RecordingSettings` hold only the size and the frame rate. Never
  record into vMix's storage folder, or its fallback, `Documents\vMixStorage`:
  on Parker's machine, Nextcloud syncs both.
- **Replay is set up only in its windows:** `AddInput` takes nine types,
  none of them Replay, and the help gives no function or preset element that
  chooses its cameras. A preset that holds a Replay input needs the
  session's folder to load it (vMix staff, on its forum, 2017 and 2024).
  Functions do the rest: recording, events, playback, and the quad view of
  four channels. Replay syncs its cameras by when their frames arrive, and
  its per-camera sync, in frames, applies to playback only. An SRT input it
  records needs "Use Hardware Decoder" off. What vMix 30.0.0.38 did
  (2026-12-09):
  - The Add Input window's Instant Replay tab opens the session it proposes,
    Parker's last, and saves its camera and quality choices into that
    session as they're made. On OK, it makes the input on the folder its
    text names, which must exist (`Directory Not Found`).
  - A session is its folder's `replay2.xml`, with `data` and `music`
    folders beside it. Camera `n` records to `stream-<start>-<n>.mpg`, and
    a recording's files all start at the same instant (one `timestamp` and
    start time for each in `replay2.xml`).
  - In an empty folder, Replay made a session that recorded PAL 25p, and
    choosing NTSC 59.94p in its settings window didn't change that. A
    `replay2.xml` holding only the `video` element's format, written before
    the input is added, set it: `measure-replay.ps1` writes one.
  - Its cameras are set in its settings window, which the cog on its
    controller opens. Until they are, `ReplayStartRecording` answers
    `No Cameras have been configured`.
  - The settings window says the session `was created in an older version
    of vMix`, whether its folder was empty or held that file.
- **The sender's rate matches vMix's,** so that only the two clocks' drift
  separates them. vMix on Parker's machine is set to 1920x1080 at 59.94:
  its `user.config` (`%LOCALAPPDATA%\StudioCoast_Pty_Ltd\vMix64.exe_Url_*`)
  holds `FrameRate` 166833, a frame's length in 100 ns units.
- **FFmpeg's filtergraphs** take a path's drive colon as an option
  separator: run FFmpeg from the folder and give `metadata=print:file=` a
  relative path. `-re` and `-t` are input options here: `-re` can't reach a
  source inside `-filter_complex`, and `-t` before an output ends that output
  alone. In FFmpeg 9.1, `-thread_queue_size` is an output option, the size
  of a muxer's queue.

## What the measurements found

All on Parker's machine on 2026-12-09, with vMix 30.0.0.38 at 1920x1080 and
59.94, four SRT inputs, 200 ms of SRT latency, the hardware decoder off
unless said otherwise, and 60 s a run.

- **With the sender calling, SRT keeps the inputs within a frame of each
  other.** Each input trailed the newest by 0 or 1 frame, mostly the same
  through a run, and which inputs trailed changed from run to run. That held
  where FFmpeg called vMix's inputs (two runs), and where vMix's inputs
  called srtrelay, as in Parker's productions (two runs). Each direct run
  was disturbed once: in one, the spread reached 8 frames for under a
  second; in the other, the output skipped 1 to 5 frames at a time for 13 s,
  with a spread of up to 2.
- **With FFmpeg listening and vMix's inputs calling it,** the inputs came
  apart every few seconds. In a run with the hardware decoder on, the output
  skipped 10 or 11 frames every 4.6 to 4.9 s, and after each skip two inputs
  ran 12 or 13 frames behind for up to 31 frames. In one with it off, single
  inputs ran 13 or 14 frames behind for up to 396 frames. vMix's inputs
  called srtrelay without any of that, so it comes from FFmpeg's listener,
  and the scripts have FFmpeg call.
- **So SRT puts up to a frame between inputs that arrive together:** that's
  the bar for the other ways in.
- **Replay recorded the four SRT inputs within a frame of each other,** with
  the sender calling: in two 60 s runs of `measure-replay.ps1`, every
  camera's frame matched the others' in one run, and three cameras trailed
  the fourth by one frame throughout the other, with no repeats or skips.
  Two 26 s runs with earlier versions of the scripts did the same. That's
  the SRT baseline's spread: in these runs, Replay's recording added no
  offset of its own.
- **Not measured yet: Replay's playback of several cameras together.**
  `ReplayQuadModeOn` left the Replay API's `channelMode` at `AB`. `vMix
  Video` kept showing the main output whatever `SetOutputExternal2` chose,
  and the device `vMix Video External 2` showed only color bars, likely
  because External 2 is off in vMix's settings (not checked).

## Prior art

- **Koala** (`regulad/Koala`): its virtual camera (above), and its WinUI 3
  tray on Reactor.
- **srtrelay** (`regulad/srtrelay`): `misb.FromAccessUnit` in `misb/misb.go`
  reads the stamps, in Go, beside the relay's alignment code.
- **Checking stamps:** FFmpeg's `trace_headers` bitstream filter
  (`ffmpeg -i out.ts -c copy -bsf:v trace_headers -f null -`), and GStreamer
  1.22 or later, whose `h264parse` and `h265parse` expose the SEI for
  `gst_video_sei_user_data_unregistered_parse_precision_time_stamp()`.
  FFmpeg's decoders hand the same SEI on as `AV_FRAME_DATA_SEI_UNREGISTERED`
  (FFmpeg 4.4 on), and Koala already links FFmpeg through `ffmpeg-next`.
- **Seeing alignment:** ChronoTV's clock source (`ChronoTV Clock`, in 0.2.0)
  draws each frame's stamped time in the frame, in UTC, to the millisecond.
  With it in every publisher's scene, a capture of vMix's output shows how
  far apart its inputs' frames are.

## License

AGPL-3.0-or-later.
