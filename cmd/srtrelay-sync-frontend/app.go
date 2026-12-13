package main

import (
	"fmt"
	"log/slog"
	"strconv"
	"sync"
	"syscall"
	"time"

	"github.com/regulad/srtrelay-sync-frontend/internal/diagnostics"
	"github.com/regulad/srtrelay-sync-frontend/internal/engine"
	"github.com/regulad/srtrelay-sync-frontend/internal/pipe"
	"github.com/regulad/srtrelay-sync-frontend/internal/settings"
	"github.com/tailscale/walk"
	. "github.com/tailscale/walk/declarative"
	"github.com/tailscale/win"
	"golang.org/x/sys/windows"
)

const title = "srtrelay-sync-frontend"

// How often the window and the tray show the sources' statuses again.
const refreshInterval = 500 * time.Millisecond

type app struct {
	mw          *walk.MainWindow
	tray        *walk.NotifyIcon
	icons       map[health]*walk.Icon
	slideEdit   *walk.NumberEdit
	slideNotice *walk.Label
	holder      *walk.Composite
	sourcesBox  *walk.Composite
	rows        []*row
	statusLabel *walk.Label

	// Only the UI thread touches these.
	shown    health
	late     map[string]bool
	startErr error

	// The open document: its sources file, empty while Untitled is open, and the document as that
	// file, or settings.toml for Untitled, holds it. Only the UI thread touches these too.
	file  string
	saved settings.Document

	// usage is the running sources' transaction, and pipeAccepted how many clients the pipe had
	// accepted as they started. Only the UI thread touches these too.
	usage        *diagnostics.Transaction
	pipeAccepted int64

	// mu guards what the pipe's goroutine reads too.
	mu     sync.Mutex
	engine *engine.Engine
	slide  time.Duration
}

// row is a source's line in the window.
type row struct {
	// slot is the row's place among the sources, counted from 0.
	slot                            int
	name, hostname, streamID, relay *walk.LineEdit
	port                            *walk.NumberEdit
	status                          *walk.TextLabel
}

// sourceName is the name the row's source runs under: its name, or its slot's while it has none.
func (r *row) sourceName() string {
	if name := r.name.Text(); name != "" {
		return name
	}
	return settings.DefaultName(r.slot)
}

// showRelayStreamID shows the stream ID that vMix plays the row's source with, which a name with
// a slash in it has none of.
func (r *row) showRelayStreamID() {
	if r.relay == nil {
		// The name's field, made first, reports its first text before this field exists.
		return
	}
	id, _ := engine.RelayStreamID(r.sourceName())
	r.relay.SetText(id)
}

// runApp runs the window and the tray until the frontend quits, and ends run as it has started.
func runApp(show, quit windows.Handle, run *diagnostics.Transaction) error {
	s, err := settings.Load()
	if err != nil {
		slog.Warn("couldn't read the settings, starting from the defaults", "error", err)
	}
	// The document open when the frontend last closed: its sources file, or Untitled.
	doc, file := s.Untitled, ""
	var openErr error
	if s.File != "" {
		if doc, openErr = settings.LoadDocument(s.File); openErr == nil {
			file = s.File
		} else {
			slog.Warn("couldn't open the sources file open when the frontend last closed", "file", s.File, "error", openErr)
		}
	}
	ln, err := pipe.Listen()
	if err != nil {
		run.Set("outcome", "pipe_taken")
		run.End(diagnostics.FailedPrecondition)
		return fmt.Errorf("another program holds %s, so this one can't start: %w", pipe.Path, err)
	}
	defer ln.Close()

	application, err := walk.InitApp()
	if err != nil {
		return err
	}
	a := &app{slide: doc.Slide(), late: map[string]bool{}, file: file, saved: doc}
	if err := a.createIcons(); err != nil {
		return err
	}
	if err := a.createWindow(doc); err != nil {
		return err
	}
	// Once the frontend quits, Windows destroys the window as the process exits: walk's
	// FormBase.Dispose panics after Application.Exit (AGENTS.md, "Pitfalls").
	if err := a.createTray(); err != nil {
		a.mw.Dispose()
		return err
	}
	defer a.tray.Dispose()

	go func() {
		defer diagnostics.Recover("serving the named pipe", nil)
		if err := pipe.Serve(ln, a.currentSlide); err != nil {
			slog.Error("the named pipe stopped", "error", err)
		}
	}()
	go func() {
		defer diagnostics.Recover("waiting on the named events", nil)
		a.watch(show, quit)
	}()
	ticker := time.NewTicker(refreshInterval)
	defer ticker.Stop()
	go func() {
		defer diagnostics.Recover("showing the sources' statuses", nil)
		for range ticker.C {
			a.mw.Synchronize(a.refresh)
		}
	}()

	opened := "untitled"
	if file != "" {
		opened = "file"
	}
	switch {
	case openErr != nil:
		opened = "untitled_after_error"
		a.showWindow()
		walk.MsgBox(a.mw, title, fmt.Sprintf("Couldn't open %s, which was open when %s last closed: %v.\n\n"+
			"Untitled is open instead.", s.File, title, openErr), walk.MsgBoxIconWarning)
	case len(doc.Sources) > 0:
		// Its sources start as it opens, as Parker decided.
		a.start(doc.Named())
	default:
		a.showWindow()
	}
	run.Set("outcome", "started")
	run.Set("document", opened)
	run.Set("sources", len(doc.Sources))
	run.Set("window_shown", a.mw.Visible())
	run.End(diagnostics.OK)
	application.Run()
	a.stop()
	return nil
}

// currentSlide is the clock slide the sources run at, or were last started with, which the pipe
// writes.
func (a *app) currentSlide() time.Duration {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.slide
}

// watch waits on the named events that a copy started later signals.
func (a *app) watch(show, quit windows.Handle) {
	for {
		r, err := windows.WaitForMultipleObjects([]windows.Handle{show, quit}, false, windows.INFINITE)
		if err != nil {
			slog.Error("waiting on the named events", "error", err)
			return
		}
		switch r {
		case windows.WAIT_OBJECT_0:
			a.mw.Synchronize(a.showWindow)
		case windows.WAIT_OBJECT_0 + 1:
			a.mw.Synchronize(func() { walk.App().Exit(0) })
			return
		}
	}
}

func (a *app) showWindow() {
	a.mw.Show()
	a.mw.BringToTop()
}

func (a *app) createWindow(doc settings.Document) error {
	vmixField := func(name, value string) []Widget {
		return []Widget{
			Label{Text: name},
			LineEdit{Text: value, ReadOnly: true, MinSize: Size{Width: 160}, MaxSize: Size{Width: 160}},
			PushButton{Text: "Copy", OnClicked: func() { copyText(value) }},
			HSpacer{},
		}
	}
	vmix := []Widget{
		Label{Text: "Stream Type"}, Label{Text: "SRT (Caller)", ColumnSpan: 3},
	}
	vmix = append(vmix, vmixField("Hostname", engine.Hostname)...)
	vmix = append(vmix, vmixField("Port", strconv.Itoa(engine.Port))...)
	vmix = append(vmix, vmixField("Latency", strconv.Itoa(engine.LatencyMs))...)
	vmix = append(vmix,
		Label{Text: "Stream ID"}, Label{Text: "the source's Relay Stream ID, which its Copy button copies", ColumnSpan: 3},
		Label{Text: "Use Hardware Decoder"}, Label{Text: "off, where Instant Replay records the input", ColumnSpan: 3},
	)

	err := MainWindow{
		AssignTo: &a.mw,
		Title:    title,
		Icon:     a.icons[stopped],
		// Wide enough for the sources' grid, whose fields are 771 wide together.
		MinSize: Size{Width: 820, Height: 600},
		Size:    Size{Width: 900, Height: 760},
		Visible: false,
		MenuItems: []MenuItem{
			Menu{
				Text: "&File",
				Items: []MenuItem{
					Action{Text: "&New", Shortcut: Shortcut{Modifiers: walk.ModControl, Key: walk.KeyN}, OnTriggered: a.newDocument},
					Action{Text: "&Open...", Shortcut: Shortcut{Modifiers: walk.ModControl, Key: walk.KeyO}, OnTriggered: a.open},
					Action{Text: "&Save", Shortcut: Shortcut{Modifiers: walk.ModControl, Key: walk.KeyS},
						OnTriggered: func() { a.save() }},
					Action{Text: "Save &As...", Shortcut: Shortcut{Modifiers: walk.ModControl | walk.ModShift, Key: walk.KeyS},
						OnTriggered: func() { a.saveAs() }},
					Separator{},
					Action{Text: "&Quit", OnTriggered: a.quit},
				},
			},
			Menu{
				Text:  "&Tools",
				Items: []MenuItem{Action{Text: "&Adopt SRT callers...", OnTriggered: a.adopt}},
			},
		},
		Layout: VBox{},
		Children: []Widget{
			// A TextLabel, which walk sizes by its text's height at its width: a Label of several
			// lines is sized too short, and clipped. Its MinSize lets it wrap as narrow as the
			// sources' grid: without one, walk keeps it as wide as its widest line.
			TextLabel{MinSize: Size{Width: 771}, Text: title +
				" calls your SRT sources, lines up their frames by when each was rendered, " +
				"and hands them to vMix together.\n\n" +
				"1. Set the clock slide, how far behind real time vMix gets the frames.\n" +
				"2. Add each source: its Hostname, Port, and Source Stream ID, as you'd add it to vMix, and its " +
				"name, which is cam1, cam2, and so on unless you give it one.\n" +
				"3. Press Start/Restart, and again after any change, which only it applies. It saves them too.\n" +
				"4. In vMix, add an SRT input for each source, as the box at the bottom says.\n\n" +
				"File saves the clock slide and the sources to a file, and opens one: the file open as " + title +
				" closes opens again as it starts. Tools > Adopt SRT callers takes the SRT inputs that call " +
				"sources in a vMix preset you choose, saves those sources to a file of the preset's name beside " +
				"it, opens that file, and points the inputs here.\n\n" +
				"A source whose delay is beyond the clock slide is late: slide the clock further back."},
			Composite{
				Layout: HBox{MarginsZero: true},
				Children: []Widget{
					Label{Text: "Clock slide"},
					NumberEdit{
						AssignTo:       &a.slideEdit,
						Decimals:       1,
						Increment:      0.1,
						MinValue:       engine.MaxSlide.Seconds(),
						MaxValue:       -0.1,
						Value:          doc.Slide().Seconds(),
						Suffix:         " s",
						MinSize:        Size{Width: 110},
						MaxSize:        Size{Width: 110},
						OnValueChanged: a.showSlideNotice,
					},
					Label{AssignTo: &a.slideNotice},
					HSpacer{},
				},
			},
			Composite{
				Layout: HBox{MarginsZero: true},
				Children: []Widget{
					Label{Text: "Sources"},
					HSpacer{},
					PushButton{Text: "+", MaxSize: Size{Width: 32}, OnClicked: a.addRow},
					PushButton{Text: "-", MaxSize: Size{Width: 32}, OnClicked: a.removeRow},
				},
			},
			ScrollView{
				HorizontalFixed: true,
				Layout:          VBox{MarginsZero: true},
				Children: []Widget{
					Composite{AssignTo: &a.holder, Layout: VBox{MarginsZero: true, Alignment: AlignHNearVNear}},
					VSpacer{},
				},
			},
			Composite{
				Layout: HBox{MarginsZero: true},
				Children: []Widget{
					PushButton{Text: "Start/Restart", OnClicked: a.restart},
					Label{AssignTo: &a.statusLabel, Text: "Not running"},
					HSpacer{},
				},
			},
			GroupBox{
				Title:    "In vMix, for each source: Add Input > Stream / SRT",
				Layout:   Grid{Columns: 4},
				Children: vmix,
			},
			Composite{
				Layout: HBox{MarginsZero: true},
				Children: []Widget{
					Label{Text: "Built with OSS <3 by"},
					LinkLabel{
						Text:            `<a href="https://t.regulad.xyz">regulad</a>`,
						OnLinkActivated: func(link *walk.LinkLabelLink) { openURL(link.URL()) },
					},
					HSpacer{},
					// CC BY 4.0's attribution, which README.md gives in full.
					LinkLabel{
						Text: `Icon: <a href="https://fontawesome.com/icons/arrow-down-up-lock">Font Awesome</a>, ` +
							`<a href="https://creativecommons.org/licenses/by/4.0/">CC BY 4.0</a>`,
						OnLinkActivated: func(link *walk.LinkLabelLink) { openURL(link.URL()) },
					},
				},
			},
		},
	}.Create()
	if err != nil {
		return err
	}
	// walk shows a MainWindow's toolbar, though it has no buttons, over the top of the window's
	// controls, and moves between controls with Tab only in its dialogs. This is a workaround
	// for https://github.com/tailscale/walk/issues/134.
	// The window isn't shown yet, so walk's SetVisible, which compares with IsWindowVisible,
	// wouldn't hide the toolbar.
	win.ShowWindow(a.mw.ToolBar().Handle(), win.SW_HIDE)
	// Bold, to be seen: walk's declarative Font makes none without a family or a size.
	font := a.slideNotice.Font()
	bold, err := walk.NewFont(font.Family(), font.PointSize(), font.Style()|walk.FontBold)
	if err != nil {
		return err
	}
	a.slideNotice.SetFont(bold)
	walk.App().AddPreTranslateHandlerForHWND(a.mw.Handle(), dialogNavigation{a.mw})
	// Closing the window hides it: the frontend keeps running in the tray.
	a.mw.SetExitOnClose(false)
	a.mw.Closing().Attach(func(canceled *bool, _ walk.CloseReason) {
		*canceled = true
		a.mw.Hide()
	})
	a.handleSessionEnd()
	if err := a.buildRows(doc.Sources); err != nil {
		return err
	}
	a.showTitle()
	return nil
}

// handleSessionEnd has the window end the frontend's run as Windows ends the session, or as
// Restart Manager closes the frontend, both of which send WM_ENDSESSION to its top-level windows.
// walk handles neither that nor WM_QUERYENDSESSION, which it leaves to DefWindowProc, whose TRUE
// lets the session end. So the window's procedure is subclassed, as walk subclasses the windows
// of system classes (attachHWND in its window.go). walk registers the main window's class itself,
// so it has no procedure of its own to put back.
func (a *app) handleSessionEnd() {
	var prev uintptr
	proc := syscall.NewCallback(func(hwnd win.HWND, msg uint32, wParam, lParam uintptr) uintptr {
		if msg == win.WM_ENDSESSION && wParam != 0 {
			a.endSession(lParam)
		}
		return win.CallWindowProc(prev, hwnd, msg, wParam, lParam)
	})
	prev = win.SetWindowLongPtr(a.mw.Handle(), win.GWLP_WNDPROC, proc)
}

// endSession stops the sources, which ends their transaction, and sends what diagnostics hold,
// while WM_ENDSESSION is handled: Microsoft's docs for it say the session "can end any time after
// all applications have returned from processing this message." Then it quits, as Restart
// Manager's message (ENDSESSION_CLOSEAPP) says the application "must": at the end of the session,
// Windows ends it anyway. Edits the window hasn't saved are dropped, as the quit that vMix's
// closing sends drops them.
func (a *app) endSession(lParam uintptr) {
	slog.Info("Windows is ending the session",
		"logoff", lParam&win.ENDSESSION_LOGOFF != 0,
		"closeapp", lParam&win.ENDSESSION_CLOSEAPP != 0,
		"critical", lParam&win.ENDSESSION_CRITICAL != 0)
	a.stop()
	diagnostics.Stop()
	walk.App().Exit(0)
}

// dialogNavigation gives a window a dialog's keyboard navigation: Tab, the arrow keys and
// mnemonics move between its controls.
type dialogNavigation struct{ mw *walk.MainWindow }

func (d dialogNavigation) OnPreTranslate(msg *win.MSG) bool {
	if !win.IsDialogMessage(d.mw.Handle(), msg) {
		return false
	}
	// IsDialogMessage dispatched the message, so walk's message loop skips what it does after
	// dispatching one: the layout that the message's handlers asked for, such as for the rows that
	// + makes. walk's own dialogs run it the same way (DefaultModalPreTranslate).
	d.mw.OnPostDispatch()
	return true
}

// stackInOrder puts each container's controls in z-order as walk made them, which is the order
// Tab moves through them in: walk stacks them the other way around.
func stackInOrder(c walk.Container) {
	children := c.Children()
	for i := range children.Len() {
		child := children.At(i)
		win.SetWindowPos(child.Handle(), win.HWND_BOTTOM, 0, 0, 0, 0,
			win.SWP_NOMOVE|win.SWP_NOSIZE|win.SWP_NOACTIVATE)
		if inner, ok := child.(walk.Container); ok {
			stackInOrder(inner)
		}
	}
}

// buildRows makes a row for each source, replacing the rows there are.
func (a *app) buildRows(sources []settings.Source) error {
	if a.sourcesBox != nil {
		a.sourcesBox.Dispose()
	}
	a.rows = nil
	children := []Widget{
		Label{Text: "Name"}, Label{Text: "Hostname"}, Label{Text: "Port"}, Label{Text: "Source Stream ID"},
		Label{Text: "Relay Stream ID"}, Label{},
	}
	for i, source := range sources {
		r := &row{slot: i}
		a.rows = append(a.rows, r)
		children = append(children,
			// A name left empty is the slot's, which Start/Restart fills in.
			LineEdit{AssignTo: &r.name, Text: source.Name, CueBanner: settings.DefaultName(i),
				MinSize: Size{Width: 100}, OnTextChanged: r.showRelayStreamID},
			LineEdit{AssignTo: &r.hostname, Text: source.Hostname, CueBanner: "relay.example.com",
				MinSize: Size{Width: 200}},
			NumberEdit{AssignTo: &r.port, Decimals: 0, MinValue: 0, MaxValue: 65535, Value: float64(source.Port),
				MinSize: Size{Width: 80}, MaxSize: Size{Width: 80}},
			LineEdit{AssignTo: &r.streamID, Text: source.StreamID, CueBanner: "optional", MinSize: Size{Width: 140}},
			// The name sets it, so the operator doesn't.
			LineEdit{AssignTo: &r.relay, ReadOnly: true, MinSize: Size{Width: 140}},
			PushButton{Text: "Copy", OnClicked: func() { copyText(r.relay.Text()) }},
			// A TextLabel, which takes the width of its columns, and wraps a long status there
			// rather than widening the grid, as a Label would.
			TextLabel{AssignTo: &r.status, ColumnSpan: 6},
		)
	}
	err := Composite{
		AssignTo: &a.sourcesBox,
		Layout:   Grid{Columns: 6, MarginsZero: true, Alignment: AlignHNearVNear},
		Children: children,
	}.Create(NewBuilder(a.holder))
	if err != nil {
		return err
	}
	for _, r := range a.rows {
		r.showRelayStreamID()
	}
	stackInOrder(a.mw)
	return nil
}

// edited is the document as the window shows it.
func (a *app) edited() settings.Document {
	d := settings.Document{ClockSlide: a.slideEdit.Value()}
	for _, r := range a.rows {
		d.Sources = append(d.Sources, settings.Source{
			Name:     r.name.Text(),
			Hostname: r.hostname.Text(),
			Port:     uint16(r.port.Value()),
			StreamID: r.streamID.Text(),
		})
	}
	return d
}

// show shows the document in the window.
func (a *app) show(d settings.Document) {
	a.slideEdit.SetValue(d.Slide().Seconds())
	if err := a.buildRows(d.Sources); err != nil {
		slog.Error("showing the sources", "error", err)
	}
}

func (a *app) addRow() {
	s := a.edited()
	s.Sources = append(s.Sources, settings.Source{})
	if err := a.buildRows(s.Sources); err != nil {
		slog.Error("adding a source's row", "error", err)
	}
}

func (a *app) removeRow() {
	s := a.edited()
	if len(s.Sources) == 0 {
		return
	}
	s.Sources = s.Sources[:len(s.Sources)-1]
	if err := a.buildRows(s.Sources); err != nil {
		slog.Error("removing a source's row", "error", err)
	}
}

// restart saves the document as the window shows it, a source without a name taking its slot's,
// where the open document is kept, and runs its sources again.
func (a *app) restart() {
	d := a.edited().Named()
	if err := engine.Validate(d.Config()); err != nil {
		walk.MsgBox(a.mw, title, err.Error(), walk.MsgBoxIconWarning)
		return
	}
	if err := a.keep(d); err != nil {
		walk.MsgBox(a.mw, title, "Couldn't save the sources: "+err.Error(), walk.MsgBoxIconError)
		return
	}
	for i, r := range a.rows {
		r.name.SetText(d.Sources[i].Name)
	}
	a.start(d)
}

// start runs the document's sources, after stopping those that run. Each run of the sources is
// one of the usage statistics (AGENTS.md, "Diagnostics"), which stop ends.
func (a *app) start(d settings.Document) {
	a.stop()
	clear(a.late)
	a.usage = diagnostics.Begin("sources", "relay.sources")
	a.usage.Set("sources", len(d.Sources))
	a.usage.Set("clock.slide_ms", d.Slide().Milliseconds())
	// Clients also starts the pipe's peak again.
	a.pipeAccepted, _ = pipe.Clients()
	e, err := engine.Start(d.Config())
	a.mu.Lock()
	a.engine, a.slide = e, d.Slide()
	a.mu.Unlock()
	a.startErr = err
	if err != nil {
		slog.Error("starting", "error", err)
		a.usage.End(diagnostics.FailedPrecondition)
		a.usage = nil
		a.tray.ShowError(title, "Couldn't start: "+err.Error())
		a.showWindow()
	} else {
		slog.Info("started", "sources", len(d.Sources), "slide", d.Slide())
	}
	a.refresh()
}

// stopAll stops the sources, and forgets why they last failed to start.
func (a *app) stopAll() {
	a.stop()
	clear(a.late)
	a.startErr = nil
	a.refresh()
}

func (a *app) stop() {
	a.mu.Lock()
	e := a.engine
	a.engine = nil
	a.mu.Unlock()
	if e != nil {
		e.Stop()
		a.endUsage(e)
	}
}

// endUsage ends the stopped sources' transaction with what their run counted, as ChronoTV's plugin
// ends an output's (finish_transaction() in its hook.rs), in the sources' order. Delays are in the
// clock slide's sign, as the window shows them, and those not known are null.
func (a *app) endUsage(e *engine.Engine) {
	t := a.usage
	a.usage = nil
	usage := e.Usage()
	calls, dialFailures, drops, refusals, hangups := make([]int, len(usage)), make([]int, len(usage)),
		make([]int, len(usage)), make([]int, len(usage)), make([]int, len(usage))
	delays, maxDelays, states, receivers := make([]any, len(usage)), make([]any, len(usage)),
		make([]string, len(usage)), make([]int, len(usage))
	status := diagnostics.OK
	for i, u := range usage {
		calls[i], dialFailures[i], drops[i], refusals[i], hangups[i] = u.Calls, u.DialFailures, u.Drops, u.Refusals, u.Hangups
		if u.HasDelay {
			delays[i], maxDelays[i] = -u.Delay.Milliseconds(), -u.MaxDelay.Milliseconds()
		}
		states[i], receivers[i] = u.State, u.MaxReceivers
		if u.State == "" {
			states[i] = "disconnected"
		}
		if u.Panicked {
			states[i], status = "panicked", diagnostics.InternalError
		}
	}
	t.Set("source.calls", calls)
	t.Set("source.dial_failures", dialFailures)
	t.Set("source.drops", drops)
	t.Set("source.refusals", refusals)
	t.Set("source.hangups", hangups)
	t.Set("source.delay_ms", delays)
	t.Set("source.delay_max_ms", maxDelays)
	t.Set("source.state", states)
	t.Set("source.receivers_max", receivers)
	accepted, peak := pipe.Clients()
	t.Set("pipe.clients", accepted-a.pipeAccepted)
	t.Set("pipe.clients_max", peak)
	t.End(status)
}

// showSlideNotice says, beside the clock slide, when the sources run at a slide other than the one
// entered, which only Start/Restart applies.
func (a *app) showSlideNotice() {
	if a.slideNotice == nil {
		// The clock slide's field, made first, reports its first value before the notice exists.
		return
	}
	a.mu.Lock()
	running, slide := a.engine != nil, a.slide
	a.mu.Unlock()
	text := ""
	if entered := (settings.Document{ClockSlide: a.slideEdit.Value()}).Slide(); running && entered != slide {
		text = "Press Start/Restart to apply it: the sources run at " + seconds(slide)
	}
	a.slideNotice.SetText(text)
}

// refresh shows every source's status, in the window and the tray.
func (a *app) refresh() {
	a.showTitle()
	a.showSlideNotice()
	a.mu.Lock()
	e, slide := a.engine, a.slide
	a.mu.Unlock()
	if e == nil {
		for _, r := range a.rows {
			r.status.SetText("")
		}
		if a.startErr != nil {
			a.statusLabel.SetText("Couldn't start: " + a.startErr.Error())
			a.setHealth(failing, "couldn't start")
		} else {
			a.statusLabel.SetText("Not running")
			a.setHealth(stopped, "not running")
		}
		return
	}
	statuses := e.Statuses()
	byName := map[string]engine.Status{}
	for _, s := range statuses {
		byName[s.Name] = s
		late := s.State == "dropped"
		if late && !a.late[s.Name] {
			a.tray.ShowWarning(title, fmt.Sprintf("%s: %s. The clock slide is %s.", s.Name, describe(s), seconds(slide)))
		}
		a.late[s.Name] = late
	}
	for _, r := range a.rows {
		if s, ok := byName[r.sourceName()]; ok {
			r.status.SetText(statusLine(s))
		} else {
			r.status.SetText("not running: press Start/Restart")
		}
	}
	line, h := summarize(statuses)
	a.statusLabel.SetText(line)
	a.setHealth(h, line)
}

func (a *app) setHealth(h health, line string) {
	a.tray.SetToolTip(title + ": " + line)
	if h == a.shown {
		return
	}
	a.shown = h
	a.mw.SetIcon(a.icons[h])
	a.tray.SetIcon(a.icons[h])
}

func (a *app) createTray() error {
	tray, err := walk.NewNotifyIcon()
	if err != nil {
		return err
	}
	a.tray = tray
	tray.SetIcon(a.icons[stopped])
	tray.SetToolTip(title)
	tray.MouseDown().Attach(func(_, _ int, button walk.MouseButton) {
		if button == walk.LeftButton {
			a.showWindow()
		}
	})
	open := walk.NewAction()
	open.SetText("&Open")
	open.Triggered().Attach(a.showWindow)
	exit := walk.NewAction()
	exit.SetText("&Quit")
	exit.Triggered().Attach(a.quit)
	tray.ContextMenu().Actions().Add(open)
	tray.ContextMenu().Actions().Add(exit)
	return tray.SetVisible(true)
}

func copyText(text string) {
	if err := walk.Clipboard().SetText(text); err != nil {
		slog.Error("copying", "error", err)
	}
}

func openURL(url string) {
	verb, _ := windows.UTF16PtrFromString("open")
	target, _ := windows.UTF16PtrFromString(url)
	if err := windows.ShellExecute(0, verb, target, nil, nil, windows.SW_SHOWNORMAL); err != nil {
		slog.Error("opening a link", "url", url, "error", err)
	}
}
