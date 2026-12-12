package main

import (
	"errors"
	"testing"
	"time"

	"github.com/regulad/srtrelay-sync-frontend/internal/engine"
)

func TestDescribe(t *testing.T) {
	for _, tc := range []struct {
		status engine.Status
		want   string
	}{
		{engine.Status{Connected: true, State: "aligned", Latency: 1520 * time.Millisecond, HasLatency: true}, "aligned: delay of -1.6 s"},
		{engine.Status{Connected: true, State: "aligned", Latency: 1500 * time.Millisecond, HasLatency: true}, "aligned: delay of -1.5 s"},
		{engine.Status{State: "dropped", Latency: 2340 * time.Millisecond, HasLatency: true}, "late: delay of -2.4 s, beyond the clock slide"},
		{engine.Status{State: "dropped", Latency: -300 * time.Millisecond, HasLatency: true}, "dropped: its time stamps are 0.3 s ahead of this computer's clock"},
		{engine.Status{Connected: true, State: "waiting"}, "waiting for time stamps"},
		{engine.Status{Connected: true, State: "no_stamps"}, "not aligned: its frames carry no time stamps"},
		{engine.Status{}, "calling"},
		{engine.Status{Err: errors.New("connection refused")}, "calling again: connection refused"},
	} {
		if got := describe(tc.status); got != tc.want {
			t.Errorf("%+v: got %q, want %q", tc.status, got, tc.want)
		}
	}
}

func TestSummarize(t *testing.T) {
	aligned := engine.Status{Connected: true, State: "aligned"}
	waiting := engine.Status{Connected: true, State: "waiting"}
	late := engine.Status{State: "dropped"}
	for _, tc := range []struct {
		statuses []engine.Status
		line     string
		health   health
	}{
		{[]engine.Status{aligned, aligned}, "Running: 2 of 2 sources aligned", allAligned},
		{[]engine.Status{aligned, waiting}, "Running: 1 of 2 sources aligned", someNotAligned},
		{[]engine.Status{aligned, late}, "Running: 1 of 2 sources aligned", failing},
	} {
		line, h := summarize(tc.statuses)
		if line != tc.line || h != tc.health {
			t.Errorf("%+v: got %q, %v", tc.statuses, line, h)
		}
	}
}
