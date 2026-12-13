package diagnostics

import (
	"context"
	"log/slog"
	"runtime"
	"strings"

	"github.com/getsentry/sentry-go"
)

// clockAttrs are the attributes of srtrelay's clock check (CheckClock in its timesync package)
// that Sentry gets: how Windows Time keeps the clock, and what's wrong with it, in srtrelay's own
// words. None names a time server.
var clockAttrs = map[string]bool{
	"steered": true, "w32timeRunning": true, "automatic": true, "triggered": true,
	"poll": true, "maxPoll": true, "problems": true,
}

// maxTag is the longest value Sentry keeps in a tag.
const maxTag = 200

// Handler hands every record to next, and, while diagnostics are on, reports the frontend's own
// records at Info and above to Sentry, as ChronoTV's plugin reports its faults and other trouble:
// an error as an error, and anything less as a breadcrumb. Each goes with its message and with its
// attributes that are numbers, durations or booleans: its strings and errors may hold paths,
// hostnames or stream IDs, so they stay in the log. srtrelay's records go only to the log, since
// it formats addresses into some of its messages, but for its clock check's, which say how Windows
// Time keeps the clock and set the clock context and tags.
func Handler(next slog.Handler) slog.Handler {
	return &handler{next: next}
}

type handler struct {
	next slog.Handler
	// attrs are the logger's own attributes, which its records' join.
	attrs []slog.Attr
	// clock is whether the logger is srtrelay's clock check's.
	clock bool
}

func (h *handler) Enabled(ctx context.Context, level slog.Level) bool {
	return h.next.Enabled(ctx, level)
}

func (h *handler) WithAttrs(attrs []slog.Attr) slog.Handler {
	clock := h.clock
	for _, a := range attrs {
		if a.Key == "component" && a.Value.String() == "timesync" {
			clock = true
		}
	}
	return &handler{next: h.next.WithAttrs(attrs), attrs: append(h.attrs[:len(h.attrs):len(h.attrs)], attrs...), clock: clock}
}

func (h *handler) WithGroup(name string) slog.Handler {
	return &handler{next: h.next.WithGroup(name), attrs: h.attrs, clock: h.clock}
}

func (h *handler) Handle(ctx context.Context, r slog.Record) error {
	err := h.next.Handle(ctx, r)
	if !on.Load() || r.Level < slog.LevelInfo {
		return err
	}
	if h.clock {
		h.reportClock(r)
	} else if ours(caller(r.PC)) {
		h.report(r)
	}
	return err
}

// caller names the function that made a record, from its PC. The PC is a return address, as
// runtime.Callers gives it, so runtime.CallersFrames resolves it, as slog's own Record.Source
// does: runtime.FuncForPC can't account for inlining or the return address's adjustment
// (runtime.Callers' documentation), and named log/slog.Default for a call to slog.Info that was
// inlined.
func caller(pc uintptr) string {
	frame, _ := runtime.CallersFrames([]uintptr{pc}).Next()
	return frame.Function
}

// attributes calls f with the logger's attributes, then the record's.
func (h *handler) attributes(r slog.Record, f func(slog.Attr)) {
	for _, a := range h.attrs {
		f(a)
	}
	r.Attrs(func(a slog.Attr) bool {
		f(a)
		return true
	})
}

// report reports one of the frontend's own records.
func (h *handler) report(r slog.Record) {
	data := map[string]any{}
	h.attributes(r, func(a slog.Attr) {
		switch v := a.Value.Resolve(); v.Kind() {
		case slog.KindInt64, slog.KindUint64, slog.KindFloat64, slog.KindBool:
			data[a.Key] = v.Any()
		case slog.KindDuration:
			data[a.Key] = v.Duration().String()
		}
	})
	if r.Level < slog.LevelError {
		sentry.AddBreadcrumb(&sentry.Breadcrumb{Category: "log", Level: level(r.Level), Message: r.Message, Data: data, Timestamp: r.Time})
		return
	}
	// A hub of its own, so that its scope is this event's alone.
	hub := sentry.CurrentHub().Clone()
	hub.ConfigureScope(func(scope *sentry.Scope) {
		scope.SetLevel(sentry.LevelError)
		if len(data) > 0 {
			scope.SetContext("log", data)
		}
	})
	hub.CaptureMessage(r.Message)
}

// reportClock sets the clock context, and tags, from a record of srtrelay's clock check: the
// clock tag says whether the clock is being disciplined, and clock.problems why not. Sentry keeps a
// transaction's tags but not its contexts, so the problems are a tag too, as ChronoTV's are.
func (h *handler) reportClock(r slog.Record) {
	clock := sentry.Context{}
	h.attributes(r, func(a slog.Attr) {
		if clockAttrs[a.Key] {
			v := a.Value.Resolve()
			if v.Kind() == slog.KindDuration {
				clock[a.Key] = v.Duration().String()
			} else {
				clock[a.Key] = v.Any()
			}
		}
	})
	verdict := "disciplined"
	problems, _ := clock["problems"].(string)
	if r.Level >= slog.LevelWarn {
		verdict = "unknown"
		if problems != "" {
			verdict = "undisciplined"
		}
	}
	clock["verdict"] = verdict
	sentry.ConfigureScope(func(scope *sentry.Scope) {
		scope.SetContext("clock", clock)
		scope.SetTag("clock", verdict)
		if problems != "" {
			scope.SetTag("clock.problems", truncate(problems, maxTag))
		} else {
			scope.RemoveTag("clock.problems")
		}
	})
	if r.Level >= slog.LevelWarn {
		sentry.AddBreadcrumb(&sentry.Breadcrumb{Category: "clock", Level: sentry.LevelWarning, Message: r.Message, Timestamp: r.Time})
	}
}

func level(l slog.Level) sentry.Level {
	switch {
	case l >= slog.LevelError:
		return sentry.LevelError
	case l >= slog.LevelWarn:
		return sentry.LevelWarning
	}
	return sentry.LevelInfo
}

// truncate cuts s to at most n bytes, at a character's start.
func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return strings.ToValidUTF8(s[:n], "")
}
