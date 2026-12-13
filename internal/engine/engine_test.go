package engine

import (
	"context"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	gosrt "github.com/datarhei/gosrt"
)

// srtrelayFile is the path of a file of srtrelay's, at the commit go.mod takes.
func srtrelayFile(t *testing.T, name string) string {
	t.Helper()
	out, err := exec.Command("go", "list", "-m", "-f", "{{.Dir}}", "github.com/voc/srtrelay").Output()
	if err != nil {
		t.Fatalf("finding srtrelay's module: %v", err)
	}
	return filepath.Join(strings.TrimSpace(string(out)), filepath.FromSlash(name))
}

// freePort is a UDP port on loopback that nothing holds.
func freePort(t *testing.T) uint16 {
	t.Helper()
	c, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	return uint16(c.LocalAddr().(*net.UDPAddr).Port)
}

// serve listens on port and sends every caller whose stream ID is streamID the file at path,
// over and over, until the test ends. It counts the calls it accepted.
func serve(t *testing.T, port uint16, streamID, path string) *atomic.Int32 {
	t.Helper()
	var calls atomic.Int32
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	ln, err := gosrt.Listen("srt", net.JoinHostPort("127.0.0.1", strconv.Itoa(int(port))), gosrt.DefaultConfig())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(ln.Close)
	go func() {
		for {
			req, err := ln.Accept2()
			if err != nil {
				return
			}
			if req.StreamId() != streamID {
				req.Reject(gosrt.REJ_PEER)
				continue
			}
			conn, err := req.Accept()
			if err != nil {
				continue
			}
			calls.Add(1)
			go func() {
				defer conn.Close()
				for {
					for i := 0; i < len(data); i += 1316 {
						if _, err := conn.Write(data[i:min(i+1316, len(data))]); err != nil {
							return
						}
						time.Sleep(time.Millisecond)
					}
				}
			}()
		}
	}()
	return &calls
}

// waitFor polls the engine's statuses until ok holds for the source at index, or fails the
// test at the deadline.
func waitFor(t *testing.T, e *Engine, index int, ok func(Status) bool) Status {
	t.Helper()
	deadline := time.Now().Add(15 * time.Second)
	var s Status
	for time.Now().Before(deadline) {
		s = e.Statuses()[index]
		if ok(s) {
			return s
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("source %q never got there: last %+v", s.Name, s)
	return s
}

func TestEngine(t *testing.T) {
	untimed, timed := freePort(t), freePort(t)
	// A stream without time stamps, which srtrelay passes straight through.
	serve(t, untimed, "live/untimed", srtrelayFile(t, "mpegts/h264_long.ts"))
	// A stream stamped long before now, which srtrelay drops as too late.
	timedCalls := serve(t, timed, "live/timed", srtrelayFile(t, "testdata/h264_0604.ts"))

	port := freePort(t)
	e, err := Start(Config{
		Sources: []Source{
			{Name: "untimed", Hostname: "127.0.0.1", Port: untimed, StreamID: "live/untimed"},
			{Name: "timed", Hostname: "127.0.0.1", Port: timed, StreamID: "live/timed"},
		},
		Slide: -2 * time.Second,
		Port:  port,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer e.Stop()

	waitFor(t, e, 0, func(s Status) bool { return s.Connected && s.State != "" })
	dropped := waitFor(t, e, 1, func(s Status) bool { return s.State == "dropped" })
	if !dropped.HasLatency || dropped.Latency < time.Hour {
		t.Errorf("dropped source's latency: %+v", dropped)
	}
	// srtrelay drops the timed stream each time it's published, and its caller publishes the
	// same call again rather than calling again.
	deadline := time.Now().Add(15 * time.Second)
	for publishes := 0; publishes < 3; {
		if time.Now().After(deadline) {
			t.Fatalf("the dropped source was published %d times", publishes)
		}
		time.Sleep(50 * time.Millisecond)
		e.callers[1].mu.Lock()
		publishes = e.callers[1].publishes
		e.callers[1].mu.Unlock()
	}
	if calls := timedCalls.Load(); calls != 1 {
		t.Errorf("the dropped source was called %d times, want 1", calls)
	}
	if s := e.Statuses()[1]; !s.Connected || s.State != "dropped" {
		t.Errorf("the dropped source after publishing again: %+v", s)
	}

	// A receiver plays the untimed stream from loopback, as vMix's input does.
	config := gosrt.DefaultConfig()
	config.StreamId = "play/untimed"
	conn, err := gosrt.Dial("srt", net.JoinHostPort("127.0.0.1", strconv.Itoa(int(port))), config)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	go func() {
		<-ctx.Done()
		conn.Close()
	}()
	buf := make([]byte, 1500)
	received := 0
	for received < 100*1316 {
		n, err := conn.Read(buf)
		if err != nil {
			t.Fatalf("after %d bytes: %v", received, err)
		}
		received += n
	}
	if got := e.Statuses()[0].Receivers; got != 1 {
		t.Errorf("the untimed stream's receivers: %d, want 1", got)
	}

	// What the usage statistics count of the run.
	usage := e.Usage()
	if u := usage[0]; u.Calls != 1 || u.Drops != 0 || u.MaxReceivers != 1 || u.Panicked {
		t.Errorf("the untimed source's usage: %+v", u)
	}
	if u := usage[1]; u.Calls != 1 || u.Drops < 2 || u.State != "dropped" || !u.HasDelay || u.MaxDelay < time.Hour {
		t.Errorf("the dropped source's usage: %+v", u)
	}
}

func TestStartRefusesTakenPort(t *testing.T) {
	port := freePort(t)
	first, err := Start(Config{Slide: -time.Second, Port: port})
	if err != nil {
		t.Fatal(err)
	}
	defer first.Stop()
	if second, err := Start(Config{Slide: -time.Second, Port: port}); err == nil {
		second.Stop()
		t.Fatal("a second engine listened on the same port")
	}
}

func TestRelayStreamID(t *testing.T) {
	// vMix's inputs called srtrelay with play/<name> in Parker's productions.
	if id, err := RelayStreamID("cam1"); err != nil || id != "play/cam1" {
		t.Errorf("cam1: %q, %v", id, err)
	}
	if id, err := RelayStreamID("a/b"); err == nil {
		t.Errorf("a/b: %q", id)
	}
}

func TestValidate(t *testing.T) {
	source := Source{Name: "cam", Hostname: "example.com", Port: 1337, StreamID: "play/cam"}
	for _, tc := range []struct {
		name string
		cfg  Config
		ok   bool
	}{
		{"valid", Config{Slide: -2 * time.Second, Sources: []Source{source}}, true},
		{"slide ahead", Config{Slide: time.Second}, false},
		{"no slide", Config{}, false},
		{"slide too far", Config{Slide: MaxSlide - time.Second}, false},
		{"duplicate", Config{Slide: -time.Second, Sources: []Source{source, source}}, false},
		{"slash", Config{Slide: -time.Second, Sources: []Source{{Name: "a/b", Hostname: "h", Port: 1}}}, false},
		{"no name", Config{Slide: -time.Second, Sources: []Source{{Hostname: "h", Port: 1}}}, false},
		{"no port", Config{Slide: -time.Second, Sources: []Source{{Name: "a", Hostname: "h"}}}, false},
	} {
		if err := Validate(tc.cfg); (err == nil) != tc.ok {
			t.Errorf("%s: %v", tc.name, err)
		}
	}
}
