// Package pipe publishes, on the named pipe \\.\pipe\srtrelay-sync-frontend, when the frames the
// frontend is handing vMix were rendered (AGENTS.md, "Parker's decisions"). A client that
// connects stays connected, and reads a line every lineInterval: this computer's time, as
// ChronoTV's status bar writes it, with the clock slide after its Z, as
// 2026-12-12 05:04:48.942Z-2s, which reads as that time less 2 s.
package pipe

import (
	"errors"
	"fmt"
	"net"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/Microsoft/go-winio"
	"github.com/regulad/srtrelay-sync-frontend/internal/diagnostics"
)

// Path is the pipe's name.
const Path = `\\.\pipe\srtrelay-sync-frontend`

// securityDescriptor lets anyone on the machine read the pipe, and only the owner, SYSTEM and
// administrators do anything more, such as make an instance of it. Network logons are denied,
// beside the pipe's own refusal of remote clients (go-winio's ListenPipe sets
// FILE_PIPE_REJECT_REMOTE_CLIENTS).
const securityDescriptor = "D:P(D;;GA;;;NU)(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;OW)(A;;GR;;;WD)"

// lineInterval is how often a client reads a line: about once a frame at 60 frames a second.
const lineInterval = time.Second / 60

// writeTimeout is how long a client may go without reading before it's disconnected. The pipe
// has no buffer, so a line waits until its client reads it, and is never older than this.
const writeTimeout = time.Second

// timeLayout is ChronoTV's DEFAULT_FORMAT, %Y-%m-%d %H:%M:%S.%3NZ, in Go's layout
// (crates/chronotv-clock-format in regulad/ChronoTV). Both truncate the milliseconds.
const timeLayout = "2006-01-02 15:04:05.000Z"

// Listen takes the pipe's name. It fails while anything else holds it, the frontend's running
// copy or another program: go-winio creates the pipe's first instance only where no pipe of
// that name exists.
func Listen() (net.Listener, error) {
	return listen(Path)
}

func listen(path string) (net.Listener, error) {
	// Buffers of 0 bytes, go-winio's default, leave a write waiting until its client reads it.
	return winio.ListenPipe(path, &winio.PipeConfig{SecurityDescriptor: securityDescriptor})
}

// clients counts the pipe's clients, for the frontend's usage statistics (AGENTS.md,
// "Diagnostics"): how many Serve has accepted, how many are connected, and the most connected at
// once since Clients last read it.
var clients struct{ accepted, connected, peak atomic.Int64 }

// Clients returns how many clients Serve has accepted, and the most connected at once since
// Clients was last called, which it then starts counting again from how many are connected.
func Clients() (accepted, peak int64) {
	return clients.accepted.Load(), clients.peak.Swap(clients.connected.Load())
}

// connect counts a client in.
func connect() {
	clients.accepted.Add(1)
	n := clients.connected.Add(1)
	for p := clients.peak.Load(); n > p && !clients.peak.CompareAndSwap(p, n); p = clients.peak.Load() {
	}
}

// Serve writes lines to every client of ln, with the clock slide that slide returns, until ln is
// closed. It then disconnects the clients, and returns once all of them are.
func Serve(ln net.Listener, slide func() time.Duration) error {
	closed := make(chan struct{})
	var group sync.WaitGroup
	defer func() {
		close(closed)
		group.Wait()
	}()
	for {
		conn, err := ln.Accept()
		if errors.Is(err, winio.ErrPipeListenerClosed) {
			return nil
		} else if err != nil {
			return err
		}
		connect()
		group.Go(func() {
			defer clients.connected.Add(-1)
			defer diagnostics.Recover("writing to a client of the named pipe", nil)
			stream(conn, slide, closed)
		})
	}
}

// stream writes a line to conn every lineInterval, until the client leaves or stops reading, or
// closed is closed.
func stream(conn net.Conn, slide func() time.Duration, closed <-chan struct{}) {
	defer conn.Close()
	ticker := time.NewTicker(lineInterval)
	defer ticker.Stop()
	for {
		conn.SetWriteDeadline(time.Now().Add(writeTimeout))
		if _, err := conn.Write(Line(time.Now(), slide())); err != nil {
			return
		}
		select {
		case <-closed:
			return
		case <-ticker.C:
		}
	}
}

// Line is the line a client reads at the instant now, with the clock slide slide, its line feed
// included.
func Line(now time.Time, slide time.Duration) []byte {
	return fmt.Appendf(nil, "%s%s\n", now.UTC().Format(timeLayout), SlideSuffix(slide))
}

// SlideSuffix is the clock slide as ChronoTV's status bar writes it after the time's Z: nothing
// where there's none, and otherwise the seconds, signed, to the millisecond and no further than
// it takes, as -10s, -4.5s and -0.25s. It's a port of slide_suffix in ChronoTV's
// crates/chronotv-clock-format, whose tests TestSlideSuffix repeats.
func SlideSuffix(slide time.Duration) string {
	ms := slide.Milliseconds()
	if ms == 0 {
		return ""
	}
	sign := "+"
	if ms < 0 {
		sign, ms = "-", -ms
	}
	seconds, fraction := ms/1000, ms%1000
	if fraction == 0 {
		return fmt.Sprintf("%s%ds", sign, seconds)
	}
	return fmt.Sprintf("%s%d.%ss", sign, seconds, strings.TrimRight(fmt.Sprintf("%03d", fraction), "0"))
}
