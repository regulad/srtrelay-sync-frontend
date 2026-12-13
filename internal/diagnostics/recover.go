package diagnostics

import (
	"fmt"
	"log/slog"
	"runtime"
	"runtime/debug"

	"github.com/getsentry/sentry-go"
)

// Recover, deferred at the top of a goroutine of the frontend's own, stops a panic there, as
// ChronoTV's guard() stops one at its entry points, as Parker decided: it logs the panic, with its
// stack, reports it as a handled error, and calls stopped, unless that's nil, so that the frontend
// carries on without what the goroutine was doing. task names the goroutine's work, in words that
// name no source. A panic anywhere else, such as on walk's thread, ends the process, and Start
// reports it at the next start.
func Recover(task string, stopped func()) {
	v := recover()
	if v == nil {
		return
	}
	slog.Error("a panic stopped "+task, "panic", v, "stack", string(debug.Stack()))
	if on.Load() {
		kind, message := panicMessage(v)
		event := sentry.NewEvent()
		event.Level = sentry.LevelError
		event.Tags = map[string]string{"task": task}
		event.Exception = []sentry.Exception{{
			Type:       kind,
			Value:      message,
			Stacktrace: sentry.NewStacktrace(),
			Mechanism:  &sentry.Mechanism{Type: "recover", Handled: new(true)},
		}}
		sentry.CaptureEvent(event)
	}
	if stopped != nil {
		stopped()
	}
}

// panicMessage is a panic's value's type, and its message where it's the runtime's own: a
// runtime error's. Any other value may quote what the code was working on, so its message stays
// in the log, as ChronoTV's plugin keeps a formatted panic's (reported() in its diagnostics).
func panicMessage(v any) (kind, message string) {
	kind = fmt.Sprintf("%T", v)
	if err, ok := v.(runtime.Error); ok {
		return kind, err.Error()
	}
	return kind, ""
}
