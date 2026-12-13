package diagnostics

import (
	"bytes"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"time"

	"github.com/getsentry/sentry-go"
	"github.com/maruel/panicparse/v2/stack"
)

// The files Go writes a crash to, in the frontend's folder: this run's, and the last run's.
const (
	crashFile     = "crash.txt"
	lastCrashFile = "crash.old.txt"
)

// crash is a run's crash, as Go wrote it.
type crash struct {
	text []byte
	at   time.Time
}

// setCrashOutput keeps the last run's crash output as crash.old.txt, and has Go write this run's
// to crash.txt (debug.SetCrashOutput), as well as to standard error, which a GUI program has none
// of. A run that doesn't crash leaves it empty. It returns the last run's crash, if it crashed.
func setCrashOutput(dir string) *crash {
	p, last := filepath.Join(dir, crashFile), filepath.Join(dir, lastCrashFile)
	// A first run has no crash output to keep.
	os.Rename(p, last)
	var c *crash
	if text, err := os.ReadFile(last); err == nil && len(bytes.TrimSpace(text)) > 0 {
		c = &crash{text: text, at: time.Now()}
		if info, err := os.Stat(last); err == nil {
			c.at = info.ModTime()
		}
	}
	f, err := os.Create(p)
	if err != nil {
		slog.Warn("couldn't open the crash output, so a crash would go unreported", "error", err)
		return c
	}
	// Go writes to a duplicate of the file's handle.
	defer f.Close()
	if err := debug.SetCrashOutput(f, debug.CrashOptions{}); err != nil {
		slog.Warn("couldn't set the crash output, so a crash would go unreported", "error", err)
	}
	return c
}

// event is the crash, as Sentry gets it: unhandled, fatal, and at the time Go wrote it, with
// the stack of the goroutine that crashed, which Go prints first, as panicparse reads it. It
// gives the crash's message only where it's the runtime's own, as Recover does.
func (c *crash) event() *sentry.Event {
	kind, message := crashMessage(c.text)
	exception := sentry.Exception{Type: kind, Value: message, Mechanism: &sentry.Mechanism{Type: "crash", Handled: new(false)}}
	// No paths guessed and no sources read: the files are the build machine's.
	snapshot, _, _ := stack.ScanSnapshot(bytes.NewReader(c.text), io.Discard, &stack.Opts{})
	if snapshot != nil && len(snapshot.Goroutines) > 0 {
		exception.Stacktrace = stacktrace(snapshot.Goroutines[0].Stack.Calls)
	}
	event := sentry.NewEvent()
	event.Level = sentry.LevelFatal
	event.Timestamp = c.at
	event.Exception = []sentry.Exception{exception}
	return event
}

// crashMessage is what kind of crash Go wrote, and its message, if it's the runtime's own: a
// fatal error's, or a runtime error's that a panic gave. Any other panic's message may quote
// what the code was working on, so it stays in crash.old.txt.
func crashMessage(text []byte) (kind, message string) {
	for line := range strings.Lines(string(text)) {
		line = strings.TrimRight(line, "\r\n")
		if m, ok := strings.CutPrefix(line, "fatal error: "); ok {
			return "fatal error", m
		}
		if m, ok := strings.CutPrefix(line, "panic: "); ok {
			if strings.HasPrefix(m, "runtime error: ") {
				return "panic", m
			}
			return "panic", ""
		}
	}
	return "crash", ""
}

// stacktrace is calls, which Go prints from the innermost out, as Sentry takes frames: from the
// outermost in.
func stacktrace(calls []stack.Call) *sentry.Stacktrace {
	frames := make([]sentry.Frame, 0, len(calls))
	for i := len(calls) - 1; i >= 0; i-- {
		frame := sentry.NewFrame(runtime.Frame{Function: calls[i].Func.Complete, File: calls[i].RemoteSrcPath, Line: calls[i].Line})
		frames = append(frames, frame)
	}
	return &sentry.Stacktrace{Frames: frames}
}
