package pipe

import (
	"bufio"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"strings"
	"testing"
	"time"

	"github.com/Microsoft/go-winio"
)

// ChronoTV's own tests of slide_suffix, in crates/chronotv-clock-format.
func TestSlideSuffix(t *testing.T) {
	for _, c := range []struct {
		slide time.Duration
		want  string
	}{
		{0, ""},
		{-999_999 * time.Nanosecond, ""}, // under a millisecond
		{-10 * time.Second, "-10s"},
		{-4500 * time.Millisecond, "-4.5s"},
		{-250 * time.Millisecond, "-0.25s"},
		{-4004 * time.Millisecond, "-4.004s"},
		{-time.Millisecond, "-0.001s"},
		// A slide is never ahead, but the sign says so if it is.
		{2 * time.Second, "+2s"},
	} {
		if got := SlideSuffix(c.slide); got != c.want {
			t.Errorf("SlideSuffix(%v) = %q, want %q", c.slide, got, c.want)
		}
	}
}

// After ChronoTV's default format's Z, as its status bar shows it, at ChronoTV's instant.
func TestLine(t *testing.T) {
	instant := time.Unix(1_796_763_845, 117_999_999)
	if got, want := string(Line(instant, -10*time.Second)), "2026-12-08 21:04:05.117Z-10s\n"; got != want {
		t.Errorf("Line = %q, want %q", got, want)
	}
}

// testPath is a pipe name of the test's own, so that the test runs beside a running frontend.
func testPath() string {
	b := make([]byte, 8)
	rand.Read(b)
	return Path + "-test-" + hex.EncodeToString(b)
}

func dial(t *testing.T, path string) net.Conn {
	t.Helper()
	timeout := time.Second
	conn, err := winio.DialPipe(path, &timeout)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return conn
}

// readTime reads a line, and the time it gives, less the slide it gives.
func readTime(t *testing.T, r *bufio.Reader) time.Time {
	t.Helper()
	line, err := r.ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	at, ok := strings.CutSuffix(line, "-2s\n")
	if !ok {
		t.Fatalf("not a line with a slide of -2 s: %q", line)
	}
	got, err := time.Parse(timeLayout, at)
	if err != nil {
		t.Fatal(err)
	}
	return got.Add(-2 * time.Second)
}

func TestServe(t *testing.T) {
	path := testPath()
	ln, err := listen(path)
	if err != nil {
		t.Fatal(err)
	}
	served := make(chan error, 1)
	acceptedBefore, _ := Clients()
	go func() { served <- Serve(ln, func() time.Duration { return -2 * time.Second }) }()

	if second, err := listen(path); err == nil {
		second.Close()
		t.Error("a second listener took the pipe's name")
	}

	// Two clients at once, each reading lines as they come.
	readers := []*bufio.Reader{bufio.NewReader(dial(t, path)), bufio.NewReader(dial(t, path))}
	for _, r := range readers {
		var last time.Time
		for range 30 {
			got := readTime(t, r)
			if d := time.Now().Add(-2 * time.Second).Sub(got); d < 0 || d > writeTimeout {
				t.Errorf("read %v, %v before the slid clock", got, d)
			}
			if got.Before(last) {
				t.Errorf("read %v after %v", got, last)
			}
			last = got
		}
	}
	// The usage statistics count both, and both at once.
	if accepted, peak := Clients(); accepted-acceptedBefore != 2 || peak != 2 {
		t.Errorf("Clients counted %d accepted and %d at once, want 2 and 2", accepted-acceptedBefore, peak)
	}

	// A client that stops reading is disconnected, and reads no line older than writeTimeout.
	stalled := dial(t, path)
	time.Sleep(writeTimeout + 500*time.Millisecond)
	r := bufio.NewReader(stalled)
	for lines := 0; ; lines++ {
		line, err := r.ReadString('\n')
		if errors.Is(err, io.EOF) {
			break
		} else if err != nil {
			t.Fatal(err)
		}
		if lines > 0 {
			t.Fatalf("a client that stopped reading read %d lines, the last %q", lines+1, line)
		}
	}

	// Closing the listener disconnects every client.
	ln.Close()
	for _, r := range readers {
		if _, err := io.ReadAll(r); err != nil {
			t.Error(err)
		}
	}
	select {
	case err := <-served:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * writeTimeout):
		t.Fatal("Serve didn't return once the listener closed")
	}
}
