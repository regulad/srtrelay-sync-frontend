package main

import (
	"fmt"
	"math"
	"time"

	"github.com/regulad/srtrelay-sync-frontend/internal/engine"
)

// seconds writes a duration in seconds to the tenth, its magnitude rounded up, so that a clock
// slide set to it covers it.
func seconds(d time.Duration) string {
	s := math.Ceil(math.Abs(d.Seconds())*10) / 10
	if d < 0 {
		s = -s
	}
	return fmt.Sprintf("%.1f s", s)
}

// delay is a source's latency as the operator sees it: in the clock slide's sign, how far
// behind real time its frames arrive.
func delay(latency time.Duration) string {
	return "delay of " + seconds(-latency)
}

// describe is a source's status line.
func describe(s engine.Status) string {
	if s.State == "dropped" && s.HasLatency {
		if s.Latency < 0 {
			return "dropped: its time stamps are " + seconds(-s.Latency) + " ahead of this computer's clock"
		}
		return "late: " + delay(s.Latency) + ", beyond the clock slide"
	}
	if !s.Connected {
		if s.Err != nil {
			return "calling again: " + s.Err.Error()
		}
		return "calling"
	}
	switch s.State {
	case "aligned":
		if s.HasLatency {
			return "aligned: " + delay(s.Latency)
		}
		return "aligned"
	case "stale":
		return "aligned, but no recent time stamps"
	case "waiting":
		return "waiting for time stamps"
	case "no_stamps":
		return "not aligned: its frames carry no time stamps"
	case "no_clock":
		return "not aligned: its time stamps have no PCR to time them by"
	case "dropped":
		return "dropped"
	}
	return "connected"
}

// callers is how many receivers play a stream, as vMix's inputs do, which its SRT inputs' Stream
// Type calls callers.
func callers(n int) string {
	if n == 1 {
		return "1 caller connected"
	}
	return fmt.Sprintf("%d callers connected", n)
}

// statusLine is a source's line under its fields: its status, then how many receivers play it.
func statusLine(s engine.Status) string {
	return describe(s) + "; " + callers(s.Receivers)
}

// health is how the tray icon shows the sources.
type health int

const (
	stopped health = iota
	allAligned
	someNotAligned
	failing
)

// summarize is the line under the button that starts the sources, and how the tray shows them.
func summarize(statuses []engine.Status) (string, health) {
	aligned, late, receivers := 0, 0, 0
	for _, s := range statuses {
		receivers += s.Receivers
		switch {
		case s.State == "dropped":
			late++
		case s.Connected && (s.State == "aligned" || s.State == "stale"):
			aligned++
		}
	}
	line := fmt.Sprintf("Running: %d of %d sources aligned; %s", aligned, len(statuses), callers(receivers))
	switch {
	case late > 0:
		return line, failing
	case aligned == len(statuses):
		return line, allAligned
	}
	return line, someNotAligned
}
