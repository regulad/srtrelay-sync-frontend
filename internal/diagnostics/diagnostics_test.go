package diagnostics

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"os"
	"os/exec"
	"reflect"
	"runtime/debug"
	"strings"
	"testing"
	"time"

	"github.com/getsentry/sentry-go"
	"github.com/regulad/srtrelay-sync-frontend/internal/files"
)

// TestMain keeps what the package logs, such as the panics Recover stops, out of the tests' output.
func TestMain(m *testing.M) {
	slog.SetDefault(slog.New(slog.NewTextHandler(io.Discard, nil)))
	os.Exit(m.Run())
}

// startForTest starts diagnostics as Start does, but sending to a transport that keeps what it's
// sent, which it returns.
func startForTest(t *testing.T) *sentry.MockTransport {
	t.Helper()
	transport := &sentry.MockTransport{}
	options := clientOptions(product + "@test")
	// A DSN of the form Sentry's documentation gives, which nothing is sent to.
	options.Dsn = "https://public@o0.ingest.sentry.io/0"
	options.Transport = transport
	if err := begin(options); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		on.Store(false)
		sentry.CurrentHub().Scope().Clear()
		sentry.Init(sentry.ClientOptions{})
	})
	return transport
}

// sent is what an event would send, as JSON.
func sent(t *testing.T, event *sentry.Event) string {
	t.Helper()
	b, err := json.Marshal(event)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// TestDSN checks that a build sends to the project only where the installer's builder built the
// DSN in, and that the project's DSN is one.
func TestDSN(t *testing.T) {
	if dsns != "" {
		t.Fatalf("a test build has dsns %q", dsns)
	}
	if got := dsn(); got != "" {
		t.Errorf("dsn() = %q without dsns", got)
	}
	t.Cleanup(func() { dsns = "" })
	dsns = "1"
	if got := dsn(); got != project {
		t.Errorf("dsn() = %q with dsns 1, want project", got)
	}
	if _, err := sentry.NewDsn(project); err != nil {
		t.Errorf("project: %v", err)
	}
}

func TestDoNotTrack(t *testing.T) {
	for value, want := range map[string]bool{"": false, " 0 ": false, "FALSE": false, "1": true, "no": true} {
		if got := DoNotTrack(value); got != want {
			t.Errorf("DoNotTrack(%q) = %v, want %v", value, got, want)
		}
	}
}

func TestRelease(t *testing.T) {
	// go test records no commit, as go build does.
	if got := Release("2026.12.13"); got != "srtrelay-sync-frontend@2026.12.13" {
		t.Errorf("Release = %q", got)
	}
	defer func(e string) { environment = e }(environment)
	environment = "production"
	if got := Release("2026.12.13_1"); got != "srtrelay-sync-frontend@2026.12.13_1" {
		t.Errorf("a release's Release = %q", got)
	}
}

func TestSystem(t *testing.T) {
	c := system()
	for _, key := range []string{"windows_version", "windows_build", "cpu", "cpu_threads", "memory_gib", "arch"} {
		if _, ok := c[key]; !ok {
			t.Errorf("the system context has no %s: %v", key, c)
		}
	}
}

// TestCrashHelper crashes, as TestCrashGoesAtTheNextStart runs it, with the crash output in
// $DIAGNOSTICS_CRASH_DIR.
func TestCrashHelper(t *testing.T) {
	dir := os.Getenv("DIAGNOSTICS_CRASH_DIR")
	if dir == "" {
		t.Skip("TestCrashGoesAtTheNextStart runs it")
	}
	setCrashOutput(dir)
	// On a goroutine of its own, whose panic the test's runner doesn't recover.
	go crashNow(os.Getenv("DIAGNOSTICS_CRASH_KIND"))
	select {}
}

//go:noinline
func crashNow(kind string) {
	if kind == "index" {
		var s []int
		_ = s[len(kind)]
	}
	panic("couldn't call secret.example.com")
}

func TestCrashGoesAtTheNextStart(t *testing.T) {
	// setCrashOutput sets the test's own crash output, which holds crash.txt open, as a run does
	// until it exits. A next start is a process of its own, so letting it go stands in for the exit.
	exit := func() { debug.SetCrashOutput(nil, debug.CrashOptions{}) }
	for _, c := range []struct{ kind, message string }{
		{"index", "runtime error: index out of range [5] with length 0"},
		{"other", ""},
	} {
		dir := t.TempDir()
		cmd := exec.Command(os.Args[0], "-test.run=^TestCrashHelper$")
		cmd.Env = append(os.Environ(), "DIAGNOSTICS_CRASH_DIR="+dir, "DIAGNOSTICS_CRASH_KIND="+c.kind)
		if out, err := cmd.CombinedOutput(); err == nil {
			t.Fatalf("%s: the helper didn't crash:\n%s", c.kind, out)
		}
		last := setCrashOutput(dir)
		exit()
		if last == nil {
			t.Fatalf("%s: no crash found", c.kind)
		}
		event := scrub(last.event(), nil)
		if event.Level != sentry.LevelFatal || len(event.Exception) != 1 {
			t.Fatalf("%s: event %+v", c.kind, event)
		}
		e := event.Exception[0]
		if e.Type != "panic" || e.Value != c.message || e.Mechanism == nil || *e.Mechanism.Handled {
			t.Errorf("%s: exception %q %q %+v", c.kind, e.Type, e.Value, e.Mechanism)
		}
		if e.Stacktrace == nil || len(e.Stacktrace.Frames) == 0 {
			t.Fatalf("%s: no stack", c.kind)
		}
		if innermost := e.Stacktrace.Frames[len(e.Stacktrace.Frames)-1]; innermost.Function != "crashNow" {
			t.Errorf("%s: the innermost frame is %+v, not crashNow", c.kind, innermost)
		}
		if strings.Contains(sent(t, event), "secret.example.com") {
			t.Errorf("%s: the panic's own message went with the crash", c.kind)
		}
		// The next start finds no crash, since this run left its crash output empty.
		again := setCrashOutput(dir)
		exit()
		if again != nil {
			t.Errorf("%s: the crash was found again", c.kind)
		}
	}
}

func TestCrashMessage(t *testing.T) {
	for text, want := range map[string][2]string{
		"panic: runtime error: invalid memory address or nil pointer dereference\n[signal 0xc0000005]\n": {"panic", "runtime error: invalid memory address or nil pointer dereference"},
		"fatal error: concurrent map writes\r\n":                                                         {"fatal error", "concurrent map writes"},
		"panic: dial udp 192.0.2.1:9000: i/o timeout\n\ngoroutine 1":                                     {"panic", ""},
		"something else": {"crash", ""},
	} {
		if kind, message := crashMessage([]byte(text)); kind != want[0] || message != want[1] {
			t.Errorf("crashMessage(%q) = %q, %q, want %q, %q", text, kind, message, want[0], want[1])
		}
	}
}

func TestRecover(t *testing.T) {
	transport := startForTest(t)
	stopped := false
	func() {
		defer Recover("a test's task", func() { stopped = true })
		panic("couldn't call secret.example.com")
	}()
	func() {
		defer Recover("a test's task", nil)
		var m map[string]int
		m["x"] = 1
	}()
	if !stopped {
		t.Error("Recover didn't call stopped")
	}
	events := transport.Events()
	if len(events) != 2 {
		t.Fatalf("%d events sent, want 2", len(events))
	}
	for i, want := range [][2]string{{"string", ""}, {"runtime.plainError", "assignment to entry in nil map"}} {
		e := events[i].Exception[0]
		if e.Type != want[0] || e.Value != want[1] || !*e.Mechanism.Handled || events[i].Tags["task"] != "a test's task" {
			t.Errorf("event %d: %q %q, handled %v, tags %v", i, e.Type, e.Value, *e.Mechanism.Handled, events[i].Tags)
		}
		if events[i].ServerName != "" || events[i].User.ID != "anonymous" {
			t.Errorf("event %d: server %q, user %+v", i, events[i].ServerName, events[i].User)
		}
	}
	if strings.Contains(sent(t, events[0]), "secret.example.com") {
		t.Error("the panic's own message went with it")
	}
}

func TestTransaction(t *testing.T) {
	// Nothing while diagnostics are off.
	off := Begin("off", "test")
	off.Set("sources", 1)
	off.End(OK)

	transport := startForTest(t)
	tx := Begin("sources", "relay.sources")
	tx.Set("sources", 3)
	tx.End(Canceled)
	tx.End(OK)
	events := transport.Events()
	if len(events) != 1 {
		t.Fatalf("%d events sent, want 1", len(events))
	}
	e := events[0]
	if e.Type != "transaction" || e.Transaction != "sources" || e.ServerName != "" {
		t.Errorf("event %q %q, server %q", e.Type, e.Transaction, e.ServerName)
	}
	if s := sent(t, e); !strings.Contains(s, `"sources":3`) || !strings.Contains(s, `"status":"cancelled"`) {
		t.Errorf("transaction %s", s)
	}
}

// pc is a return address in f, as runtime.Callers gives one, for a record that f made: just past
// where f starts, since runtime.CallersFrames steps back from a return address into its call.
func pc(f any) uintptr {
	return reflect.ValueOf(f).Pointer() + 1
}

// capture keeps the PC of each record it's handed.
type capture struct{ pcs *[]uintptr }

func (capture) Enabled(context.Context, slog.Level) bool { return true }
func (c capture) Handle(_ context.Context, r slog.Record) error {
	*c.pcs = append(*c.pcs, r.PC)
	return nil
}
func (c capture) WithAttrs([]slog.Attr) slog.Handler { return c }
func (c capture) WithGroup(string) slog.Handler      { return c }

// TestCaller logs through slog, as the frontend does, whose calls the compiler may inline: a
// call to slog.Info inlined into the frontend's endSession was taken for log/slog.Default's when
// the caller was found with runtime.FuncForPC.
func TestCaller(t *testing.T) {
	var pcs []uintptr
	log := slog.New(capture{&pcs})
	log.Info("a message", "flag", true, "count", 2)
	slog.New(capture{&pcs}).Warn("another")
	for i, pc := range pcs {
		if got, want := caller(pc), self+"TestCaller"; got != want {
			t.Errorf("record %d: caller %q, want %q", i, got, want)
		}
	}
}

func TestHandler(t *testing.T) {
	transport := startForTest(t)
	h := Handler(slog.NewTextHandler(io.Discard, nil))
	ctx := context.Background()
	record := func(level slog.Level, message string, f any, attrs ...slog.Attr) slog.Record {
		r := slog.NewRecord(time.Now(), level, message, pc(f))
		r.AddAttrs(attrs...)
		return r
	}

	// The frontend's own error, with its numbers and none of its strings.
	h.Handle(ctx, record(slog.LevelError, "starting", files.Replace,
		slog.Int("sources", 3), slog.Duration("slide", -2*time.Second),
		slog.String("file", `C:\Users\someone\cams.srtsf.toml`), slog.Any("error", errors.New("dial secret.example.com"))))
	// Not the frontend's own: srtrelay's, or this package's.
	h.Handle(ctx, record(slog.LevelError, "srtrelay's", strings.ToUpper))
	h.Handle(ctx, record(slog.LevelError, "this package's", Recover))
	// A warning, which goes as a breadcrumb.
	h.Handle(ctx, record(slog.LevelWarn, "couldn't read the settings", files.Replace))
	// srtrelay's clock check.
	h.WithAttrs([]slog.Attr{slog.String("component", "timesync")}).Handle(ctx,
		record(slog.LevelWarn, "the clock isn't being disciplined", strings.ToUpper,
			slog.String("problems", "nothing is steering the clock"), slog.Bool("steered", false),
			slog.Duration("poll", 3600*time.Second), slog.Any("unread", errors.New("OpenService W32Time"))))
	sentry.CaptureMessage("probe")

	events := transport.Events()
	if len(events) != 2 {
		t.Fatalf("%d events sent, want 2", len(events))
	}
	e := events[0]
	if e.Message != "starting" || e.Level != sentry.LevelError {
		t.Errorf("event %q at %q", e.Message, e.Level)
	}
	if got, want := e.Contexts["log"], (sentry.Context{"sources": int64(3), "slide": "-2s"}); !reflect.DeepEqual(got, want) {
		t.Errorf("log context %v, want %v", got, want)
	}
	if s := sent(t, e); strings.Contains(s, "someone") || strings.Contains(s, "secret.example.com") {
		t.Errorf("a record's strings went with it: %s", s)
	}
	probe := events[1]
	var crumbs []string
	for _, b := range probe.Breadcrumbs {
		crumbs = append(crumbs, b.Category+": "+b.Message)
	}
	if want := []string{"log: couldn't read the settings", "clock: the clock isn't being disciplined"}; !reflect.DeepEqual(crumbs, want) {
		t.Errorf("breadcrumbs %q, want %q", crumbs, want)
	}
	if got, want := probe.Contexts["clock"], (sentry.Context{
		"problems": "nothing is steering the clock", "steered": false, "poll": "1h0m0s", "verdict": "undisciplined",
	}); !reflect.DeepEqual(got, want) {
		t.Errorf("clock context %v, want %v", got, want)
	}
	if probe.Tags["clock"] != "undisciplined" || probe.Tags["clock.problems"] != "nothing is steering the clock" {
		t.Errorf("tags %v", probe.Tags)
	}
}
