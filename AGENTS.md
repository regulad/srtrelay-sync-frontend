# Agent notes for srtrelay-sync-frontend

srtrelay-sync-frontend is a program on the vMix machine. It calls several
SRT sources, streams that carry MISB ST 0604 timestamps, such as those of
OBS machines running ChronoTV (`regulad/ChronoTV`), lines their frames up by
the time each frame carries, and relays each stream to vMix, on loopback, as
an input of its own, so that the frames vMix gets together are from the same
instant. Other programs on the machine
learn from it when the frames it relays were rendered (What else it feeds,
below). Being srtrelay's alignment (`regulad/srtrelay`'s `sync`) with
what a vMix machine needs around it, Parker named it srtrelay-sync-frontend
(2026-12-11). Until then, it was the interposer, a name that the measurement
tooling's identifiers keep (`interposer-measure`, `interposer-vcam`). The
folder's name, `vMixProjectWorkingName`, is a placeholder, and
`.wakatime-project` files WakaTime's time under the project's name.

Until 2026-12-09 this work was planned inside ChronoTV. Parker moved it out
that day: ChronoTV is OBS-exclusive, and vMix ingest synchronization is this
project.

## Scope

- **Why:** productions are built on vMix, for its Replay above all, which
  takes each camera as an input of its own. One input that tiles every
  stream won't do.
- **Why srtrelay moves onto the vMix machine:** alignment was first done in
  `regulad/srtrelay`'s `feat/sync`, on a machine of its own. It failed in
  production on two counts: the receivers that pulled its streams didn't
  start them at the same moment, and each stream came over a UDP socket of
  its own, so the jitter between them undid the alignment. So alignment
  moves to the machine that composites.
- **Parker's decisions** (2026-12-09, unless dated):
  - The compositing machine lines the streams up itself, behind real time
    by its clock slide (below), by their stamps and the frame grid (below).
  - vMix itself isn't put on the frame grid. It renders when it does; what
    counts is that the frames going into it are aligned between themselves.
  - vMix is worked with as it ships. It has no SDK for input sources, its
    EULA forbids anyone to "decompile, reverse engineer" it
    (`licenses\eula.txt` in vMix 30.0.0.38), and StudioCoast, its maker,
    isn't asked for anything. What vMix does is learned from its help and
    from measuring it. vMix may be run for experiments freely.
  - New code is Go (2026-12-11), so that the frontend builds srtrelay's
    packages in from Parker's fork, at a pinned commit, rather than running
    srtrelay beside it. What it adds is what belongs to a vMix machine
    alone: the named pipe, which is Windows', its service and packaging,
    and its configuration for vMix. Upstream declined the alignment itself
    (`voc/srtrelay#94`, closed: "this code doesn't belong in this
    repository"), so it lives in Parker's fork. The measurement tooling's
    senders, in `test/measure`, are Rust.
  - The frontend takes srtrelay from that fork's `sync` branch, at a pinned
    commit, as Parker decided. `feat/sync`, at `2390389`, is the alignment as
    it was offered upstream, and stays as it is. `sync` carries on from it,
    a branch not meant for upstream, as its name says, with the changes to
    srtrelay's alignment the frontend needs: what srtrelay's exported
    packages can already do, the frontend does itself. The fork keeps
    upstream's module path,
    `github.com/voc/srtrelay`, so a `go.mod` takes it through a `replace`
    directive.
  - The frontend is an application the operator sees and drives, as Parker
    decided: a tray icon, and a Win32 window that configures it, as
    `regulad/restreamlocal`'s window does. Its operators are spread across
    the world without support at hand, so nothing is configured by policy
    or by editing a file. The UI is `tailscale/walk` (BSD-3-Clause, pure Go,
    Win32's own controls, with a `NotifyIcon`), which Tailscale maintains,
    so that the frontend is one Go program with nothing to install beside
    it. WinUI 3 was dropped for it, as Parker decided, to ship sooner: Go's
    one binding of it, `deploymenttheory/go-bindings-windowsappsdk`, is
    experimental (one maintainer, v0.1.0), and it and Koala's
    `windows-reactor` both need the Windows App Runtime installed.
  - The installer is a Rust crate on `regulad/fe-msi-kit`, as beamdump's
    and ChronoTV's are, and keeps the machine's clock accurate as
    ChronoTV's does, as Parker decided: the same choice, page and custom
    actions (ChronoTV's AGENTS.md, "Keeping the clock accurate"). The
    frontend holds each frame until the vMix machine's own clock, slid back
    by the clock slide, reaches its stamp, so that clock has to agree with
    the publishers' as theirs agree with each other.
  - How far behind real time the frontend hands vMix its frames is its
    clock slide, in ChronoTV's words and sign, as Parker decided
    (ChronoTV's AGENTS.md, "The clock slide"): slid back by more than the
    streams take to arrive, as `-2` seconds, it hands vMix each frame that
    long after it was rendered. srtrelay's `targetLatency` is the slide
    without its sign. The custom actions are
    copied from ChronoTV's `chronotv-msi-ca`, not shared: Parker expects no
    more than a couple of projects ever to need them. They report to Sentry
    as ChronoTV's do, through a copy of its diagnostics, as Parker decided
    (The installer, below).
  - The frontend opens when vMix starts, where the installer's choice for
    it is ticked, through Windows rather than code of its own, as Parker
    decided, preferring less code running at run time to a process that
    waits for vMix. The installer turns on Windows' auditing of process
    creation (`Audit Process Creation`, event 4688, off by default), and
    registers a scheduled task that an event of `vMix64.exe` starting
    triggers. Event Log's XPath has no string functions (Microsoft's
    "Consuming Events," "XPath 1.0 limitations"), so the trigger names
    `vMix64.exe` by its full path, which the installer reads from vMix's
    uninstall entry: `InstallLocation` of
    `{93D664E9-E81E-4277-9E90-6CDABAC7208F}_is1`, in the 32-bit registry
    (`C:\Program Files (x86)\vMix\` on Parker's machine). The task runs
    `srtrelay-sync-frontend.exe --start`, which starts the frontend unless a
    copy runs, for whichever member of `BUILTIN\Users` starts vMix, in their
    session, as Parker decided. It has no time limit (Task Scheduler stops a
    task after 72 hours by default). It queues a start that comes while it
    runs, as Parker decided, since it runs as long as the frontend it
    started: vMix restarts itself to apply some settings, and its start can
    come before the frontend has quit for its exit.
  - The frontend closes when vMix closes, where the installer's choice for
    that is ticked, as Parker asked: the installer turns on
    `Audit Process Termination` (event 4689, off by default too), and
    registers a task that the event of `vMix64.exe` exiting triggers, which
    runs `srtrelay-sync-frontend.exe --quit`. That asks the running copy to
    quit, through a named event it waits on, so that it takes its tray icon
    down; a process killed leaves its icon in the tray until the pointer
    passes over it. It ignores an exit that comes while it runs.
  - The installer asks on a page of its own, vMix, between Clock and
    Install, with both choices ticked, and says that the auditing fills the
    Security log faster; the log's size it leaves alone, as Parker decided.
    Repair has both choices too. Where vMix isn't installed, both are grayed
    out and nothing is registered, and a repair after vMix is installed sets
    them up, as Parker decided. Uninstalling removes both tasks, and leaves
    the auditing on unless "Disable auditing (not recommended)" is ticked
    under Remove, which turns both off, as Windows ships them, as Parker
    decided, as "Reset time settings (not recommended)" puts Windows Time
    back.
  - Koala's virtual camera (`koala-vcam` and `koala-vcam-source`) moved to a
    common repository rather than being copied, once this project used one
    (2026-12-10): `regulad/win-vcam-rs` (the name is Parker's), whose
    crates, `win-vcam` and `win-vcam-source`, the measurement tooling and
    Koala take at a commit (`Cargo.toml`).
  - Window capture isn't a way in (2026-12-10): it would need the
    frontend's windows on the operator's own desktop, and "simply
    unacceptable to have an internal window visible at all."
  - The frontend relays to vMix over SRT (2026-12-11): vMix's inputs call
    it on loopback, as they call srtrelay in Parker's productions, and take
    the aligned streams from it, so nothing between them crosses the
    network. Parker first asked for the way in closest to vMix, a zero-copy
    GPU surface if there was one, and vMix has none (Ways into vMix). A
    virtual camera was the other way in still standing, and vMix's output
    kept virtual cameras together a little better than SRT inputs,
    dropping no frames. But Replay, which productions are on vMix for,
    recorded the cameras apart, while vMix's output of the same cameras, at
    the same time, kept them within a frame. Over SRT, Replay kept its
    cameras within a frame in most runs, and otherwise held a camera's
    offset steady through the run (What the measurements found). SRT
    carries each stream's audio too, though vMix doesn't hold SRT inputs'
    audio together as it holds their video (also there).
  - The frontend calls its sources, as Parker decided: it takes the place
    of vMix's inputs, which called srtrelay in his productions, and vMix's
    inputs call the frontend instead. The operator enters the sources in its
    UI, and it tells them how to point each receiver at its synchronized
    stream, both in the fields of vMix's SRT input rather than as URLs, as
    Parker decided (vMix's help, "SRT Input"): a source is a Hostname, a
    Port and a Stream ID, and a receiver is told its Stream Type,
    `SRT (Caller)`, those three, the Stream ID being the source's Relay
    Stream ID (below), and its Latency, the frontend's own on loopback,
    which has to match at both ends, as vMix's help says. Toward
    its sources, the frontend sets no SRT latency of its own: the clock
    slide is the margin. SRT's latency is its window for resending lost
    packets, which live mode, the only mode `datarhei/gosrt` speaks, always
    has: its handshake refuses a peer without timestamp-based delivery and
    too-late packet drop (`dial.go`). The larger of the two ends' latencies
    wins, so a source's end sets it, and the frontend takes the library's
    default, 120 ms. Each source shows its delay beside the clock slide, in
    the slide's sign (`aligned: delay of -1.6 s`), so the operator sees
    which delays the slide covers. That delay includes SRT's latency, since
    srtrelay times a packet as SRT hands it over. After it comes how many
    receivers play the source (`; 2 callers connected`), as Parker asked,
    by srtrelay's count of the stream's clients: callers, as vMix's SRT
    input names its Stream Type. A clock slide entered but not yet applied
    says so beside its field, in bold, as Parker asked, since only
    Start/Restart applies it. srtrelay only listens, so
    the caller is the frontend's own: it dials each source with
    `datarhei/gosrt`, srtrelay's SRT library, and
    hands the connection to srtrelay's `Server.Handle` (`srt/server.go`) as
    a publisher of a local stream, so that srtrelay's own publishing path
    aligns it. vMix's inputs play the local streams from the same server,
    on `127.0.0.1` at port 1337, srtrelay's default (IANA assigns SRT no
    port), with a Latency of 120 ms, SRT's default, which loopback needs no
    more than, as Parker decided. Its SRT support matches or exceeds
    upstream srtrelay's (`README.md`), and like srtrelay, it doesn't
    support SRT's encryption, as Parker decided.
  - Each source has a name, which is `cam1`, `cam2`, and so on, by its slot,
    unless the operator gives it one, as Parker decided: an empty name
    shows its slot's as a placeholder, and Start/Restart fills it in
    (`settings.DefaultName`). The window shows two stream IDs, as Parker
    asked, so that neither is taken for the other: the Source Stream ID,
    which the frontend calls the source with, and which sources on
    different hosts may share, and the Relay Stream ID, which vMix's input
    plays it with. The name sets the Relay Stream ID, as `play/<name>`
    (`engine.RelayStreamID`), and the operator doesn't edit it apart from
    the name, as Parker decided.
  - The frontend has a document open, as Parker asked: a sources file, or
    Untitled. A sources file holds the clock slide and the sources, as
    Parker decided, in TOML, with the extension `.srtsf.toml`, which Parker
    chose (`settings.Extension`). The File menu has New, Open, Save, Save
    As and Quit, and the title bar names the open document, marked with `*`
    while the window shows other than it holds.
    - The frontend opens the document that was open when it last closed,
      as Parker decided, and starts its sources, without showing its
      window, as Parker asked. Open starts the opened file's sources the
      same way, and New stops them, as Parker decided.
    <!-- LTeX: rules-=SAVE_SAFE -->
    - Start/Restart saves where the open document is kept: its file, or
      `settings.toml` for Untitled, so that an operator who never uses File
      keeps the sources there. Save and Save As write without running, and
      Save asks for a file while Untitled is open, as Save As does.
    <!-- LTeX: rules#=SAVE_SAFE -->
    - New, Open and Quit ask to save the changes they'd lose; New and Open
      ask for Untitled's sources too, which only `settings.toml` holds. The
      quit that closing vMix sends (`--quit`) asks nothing, since nobody may
      be there to answer, and drops them, as the end of Windows' session
      does (Diagnostics).
  - In the Tools menu, Adopt SRT callers takes the SRT inputs of a vMix
    preset whose Stream Type is Caller, as Parker asked, into a new sources
    file: `<name>.srtsf.toml` beside `<name>.vmix`, asking before it
    replaces one, at New's clock slide, as Parker decided. It adds a source
    for each distinct Hostname, Port and Stream ID, named by its slot, and
    points each input at the relay: `127.0.0.1`, port 1337, its source's
    Relay Stream ID and a Latency of 120. It saves the sources file, then
    the preset, keeping the one it replaced beside it as `<name>.bak.vmix`,
    then opens the sources file and starts its sources, as Parker decided
    (`adopt.go`, `vmix.Adopt`).
    - Listeners and rendezvous inputs, inputs with a passphrase and inputs
      that already call the relay stay as they are, as does every byte of
      the preset but those it points elsewhere. A new source never takes
      the name of a Relay Stream ID that an input already calls, which
      would put another camera on that input.
    - Nothing changes while vMix has the preset open, as Parker asked,
      since vMix would save its own copy over it. vMix doesn't keep a
      preset's file open (Pitfalls, below), so the frontend asks vMix's API
      on port 8088 which preset it has loaded, and refuses while vMix runs
      and its API doesn't answer, too, as Parker decided
      (`vmix.CheckNotOpen`).
    - An input's latency toward its source isn't carried over: the
      frontend calls sources with the library's default, as above.
  - The named pipe is `\\.\pipe\srtrelay-sync-frontend` (2026-12-11), and
    it publishes only the time. A client that connects stays connected, and
    reads one line of ASCII after another, as Parker decided: this
    computer's time, as ChronoTV's status bar writes it, with the clock
    slide after its `Z` (ChronoTV's AGENTS.md, "The clock slide"), as
    `2026-12-12 05:04:48.942Z-2s`. That reads as when the frames the
    frontend is handing vMix were rendered: 2 s before 05:04:48.942. How
    often a line comes, and how long a client may go without reading before
    it's disconnected, are `lineInterval` and `writeTimeout` in
    `internal/pipe`. The pipe accepts no connection from the network, and
    the frontend refuses to start while another program holds its name.
- **What else it feeds:** another project reads the time stamp of the video
  being played into vMix from the named pipe, and annotates gameplay clips
  with it, as Parker described it. The pipe gives when the frames going
  into vMix were rendered: vMix shows them later, by its input's SRT
  latency and decoding.
  The pipe is an interface other programs depend on: a release that
  changes what it writes says so in its notes.
- **Versions are release dates,** as Parker decided, though the pipe is
  an interface: `YYYY.M.D`, and `YYYY.M.D_1` and so on for a later release
  on the same day, tagged without a `v`. The version is the
  `ProductVersion` of the frontend's version resource
  (`cmd/srtrelay-sync-frontend/winres/winres.json`), whose other versions
  `winres_test.go` holds to it, and the installer takes it from the
  program it packages.
- **Platform:** Windows 11 on x64, at the x86-64-v3 level (`GOAMD64=v3`),
  as ChronoTV's target. vMix runs on Windows only.

## The frontend's code

- **The Go module is at the repository's root** (`go.mod`):
  - `cmd/srtrelay-sync-frontend` is the tray application: its window and
    tray icon (`app.go`), its File menu (`document.go`), its Tools menu
    (`adopt.go`), each source's status line (`status.go`), the icons it
    loads from its resources (`icons.go`), and its start (`main.go`).
    `icons/` draws the icons, as a program of its own.
  - `internal/engine` runs srtrelay's server on loopback, with its
    alignment on, and a caller for each source.
  - `internal/pipe` is the named pipe.
  - `internal/settings` keeps documents, in sources files, and
    `settings.toml` in `%LOCALAPPDATA%\srtrelay-sync-frontend`, where the
    log is too (`log.txt`, and the last run's `log.old.txt`), and what Go
    writes as the frontend crashes (`crash.txt`, and the last run's
    `crash.old.txt`). `settings.toml` names the file open when the frontend
    last closed, and holds Untitled at its top level, where the sources were
    before the frontend opened files.
  - `internal/vmix` reads vMix's presets' SRT inputs, points them
    elsewhere, and asks vMix's API which preset it has loaded.
  - `internal/files` writes a file whole, through a file beside it.
  - `internal/diagnostics` reports to Sentry (The frontend's diagnostics,
    below).
- **Build it** with `go generate ./...`, then
  `go build -ldflags "-H windowsgui" ./cmd/srtrelay-sync-frontend`, with
  `GOAMD64=v3`, as CI does (`.github/workflows/check.yml`). `go generate`
  draws the icons (below), then builds them, the manifest walk needs
  (Common Controls 6, per-monitor DPI awareness) and the version resource,
  from `winres/winres.json`, with `go-winres`, a tool of `go.mod`, into
  `rsrc_windows_amd64.syso`, which git ignores. Such a build sends nothing:
  only the installer's builder builds the DSN in (Diagnostics, below).
- **The icon is Font Awesome Free's `arrow-down-up-lock`,** as Parker chose
  it, under CC BY 4.0: `README.md` gives the attribution, and the window's
  footer links it. `icons/arrow-down-up-lock.svg` is Font Awesome's file
  byte for byte, at the commit `icons/main.go` names, which the whitespace
  hooks leave alone (`.pre-commit-config.yaml`). `icons/` draws it in a
  color for the program and one for each state of the sources:
  - An ICO file each, of every size Windows may show an icon at, into
    `winres/`, which git ignores. The program loads them from its resources
    by their IDs in `winres.json`, and Windows picks the size for each place
    and scale. The program doesn't draw them itself, since walk scales an
    icon made from an image to any DPI but the one it was made for
    (`iconcache.go`).
  - `icons/app.svg`, which `README.md` shows: the one file `go generate`
    writes that git keeps, since GitHub shows only what's committed. CI
    fails where it isn't what `go generate` writes.
- **One copy runs on the computer,** as Parker decided, since a second
  couldn't take the SRT port. A copy that finds the named event
  `Local\srtrelay-sync-frontend.show` already made signals it and exits,
  which opens the running copy's window; with `--start`, as the vMix task
  runs it, it exits without signaling. Then the mutex
  `Global\srtrelay-sync-frontend`: a copy that finds it held, by a copy in
  another user's session, says so and exits, or exits silently with
  `--start`. `--quit` signals `Local\srtrelay-sync-frontend.quit`. Then the
  pipe: `go-winio` creates its first instance only where no pipe of that
  name exists, so the frontend can't start while another program holds the
  name. `winres_test.go` holds `--start` and `--quit` to the custom
  actions' (`vmix.rs`).
- **A source later than the clock slide keeps playing,** as Parker asked:
  srtrelay keeps it aligned, `late`, so that each of its packets, due
  before it arrives, goes as it arrives, as close to the slide as it can,
  and holds them again once the source arrives in time. A source whose time
  stamps are ahead of this computer's clock, `ahead`, passes straight
  through, as Parker decided (`timesync/manager.go` on `sync`). Each one's
  status line says so, and the tray warns of it.
- **A source srtrelay refuses keeps its call.** The caller hands srtrelay
  the same call again, and hangs up only when a read from it fails, at
  Start/Restart, or as the frontend quits. srtrelay's `Server.Handle` closes
  the connection it handled (`srt/server.go`), so the caller hands it one
  whose `Close` does nothing. Until it publishes the call again, the caller
  reads and discards it (`redialDelay`). srtrelay's publishing path ends
  only on a read's error, so a publication that ends before any read is one
  it refused: another publisher holds the name.
- **The clock slide goes back an hour at most** (`engine.MaxSlide`), as
  ChronoTV's does, as Parker decided. srtrelay holds every source's packets
  for the slide's length, so a slide that long takes gigabytes of memory.
- **Pitfalls:**
  - vMix doesn't keep a preset's file open once it has loaded it. With a
    preset loaded, which its API named, an exclusive open of the file
    succeeded, and Restart Manager (`RmGetList`) listed nothing holding it
    (vMix 30.0.0.38). So only its API says which preset it has loaded.
  - A preset is rewritten in place, never through `encoding/xml`'s
    encoder, which would write the whole file anew: `vmix.Rewrite` changes
    the values of the attributes it sets and the hostname, and copies every
    other byte. Rewriting Parker's presets with their own values gave them
    back byte for byte.
  - A `FileDialog` of walk sets no default extension, and `ShowSave` asks
    before replacing only the file as typed, so Save As adds `.srtsf.toml`
    and asks itself before replacing that.
  - `datarhei/gosrt` binds its listener with `SO_REUSEADDR`
    (`net_windows.go`), with which Windows lets it bind a port that another
    socket holds. So the engine binds the port once without it first,
    which fails there.
  - `datarhei/gosrt` before v0.13.0 hands a caller's packets over too
    early (`datarhei/gosrt#166`): it times them from when it began dialing,
    as if the source's clock had started then. Against sources 0, 20, 70
    and 200 ms away, v0.9.0's callers read delays of 980, 979, 962 and
    1093 ms, and v0.13.0's 987 to 999, 1020 to 1027, 1071 to 1074 and
    1193 to 1196 ms. So v0.9.0 left SRT almost no time to resend a lost
    packet from the source 70 ms away. srtrelay's `sync` pins v0.9.0,
    so `go.mod` requires a later one itself, which Go builds srtrelay's
    packages with too.
  - A `MainWindow` of `tailscale/walk` shows its toolbar, though it has no
    buttons, over the top of the window, and Tab doesn't move between its
    controls (`tailscale/walk#134`). `app.go` hides the toolbar with
    `ShowWindow`, since walk's `SetVisible` compares with
    `IsWindowVisible`, which is false while the window is hidden. It runs
    `IsDialogMessage` from a pre-translate handler, and stacks each
    container's controls in the order walk made them, since walk stacks
    them the other way around, and Tab follows the stacking.
  - A message that `IsDialogMessage` handled skips walk's post-dispatch,
    where walk lays out what the message's handlers changed, so the
    handler runs the window's `OnPostDispatch` itself, as walk's own
    dialogs do (`DefaultModalPreTranslate`). Without it, the rows that `+`
    makes are never laid out, and don't show.
  - A walk form disposed after `Application.Exit` panics, sending on a
    closed channel: `Exit` cancels walk's context, on which the form's
    layout goroutine closes the channel that `FormBase.Dispose` sends to
    (`startLayoutPerformer` in walk's `layout.go`). A main window that walk
    closes is disposed before walk calls `Exit` (`MainWindow.WndProc`), but
    the frontend's window hides rather than close, so the frontend leaves it
    for Windows to destroy as the process exits. Disposed after the message
    loop had ended, it crashed every quit, once the tray icon had gone.
  - A walk `Label` of several lines is sized too short, and clipped: a
    `TextLabel` takes the width its layout gives it, and the height its text
    needs, so a source's status wraps rather than widening the grid.
  - A `TextLabel` is never narrower than its widest line unwrapped, unless
    its `MinSize` sets a width (`textLabelLayoutItem.MinSize`, which
    measures the text at that width, and each line whole at 0). So the
    window's instructions set the sources' grid's width: without it, they'd
    keep the window 1632 pixels wide at 96 DPI, whatever its `Size`.
  - `go-winio` closes the server's end of a pipe without disconnecting it,
    so a client still reads what was written before the frontend closed the
    connection (`go-winio` 0.6.4).
  <!-- LTeX: rules-=A_INFINITIVE -->
  - A pipe's buffers are 0 bytes unless its `PipeConfig` sets them, and a
    write to it then waits until its client reads it, which `writeTimeout`
    relies on (`pipe_test.go`, `TestServe`).
  <!-- LTeX: rules#=A_INFINITIVE -->
  - Font Awesome's path runs past its `viewBox`: the lock's body ends 32
    units below it. An SVG shown as an image shows only its `viewBox`, so
    `icons/` measures where the path is inked, centers the icons on that,
    and gives `app.svg` that as its `viewBox`.

## Diagnostics

The installer's own diagnostics are under The installer, below.

- **The frontend reports to Sentry as ChronoTV's plugin does,** as Parker
  decided: its crashes, its errors, its usage, this computer and its clock,
  which `PRIVACY.md` describes for the operator, through `sentry-go`, in
  `internal/diagnostics`, to the Sentry project that `regulad/homelab`'s
  `tofu/sentry` makes for it.
  - Only a release sends anything, as ChronoTV's does. The DSN is in the
    source (`project`), and the installer's builder builds it in for a tag's
    build on GitHub, and for a trial, with
    `SRTRELAY_SYNC_FRONTEND_DIAGNOSTICS=1` in its environment (`dsns`). The
    builder sets `diagnostics.dsns` with `-X`, and `diagnostics.environment`
    to `production` for a tag's build (`frontend_ldflags`).
    `DO_NOT_TRACK` turns it off.
  - Events name the release as the installer's do, from the version
    resource and the commit Go's build records.
  - The builder builds with `-trimpath`, so a frame names its file by the
    module path, `github.com/regulad/srtrelay-sync-frontend/`, through
    which Sentry's code mappings link it to the repository.
- **Nothing it sends identifies the operator.** The user is `anonymous`,
  and `scrub` clears `server_name`, which sentry-go fills with the
  computer's name. Sentry's logs and metrics, which carry that name too,
  stay off. The frontend's own log records go with their messages, an error
  as an event and anything at Info or Warn as a breadcrumb, and with only
  their attributes that are numbers, durations or booleans, since its
  strings and errors hold paths, hosts, and stream IDs (`Handler`). So a
  message the frontend logs is constant text, and what varies goes in its
  attributes. A record is the frontend's by the function that made it,
  which `caller` finds with `runtime.CallersFrames`, as slog's own
  `Record.Source` does: `runtime.FuncForPC` named `log/slog.Default` for a
  call to `slog.Info` that the compiler had inlined, so that the record
  never went. srtrelay's records stay in the log, since it formats
  addresses into some of its messages, but for its clock check's
  (`timesync.CheckClock`), which set the `clock` context and tags.
- **Its usage statistics are transactions,** as a workaround for
  <https://github.com/getsentry/sentry-go/issues/360>: sentry-go has no
  sessions (release health), which ChronoTV's plugin sends through
  sentry-native. Each is one transaction, which ends with a status and
  holds its counts in its data:
  - `run` (`app.run`), each run, which `runApp` ends once the window is
    made rather than as the frontend quits, so that a run is counted
    however it ends, a crash or a killed process included. It says whether
    the run before crashed.
  - `sources` (`relay.sources`), each run of the sources, from
    Start/Restart to their stop, with each source's counts from the engine
    (`engine.Usage`) and the pipe's clients (`pipe.Clients`).
  - `adopt` (`vmix.adopt`), each adoption, with why each input it left
    alone was left (`vmix.Skipped`).
- **The end of Windows' session ends the run,** as Parker decided, so that
  the sources' transaction is sent: Windows sends `WM_ENDSESSION` to the
  frontend's window as the session ends, and Restart Manager as it closes
  the frontend (`ENDSESSION_CLOSEAPP`). While handling it, `endSession`
  stops the sources, sends what diagnostics hold, and then quits, dropping
  edits the window hasn't saved, since Microsoft's docs for the message
  say the session "can end any time after all applications have returned
  from processing this message." walk handles neither that nor
  `WM_QUERYENDSESSION`, whose `DefWindowProc` answers TRUE, so `app.go`
  subclasses the window's procedure, as walk subclasses the windows of
  system classes. Sent to the frontend on its hidden desktop as Restart
  Manager sends them, the two messages took 6 to 9 ms and 1 to 2 ms to
  answer, the transaction arrived, and the frontend quit by itself.
- **A crash is reported at the next start.** Go writes what it prints as
  the frontend crashes to `crash.txt` (`debug.SetCrashOutput`), which each
  start moves to `crash.old.txt`, and reports where it isn't blank: the
  crashing goroutine's stack, read with `maruel/panicparse`, timed at the
  file's last write. A panic's value goes only where it's a runtime error,
  since another may hold anything (`crashMessage`). Frames of `main` and of
  the module's own packages are in-app (`ours`).
- **A panic stops only its task,** as ChronoTV's guard does, as Parker
  decided: every goroutine the frontend starts defers `diagnostics.Recover`,
  which logs and reports the panic, then tells the task's owner. A caller
  that panics leaves its source stopped, with an error that says
  Start/Restart calls it again, and its `sources` transaction ends as an
  internal error. A panic on walk's thread, the window's, still crashes the
  frontend.

## The installer

- **`installer/` builds the MSI** on `regulad/fe-msi-kit`, as ChronoTV's
  builder does, and its docs say what each table holds:
  `cargo run --locked -p srtrelay-sync-frontend-msi` builds the frontend as
  CI does, then the custom actions, and writes
  `target\msi\srtrelay-sync-frontend-<version>-x64.msi`. It needs the
  submodule `third_party/sentry-native` (not its own submodules), CMake,
  LLVM for `bindgen`, and cargo-about 0.9.3 on `PATH`, as CI fetches it
  (`.github/workflows/check.yml`), which builds and tests the MSI, unsigned.
  `main.rs` holds the tables, `ui.rs` the pages, `license.rs` the License
  and Privacy pages' text, and `notices.rs` `THIRD-PARTY-NOTICES.txt`.
- **winget's manifests are `Regulad.srtrelay-sync-frontend`'s,** which
  30rock's depend on: `cargo run --locked -p srtrelay-sync-frontend-msi --
  winget --msi <MSI> --url <URL>` writes them for a package, as 30rock's and
  ChronoTV's builders do, with the version its `SrtrelaySyncFrontendVersion`
  records (`_1` as `.1`) and the privacy policy as of the tag. They have no
  dependencies: the custom actions link the C runtime in, and the frontend is
  a Go program. Releases carry them; nothing here submits them to
  `microsoft/winget-pkgs`.
- **It installs per machine,** into `C:\Program Files\srtrelay-sync-frontend`:
  the frontend, `LICENSE.md`, `PRIVACY.md` and `THIRD-PARTY-NOTICES.txt`,
  with a shortcut in the Start menu. Its pages are License, Privacy, Clock,
  vMix, then Install, and Done opens the frontend after an installation or an
  upgrade where its checkbox is ticked. A newer version replaces an older one, and an
  older one refuses to install over a newer. It refuses an Arm PC and a
  processor without AVX2 (`CheckProcessor`), and leaves
  `%LOCALAPPDATA%\srtrelay-sync-frontend` alone.
- **The custom actions** are `crates/srtrelay-sync-frontend-msi-ca`, with
  the clock check (`crates/srtrelay-sync-frontend-timesync`) and the
  diagnostics (`crates/srtrelay-sync-frontend-diagnostics`): ChronoTV's,
  less what checks for OBS and the Visual C++ runtime. The DLL links the C
  runtime in, so the frontend, a Go program, needs no runtime installed.
  Each crate's docs say what it took from ChronoTV's, and what it changed.
- **A running copy quits first.** `QuitFrontend`, an immediate action just
  before `InstallValidate`, sets `Local\srtrelay-sync-frontend.quit`, as
  `--quit` does, and waits up to 15 s for the copies in the installing user's
  session (`frontend.rs`), which drop edits the window hasn't saved. Windows
  Installer runs an immediate action in that session, as `QuitFrontend`'s
  log line showed, run as the user, through the pages and without them
  (Windows 11 build 26300, in Windows Sandbox). So
  Windows Installer finds no file in use, which `fe-msi-kit`'s pages have no
  dialog for. Restart Manager asks a program to close as a shutdown does,
  with `WM_QUERYENDSESSION` and `WM_ENDSESSION`, which the frontend handles
  (Diagnostics), but without those dialogs Windows Installer replaces a
  file in use at the next restart instead. A copy
  in another user's session
  is left alone. `winres_test.go` holds the event's name, and the builder's
  tests the file's, to the custom action's.
- **The vMix tasks** (Scope, above) are `vmix.rs`'s, in the custom actions,
  which say how each is made, with `scheduler.rs` registering them through
  Task Scheduler's COM interfaces, which the `windows` crate binds and
  `windows-sys` doesn't:
  - `CheckVMix` finds vMix before the pages, and unticks each choice that
    `ApplyVMix` last recorded unticked, in
    `HKLM\SOFTWARE\srtrelay-sync-frontend`, as Parker decided: the pages run
    as the installing user, and a member of `Users` reads only the tasks it
    registered itself (Microsoft Learn, "Security Contexts for Tasks"). A
    recorded tick ticks nothing, so that `OPENWITHVMIX=""` on msiexec's
    command line wins. It runs in the execute sequence too, where
    the pages' sequence doesn't (`UILevel < 4`, as winget's silent upgrades
    run), so that those keep the operator's choices.
  - msiexec's `/f` ignores properties on its command line (Microsoft Learn,
    "Command-Line Options"), so a silent repair that changes a choice is
    `/i` with `REINSTALL=ALL`, as the sandbox's is.
  - `ApplyVMix`, deferred, last before `InstallFinalize` with the clock's,
    takes the choices and the frontend's path from `SetApplyVMix`, and finds
    vMix again itself. `RemoveVMix` and `DisableAuditing` run on removal,
    not an upgrade's.
  - Task Scheduler's defaults would stop the frontend after 72 hours, run it
    below normal priority and stop it on battery, so the task sets each.
- **Diagnostics:** the custom actions report to a Sentry project of their
  own, `srtrelay-sync-frontend-installer`, where their DSN is built in, as
  the frontend's is (Diagnostics): for a tag's build on GitHub, and for a
  trial (`SRTRELAY_SYNC_FRONTEND_DSNS`, which the builder gives `rustc`).
  Any other build sends nothing, and `DO_NOT_TRACK` turns it off
  (`PRIVACY.md`). Events name the release
  `srtrelay-sync-frontend@<version>`, with `+<commit>` and the environment
  `development` for any build but a tag's on GitHub, whose environment is
  `production`. The frontend's own diagnostics are above (Diagnostics).
- **The notices** are cargo-about's for the custom actions' crates
  (`about.toml`), the C that sentry-native compiles in, go-licenses' for the
  frontend's Go modules (a tool of `go.mod`), Go's own license, and Font
  Awesome's for the icon. The builder fails on any module go-licenses can't
  name a license for, unless `GO_CLARIFIED` in `notices.rs` names it and the
  text it checked. `github.com/Showmax/go-fqdn` and
  `github.com/benburkert/openpgp/aes/keywrap`, through `datarhei/gosrt`,
  need it: the one's `LICENSE` is Apache-2.0's short notice, and the other's
  license is in its source's header.
- **MSBuild's file tracker can't write a log past `MAX_PATH`** (error
  FTK1011). Under the custom actions' release build's `--target` folder, in
  GitHub's checkout, the logs of CMake's compiler checks for sentry-native
  passed it, so the diagnostics' `build.rs` turns tracking off, which only
  an incremental build uses.
- **`test/sandbox/run.ps1` tests the MSI** in a fresh Windows Sandbox, out
  of sight, as ChronoTV's does: through its pages and Done's checkbox, then a
  repair and a removal while the frontend runs. Its stand-in for vMix is a
  copy of `PING.EXE` named `vMix64.exe`, with vMix's uninstall entry, whose
  start and exit have to open and close the frontend through the tasks.
  With `-From`, an older MSI, it upgrades that one, and checks that the
  older refuses to install over the newer. Its help says how. The MSI it
  installs has to be named as the builder names it, since it reads the
  version from the name. `screenshots.ps1` beside it takes the installer's
  screenshots (Screenshots, below), and both share `host.ps1` on the host
  and `guest.ps1` in the sandbox.
- **`.github/workflows/build.yml` builds, signs and releases it,** as
  ChronoTV's does, as Parker decided:
  - Building and signing are separate jobs, and only the signing jobs reach
    Azure Artifact Signing. They sign the frontend and the custom actions'
    DLL before the builder packages them (`--no-build`), then the MSI, and
    check every signature, the MSI's files' included.
  - A tag signs from the `release` environment, and a run started by hand
    from `testing`, with a test certificate that Windows doesn't trust.
    `regulad/homelab` manages both, their secrets, and the refs each admits.
  - A tag is a release's date, without a `v`, and annotated: its message is
    the release's notes. Its run fails unless the tag is the frontend's
    version, and publishes a GitHub release with the MSI and winget's
    manifests for it, which a job of their own writes. It also uploads
    the custom actions' DLL and PDB to Sentry, and makes the release there,
    with its commits and a `deploy` (Sentry's term) to `production`.
  - The jobs that compile read `check.yml`'s caches, under one key
    (`shared-key`), and save none.

## Screenshots

- **`screenshots/` holds what `test/screenshots/screenshots.ps1` takes,**
  and the installer's pages (the last bullet), committed at the repository's
  root, as ChronoTV's are: the README shows `window-running.png`,
  `vmix-output-direct.png` beside `vmix-output-relayed.png`, and
  `adopt-summary.png`, and pages elsewhere, such as a post on regulad.net,
  use the rest. A change to what they show takes them again. The script's
  help says what it does, step by step.
- **It takes them from a real adoption,** and fails, copying nothing, where
  a step doesn't do what it should. Three of ChronoTV's test publishers run
  in WSL, through Podman, on ports 9001 to 9003, which must be free. vMix's
  inputs call them at WSL's address, the one Windows reaches them on over
  UDP. The frontend adopts the preset that vMix saved of those inputs
  (`SavePreset`), and vMix then opens the adopted preset.
- **The publishers' packets leave them 20, 70 and 200 ms late,** what
  networks' latencies might be, as Parker chose, so that vMix calling them
  shows them apart, and the frontend then lines them up. The delay is
  netem's, which `tc` sets from netshoot's image, in a container that
  shares the publisher's network namespace and holds `CAP_NET_ADMIN`
  there: rootless, the kernel loading `sch_netem` as `tc` asks for it.
- **It runs out of sight on Parker's own profile,** not in a sandbox, as
  Parker decided: vMix through `start-vmix.ps1`, and the frontend on the
  desktop `srtrelay-sync-frontend-shots`, its `settings.toml` and logs
  backed up beside themselves (`.screenshots-backup`) and put back. So it
  shows no file dialog, which would show the profile's folders.
- **vMix's output comes from its `Snapshot` function,** once each tile shows
  more than one color: vMix's own previews come out solid blue under
  `PrintWindow`.
- **The frontend's windows come from `PrintWindow`,** with
  `PW_RENDERFULLCONTENT`, called by a helper on their desktop (`shots.ps1`,
  through `test/measure/ui/invoke-helper.ps1`) whose thread is per-monitor
  DPI aware. A window's rectangle includes the borders that only take the
  pointer, which come out black, so each picture is cut to the frame DWM
  gives (`DWMWA_EXTENDED_FRAME_BOUNDS`), which it gives on a desktop that
  nothing shows too. A window there draws inactive, so the helper sends
  `WM_NCACTIVATE`, and hides keyboard cues with `WM_CHANGEUISTATE`, as
  ChronoTV's screenshots do.
- **The installer's pages come from `test/sandbox/screenshots.ps1`,** in a
  fresh Windows Sandbox, as ChronoTV's do: `installer-clock.png`,
  `installer-vmix.png`, `installer-done.png` and
  `installer-maintenance.png`. Its `shots.ps1` installs the MSI through its
  pages beside `install.ps1`'s stand-in for vMix, and opens setup again once
  the clock passes the check, so that Repair shows the clock's settings as
  sufficient. Each page is copied from the sandbox's own screen, which the
  sandbox draws even while nothing shows its window, brought to the front
  and without keyboard cues (`Save-Window` in `guest.ps1`, ChronoTV's).
  Everything in the sandbox runs elevated, so Install shows no UAC shield.

## What the streams carry

ChronoTV's AGENTS.md defines it; this file doesn't restate it.

- **Any sender's stamps are taken,** not only ChronoTV's, and `README.md`
  names ChronoTV as one publisher rather than a requirement, as Parker
  determined, ST 0604 being a standard. srtrelay's `misb` package reads the
  Precision Time Stamp in H.264 or HEVC and takes it as MISP time, so a
  sender that writes UTC there is read off by `misb.MISPOffset`.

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
  (`dmf-mxl/mxl`, `lib/include/mxl/time.h`) is the oracle.
- **A constant of the contract** comes from srtrelay's `misb` package, which
  the frontend builds in, and is never restated here: its `MISPOffset`, how
  far MISP time runs ahead of UTC, changes with each leap second. ChronoTV's
  crates hold the contract's own constants.
- **How closely two publishers agree** is set by each machine's clock.
  ChronoTV's installer has Windows Time poll `time.cloudflare.com` every
  64 s; over internet NTP, a machine's offset is uncertain by up to half its
  round trip, 8.2 ms on Parker's machine (2026-12-08).
- **The frontend hands vMix every stream's frame `n - L` together,** `L`
  being the clock slide's length in frames, and vMix shows them when it
  next renders.

## Ways into vMix

By vMix's help (version 29's, the newest online, read 2026-12-09). None of
them is a shared texture: the help names no Spout, which users on its forum
asked for in 2018 and 2024, and no SDK.

- **A window, dropped** (Parker's decisions, above). `Local Desktop Capture`
  takes one by Windows Graphics Capture (its default), DWM or GDI. The first
  two are the only way in that stays on the GPU, and work from what Windows'
  compositor (DWM) composes, which is only the desktop on screen: a window
  on a desktop that nothing shows has no frame in DWM. FFmpeg 9.1's
  `gfxcapture` (Windows Graphics Capture) found `ffplay`'s window on one
  but failed to set up (`Failed to get valid window rect`), and captured
  the visible monitor at once (2026-12-10). So the frontend's windows
  would have to be on the operator's desktop, if behind vMix or on another
  display, as vMix's help says its capture allows.
- **A camera,** "supported Video Capture Devices," which a virtual camera
  would be. Windows 11's (`MFCreateVirtualCamera`) needs no driver. Frames
  are in system memory. Koala's virtual camera (`docs/virtual-camera.md` in
  `regulad/Koala`) found that DirectShow apps list such a camera by its name
  followed by `(Windows Virtual Camera)`, and that Windows converted its
  NV12 to YUY2 for FFmpeg's DirectShow input. Replay records such cameras
  apart (What the measurements found).
- **OMT or NDI,** through each one's codec and the network stack.
- **SRT or MPEG-TS,** which vMix decodes itself, with a `Latency` and a
  `Decoder Delay` on each input. The frontend's way in: it relays to vMix's
  inputs (Parker's decisions, above).

## Measuring vMix

The first work is to measure which way in keeps several inputs' frames
together, in vMix's output and in Replay, and their audio with them. Parker
confirmed the order (2026-12-09): SRT on loopback first, the baseline, which
takes nothing to build, then window capture, then a virtual camera. Then he
asked that audio count too (2026-12-09). A window or a camera carries none,
so either would need an audio path of its own, kept in step apart from the
video. OMT carries both, but in a codec of its own, so the frontend would
decode every stream for it, and it isn't a GPU path. Parker left the next
step to the agent (2026-12-09), and OMT was measured next, as a test of
whether a path that carries audio beside each frame does better. Window
capture was then dropped (2026-12-10, above), so a virtual camera was
measured next, video alone. Replay recorded virtual cameras apart, though
vMix's output kept them together, so the frontend relays to vMix over SRT
(Parker's decisions, above).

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
- **The audio marks:** each input's audio is its own, silent but for a tone
  at 1 kHz that starts exactly with one of its frames in every 60, each
  input's 60 / count frames after the one before it. The tone of input `i`
  lasts `20 + 5i` ms, so in a mix of every input, a mark's length names its
  input.
  `audio-marks.ps1` makes them (`aevalsrc`), finds where each starts and
  ends, to the sample (`silencedetect`), and pairs it with the frame of its
  input that shows the same number: how far each input's audio is from its
  video, and from the other inputs' audio, and each time it moved (a step).
  Checked 2026-12-09: through x264 and AAC, FFmpeg's SRT and its decoder,
  four inputs' marks were within 0.1 ms of each other and of their video,
  and through vMix's mix too, a 20 ms tone measured 20.0 or 20.1 ms. A
  mark's place in the cycle named its input until vMix moved OMT inputs'
  audio by more than half the 15 frames between them.
- **Both readers take a file's own timestamps** (`-copyts`). FFmpeg
  otherwise counts each stream from its own start, and in MPEG-TS, AAC's
  priming starts the audio 1024 samples (21.3 ms) before the video.
- **The scripts,** in `test/measure/`, each with its use in its help:
  `measure-output.ps1` measures vMix's output from start to finish, over
  SRT (the baseline), OMT or virtual cameras, and `measure-replay.ps1`
  Replay, over the same three (`-Transport`), and with `-CaptureOutput`,
  vMix's output beside it. `send-srt.ps1` sends the numbered frames to
  several SRT inputs, encoded once, from one FFmpeg, `send-omt.ps1` to
  several OMT sources, from `omt-send`, and
  `send-vcam.ps1` to several virtual cameras, from `vcam-send` (below).
  `vcam.ps1` installs the cameras' media source. `read-tiles.ps1` reads a
  recording's tiles back, with the spreads, each tile's lag, and its repeats
  and skips, and `read-sends.ps1` reads a sender's log of its sends.
  `start-vmix.ps1` and `stop-vmix.ps1` start and stop vMix, and
  `vmix.psm1` calls its API and writes its presets and the setting that
  chooses its audio devices. `audio-marks.ps1` makes and reads the audio
  marks, `beamdump.ps1` checks that beamdump's service has the speaker
  that plays nowhere attached, and what a process plays to (below), and
  `ui/` holds the helpers that work vMix's windows.
- **The senders are Rust,** in the Cargo workspace at the repository's
  root, whose `rustfmt.toml` sets rustfmt's 120 columns, as Koala's and
  win-vcam-rs's. `paced-graph` (`test/measure/paced-graph`) is what they
  share: libavfilter makes their frames from their script's graph, through
  `ffmpeg-next`, and it hands each frame to every input's thread at the same
  instant, on the sender's clock, and logs each send.
  - **`omt-send`** (`test/measure/omt-send`) is the OMT sender, with that
    instant as the frame's OMT timestamp. It links libomt (Open Media
    Transport's C library, MIT, from `openmediatransport/libomtnet`'s
    binary release).
  - **`vcam-send`** (`test/measure/vcam-send`) makes virtual cameras of the
    measurement tooling's media source, on win-vcam, and writes each frame,
    in NV12, to every camera's shared memory, which the source makes once
    vMix starts the camera. DirectShow lists a camera as
    `<name> (Windows Virtual Camera)`. FFmpeg 9.1's DirectShow device list,
    which `send-vcam.ps1` reads for the cameras' paths, crashed as it
    exited (an access violation in `ntdll.dll`, in Windows' Application
    log) every time, with the cameras or without them, after printing the
    whole list: the crash is only logged.
  - **The media source** is `interposer_vcam_source.dll`, from
    `vcam-source` (`test/measure/vcam-source`): win-vcam-source under the
    tooling's own class, which `interposer-vcam` (`test/measure/vcam`)
    names, a crate of its own so that the DLL links neither FFmpeg nor
    libomt. Windows' camera service loads it as LocalService, so
    `vcam.ps1` installs it elevated, behind one UAC prompt: run it again
    after changing it or the win-vcam-rs commit, and with `-Uninstall` to
    remove it. Camera trials run with WSL as it is (Parker, 2026-12-10):
    if Koala's bugcheck 0x133 (win-vcam-rs's AGENTS.md) comes again, it's
    noted.

  `tools/libomt.ps1` and `tools/ffmpeg.ps1` fetch libomt and FFmpeg into
  `third_party/`, each a pinned release checked by its SHA-256, and
  `.cargo/config.toml` points the build at them. CI
  (`.github/workflows/check.yml`) runs both, then builds and tests the
  workspace, after the hooks.
- **vMix runs out of sight,** as the `hidden-desktop` skill describes, on
  the desktop `interposer-measure`: `hidden-desktop.ps1` holds the desktop
  code that the scripts dot-source. The files vMix rewrites in Parker's
  profile are `%APPDATA%\last.vmix`, its `user.config`, and the session
  files of his Replay sessions (`vmix-files.ps1` lists them, and says why).
  <!-- LTeX: rules-=SCENT_SENT -->
- **Its windows are worked from a helper on its desktop,** where a setting
  has no API: `ui/invoke-helper.ps1` starts a helper there and stops it
  however that ends, and the helper sends or posts window messages to vMix's
  controls. Input from outside can't reach a desktop that isn't shown, and
  `SwitchDesktop` would show it. `ui/window.ps1` says which messages vMix's
  controls answered. A window vMix has just opened can stay busy past a sent
  message's 5 s: with four virtual cameras attached, its Add Input window
  was busy for up to 11 s after the helper switched to its Instant Replay
  tab (vMix 30.0.0.38). So the helpers wait until a window answers
  (`Wait-Responsive`), and post that tab's notification rather than send it.
  <!-- LTeX: rules#=SCENT_SENT -->
- **vMix's API** answers on port 8088, which is why one vMix runs at a time.
  `AddInput` can't add an SRT input, so a measurement's inputs come from the
  preset `start-vmix.ps1` opens. In a preset, an SRT input is the element
  `<Input>` with `Type="10000"`, whose `StreamType` is 200 for a caller,
  201 for a listener (which binds every address, whatever host it names)
  and 202 for rendezvous (measured in vMix 30.0.0.38). Nor can it add an OMT
  input, which is `Type="4100"`, naming its source in `OMTAddress`
  (`HOSTNAME (name)`, as libomt's `omt_send_getaddress` gives it), as vMix
  saved inputs its Add Input window had added (`SavePreset`, 2026-12-09).
  That window lists every OMT source it finds on the network. Nor can it
  add a camera, which is `Type="5"` (vMix's state says `Capture`), naming
  its camera in `CapturePath`, the DirectShow moniker's name, which
  FFmpeg's DirectShow device list gives as its "Alternative name" and was
  the same for a camera's name in every run, and its mode in `Width`,
  `Height` and `FrameRate`, as vMix saved one `ui/add-camera.ps1` had added
  (2026-12-10). With its Video Format NV12 or YUY2, in a run each, vMix's
  snapshot of the camera was black, and with Default, in one run of two:
  presets keep Default, and the warm-up waits for every tile's number. An
  input shows black unless the preset sets its crop,
  `VideoShader_ClippingX2` and `VideoShader_ClippingY2`, to 1: one that's
  missing is 0. vMix's state names the preset before it lists every input
  of it, so `start-vmix.ps1` waits for both. It's the Trial edition, which
  has Pro's features.
- **The tiles** are layers of a color input that `AddInput` adds
  (`Colour|#FFFFFF`): `SetLayer` puts an input on a layer, and
  `SetLayer<N>Rectangle` places it, in pixels of the 1920x1080 output.
- **vMix's output is read from its External output,** whose DirectShow
  device, `vMix Video`, offers only 1280x720 at 59.94. A capture of it that
  falls behind holds up vMix's renderer, and so changes what it measures:
  `measure-output.ps1` says how, and how its capture avoids it. `quirc` can't
  read 720p frames as fast as they come, so they're recorded first. Its
  audio is `vMix Audio`, the master mix at 48 kHz in stereo, taken in the
  same DirectShow input as `vMix Video`, so that both are on one clock.
  `AudioOn` puts each input in the mix.
- **Nothing vMix plays is heard:** it also plays the mix to its "Master
  Output" and "Headphones" devices, Windows' default device unless they're
  set, and a run's marks were heard on Parker's (2026-12-09). So each
  measurement plays its Master Output to beamdump (`regulad/beamdump`, made
  for this on 2026-12-09), a USB speaker over USB/IP that drops what it's
  played, and its Headphones to none. beamdump's package installs it as a
  service that keeps the speaker attached while Windows runs, so a
  measurement attaches nothing, and fails unless the service runs and
  Windows shows its speaker (`Get-Beamdump`). The help gives no function
  that sets vMix's outputs. vMix 30.0.0.38 did (2026-12-10):
  - Its Settings window sets them, on its Audio Outputs page, where each
    one's list holds `Default Windows Playback Device`, `None` and every
    playback device. On OK, it asked "Restart vMix to apply changes?", and
    wrote every setting it had to `user.config`, these as
    `AudioBusSettingsXML` (`New-VMixAudioOutputSetting` says how).
  - So `start-vmix.ps1` writes that setting into `user.config` before vMix
    starts (`-Setting`), and `stop-vmix.ps1`'s restore takes it out.
  - vMix then played to beamdump alone from its first second, and without
    the setting, to Windows' default device. Each measurement checks which
    devices vMix holds an audio session on (`Assert-PlaysOnlyToBeamdump`)
    before any input's audio is on.
  - A camera run has no audio to play, so it plays both outputs to `None`,
    without beamdump, and checks that vMix holds no audio session at all.

  Windows moves its default playback devices to the speaker as it appears,
  and beamdump's service puts them back itself, as Parker decided
  (beamdump's AGENTS.md).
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
  - Each camera's file holds its audio beside its video, PCM (`pcm_dvd`) at
    48 kHz in stereo, both starting at 0.1 s. A virtual camera's file holds
    its video alone, from 0.1 s too (2026-12-11).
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

All on Parker's machine on 2026-12-09 unless dated, with vMix 30.0.0.38 at
1920x1080 and 59.94, four SRT inputs, 200 ms of SRT latency, the hardware
decoder off unless said otherwise, and 60 s a run.

- **With the sender calling, SRT keeps the inputs within a frame of each
  other.** Each input trailed the newest by 0 or 1 frame, mostly the same
  through a run, and which inputs trailed changed from run to run. That held
  where FFmpeg called vMix's inputs (two runs), and where vMix's inputs
  called srtrelay, as in Parker's productions (two runs). Each direct run
  was disturbed once: in one, the spread reached 8 frames for under a
  second; in the other, the output skipped 1 to 5 frames at a time for 13 s,
  with a spread of up to 2. Four more direct runs, with audio, stayed within
  a frame but for one frame of one run, and in the last two, every tile
  skipped a frame at once about 20 times.
- **With FFmpeg listening and vMix's inputs calling it,** the inputs came
  apart every few seconds. In a run with the hardware decoder on, the output
  skipped 10 or 11 frames every 4.6 to 4.9 s, and after each skip two inputs
  ran 12 or 13 frames behind for up to 31 frames. In one with it off, single
  inputs ran 13 or 14 frames behind for up to 396 frames. vMix's inputs
  called srtrelay without any of that, so it comes from FFmpeg's listener,
  and the scripts have FFmpeg call.
- **So SRT puts up to a frame between inputs that arrive together:** that's
  the bar for the other ways in.
- **Replay recorded the four SRT inputs within a frame of each other in four
  60 s runs of six,** with the sender calling. In the two runs of
  `measure-replay.ps1` before audio, every camera's frame matched the
  others' in one, and three cameras trailed the fourth by one frame
  throughout the other. Of four runs with audio, two matched, but for one
  frame in one. In the other two, two cameras trailed the others by 2 frames
  throughout one, and one camera by 7 frames throughout the other. Two 26 s
  runs with earlier versions of the scripts stayed within a frame. So
  Replay's recording mostly keeps the SRT baseline's spread, but not always.
- **vMix's output kept the SRT inputs' audio together in two runs of five.**
  In five 60 s runs of `measure-output.ps1`, the four inputs' audio stayed
  within 1.4 ms of each other throughout two. In each of the other three,
  one or two inputs' audio was 17.3 or 20.0 ms after the others': one
  input's from 14 s in, in one run; one input's from the start and
  another's from 11 s in, in another; one input's throughout, in the last.
  Each stayed there to the end, while its video didn't move.
  How far an input's audio followed its video in the output, 18 to 82 ms,
  moved with the output's own skips, and includes the paths of vMix's two
  DirectShow devices, which the capture can't tell apart.
- **Replay recorded the SRT inputs' audio together in one run of four.** In
  four 60 s runs of `measure-replay.ps1`, the four cameras' audio was
  within 0.1 ms of each other in one. In each of the other three, one or two
  cameras' audio was after the others' by the same amount throughout:
  30.0, 21.4 and 128.0 ms. The same cameras' video trailed too in the runs
  of 21.4 and 128.0 ms, by 2 and 7 frames (33.4 and 116.8 ms). A camera's
  audio in step was 1.3 to 17.2 ms ahead of its video, from run to run.
  The first run didn't record its files' own starts, though its
  session file gave every camera the same start; in the other three, every
  file started both streams at 0.1 s. 128.0 ms is six of AAC's frames of
  1024 samples (21.3 ms), and 21.4 ms about one.
- **So vMix doesn't hold SRT inputs' audio together as it holds their
  video:** in six runs of nine, in its output and in Replay alike, one or
  two inputs' audio stood 17 to 128 ms from the others', about a frame or
  more, and stayed there. It isn't the sender's pacing: in the last three
  runs of the output and the last two of Replay, one `lavfi` input made the
  video and every audio track, paced by one `-re`, and four of those five
  did it. The other ways in have that to beat for audio, as a frame for
  video.
- **OMT kept the inputs' frames within a frame of each other with vMix's
  "Increase Buffer Size" on, and not without it.** In four 60 s runs of
  `measure-output.ps1 -Transport OMT`, `omt-send`'s sends of each frame
  ended at most 14.9 ms apart (logged in three), so the spread is vMix's.
  With the buffer on (two runs), the inputs were together in 79.0 and
  97.2% of output frames and a frame apart in the rest, and the capture
  lost 1 and 29 of 3596 frames, as SRT's runs lost 0 to 35. With it off
  (two runs), they were together in 88.6 and 91.9%, a frame apart in 9.4
  and 7.8%, and 2 to 5 frames apart in the rest, and the capture lost 177
  and 298 frames: vMix's output dropped them, every tile at once.
- **vMix moves each OMT input's audio on its own, so OMT doesn't keep
  audio together better than SRT.** With the buffer on, an input's audio
  stepped 0 to 4 times a run, each time by 20.0 ms, and the inputs' audio
  was 4.0 and 42.7 ms apart at the median, and at most 20.0 and 42.7 ms.
  With it off, each input's stepped 3 to 7 times a run, by 20 to 333 ms,
  and the inputs' audio was 18.7 and 38.7 ms apart at the median, and at
  most 70.7 and 153.4 ms. In one of those runs, vMix's mix played two
  inputs' marks twice, 169 and 333 ms apart, as it moved them. An input's
  audio followed its video by 38 to 115 ms with the buffer on, and by 47
  to 405 ms with it off. In a 20 s trial with it off, the four inputs'
  audio was within 4.0 ms for the first 4.2 s, then moved.
- **Replay's recordings of OMT inputs hold video that FFmpeg doesn't
  decode.** Replay wrote the same files as for SRT, MPEG-PS with `pcm_dvd`
  audio, at its 100 Mbps, but their video decoded green as MPEG-2, and
  FFmpeg's own decoder for vMix's codec (`vmix`) rejected it. Reading it
  further would mean working out vMix's format, so Replay's video over OMT
  isn't measured: `measure-replay.ps1` then measures the cameras' audio
  against each other alone (`Measure-MarkClock`). Their audio reads: in a
  5 s run, every camera's marks were within 1 ms of where they belong; in
  a 60 s run, the cameras' audio was 10.0 to 11.3 ms apart, but three
  cameras' stepped by up to 341 ms between 37.9 and 40.4 s, while
  `omt-send`'s sends ran up to 176 ms late, so those aren't vMix's alone,
  and by 21.3 to 70.0 ms at other times. One camera's file
  lost 23 of its 60 marks (not looked into).
- **Virtual cameras kept the inputs' frames within a frame of each other,
  as SRT does, and vMix's output dropped none.** In four 60 s runs of
  `measure-output.ps1 -Transport Camera` (2026-12-10), video alone,
  `vcam-send`'s writes of each frame to the four cameras ended at most 1.1
  to 9.8 ms apart, so the spread is vMix's. The inputs were together in
  98.5, 75.7, 99.6 and 99.7% of output frames, and a frame apart in the
  rest, but for 2 frames 3 apart. In the run of 75.7%, two cameras trailed
  the others by a frame for 13 s from 37 s in, then caught up. Each tile
  repeated a frame 3 to 20 times a run, and skipped about as many: all four
  at once 3 to 10 times a run, and otherwise one or a few at a time. The
  capture lost none of 3597 frames in any run, where SRT's runs lost 0 to
  35 and OMT's 1 to 298. A camera carries no audio, so its audio would
  need a path of its own (Measuring vMix, above). No bugcheck came during
  the camera runs.
- **Replay didn't keep the virtual cameras' frames together, though vMix's
  output did at the same time.** In four 60 s runs of `measure-replay.ps1 -Transport Camera`
  (2026-12-11), video alone, `vcam-send`'s writes of each frame to the four
  cameras ended 0.0 to 0.8 ms apart at the median and 14.0 to 59.5 ms at
  most, more than a frame apart in 0 to 8 frames a run, so the spread is
  vMix's. The cameras' files were together in 0.1 to 10.7% of frames, and
  within a frame of each other in 4.1 to 36.9%. The spread's median was 2 to
  5 frames, and it reached 7, 14, 16 and 45 frames. Each file repeated a
  frame 106 to 320 times a run and skipped 24 to 206 times, each camera's on
  its own, where the output's tiles repeated 3 to 20 times. The spread
  didn't grow: in every run, the four files' first and last frames carried
  the same number, and the cameras came apart and back together in
  between. In two more runs, with `-CaptureOutput`, which records vMix's
  output of the same cameras while Replay records them, the output's tiles
  were together in 92.9 and 97.3% of frames, and within a frame of each
  other in all but 5 and 1 frames. Replay's files were together in 25.1
  and 56.9%, within a frame in 66.5 and 88.8%, and up to 6 and 7 frames
  apart. So vMix had the cameras' frames together, and Replay's recording
  put them apart. Each output tile repeated a frame 85 to 102 times a run
  in those two, against 3 to 20 times without Replay recording. Replay's
  recordings of SRT inputs, by contrast, held one offset throughout
  (above). No bugcheck came during these runs either. This is why the
  frontend relays to vMix over SRT rather than through virtual cameras
  (Parker's decisions, above).
- **Replay's playback of several cameras together isn't measured:** Parker
  dropped it (2026-12-09), when Replay's recordings had been in step. What
  was tried: `ReplayQuadModeOn` left the Replay API's `channelMode` at
  `AB`. `vMix Video` kept showing the main output whatever
  `SetOutputExternal2` chose, and the device `vMix Video External 2` showed
  only color bars, likely because External 2 is off in vMix's settings (not
  checked).

## Prior art

- **Koala** (`regulad/Koala`): its virtual camera (above), and its WinUI 3
  tray on Reactor.
- **ReStreamLocal** (`regulad/restreamlocal`, `src/restreamlocal/window.py`):
  the window the frontend's configuration window follows. Numbered steps
  at its top, its local address with buttons that copy it, a list of
  remote hosts that `+` and `-` grow and shrink, a button that starts or
  restarts them, and a line saying how many are running.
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
