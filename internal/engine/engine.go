// Package engine runs srtrelay's server on loopback, with its alignment on, and calls each
// source into it as a publisher, so that srtrelay lines the sources up by their MISB ST 0604
// time stamps and receivers play them from loopback (AGENTS.md, "Scope").
package engine

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"sync"
	"time"

	"github.com/regulad/srtrelay-sync-frontend/internal/diagnostics"
	"github.com/voc/srtrelay/auth"
	"github.com/voc/srtrelay/relay"
	"github.com/voc/srtrelay/srt"
	"github.com/voc/srtrelay/stream"
	"github.com/voc/srtrelay/timesync"
)

// The server's settings, srtrelay's defaults but for the latency (config/config.go in
// srtrelay): 120 ms, SRT's default, which is all loopback needs, as Parker decided.
const (
	LatencyMs  = 120
	packetSize = 1316
	bufferSize = 384000
)

// Hostname is the loopback address receivers call.
const Hostname = "127.0.0.1"

// Port is the loopback port receivers call, srtrelay's default, as Parker decided.
const Port = 1337

// Config is what the engine runs.
type Config struct {
	Sources []Source
	// Slide is the clock slide, in ChronoTV's sign: how far behind real time, as a negative
	// duration, receivers get each frame (AGENTS.md, "Parker's decisions").
	Slide time.Duration
	// Port is the loopback port receivers call; Port if 0.
	Port uint16
}

// Engine is a running server and its callers.
type Engine struct {
	server  *srt.Server
	sync    *timesync.Manager
	callers []*caller
	cancel  context.CancelFunc
	done    sync.WaitGroup
}

// MaxSlide is the clock slide furthest behind real time that the engine takes: an hour, ChronoTV's
// SLIDE_MIN_NS (crates/chronotv-obs/src/clock.rs in regulad/ChronoTV). srtrelay holds every
// source's packets for the slide's length, so an hour of a 10 Mb/s source is 4.5 GB.
const MaxSlide = -time.Hour

// RelayStreamID is the stream ID that receivers play the source named name with, as srtrelay
// writes it (stream/streamid.go): play/<name>. A name with a slash in it has none.
func RelayStreamID(name string) (string, error) {
	id, err := stream.NewStreamID(name, "", stream.ModePlay)
	if err != nil {
		return "", err
	}
	return id.String(), nil
}

// Validate reports what of cfg the engine can't run.
func Validate(cfg Config) error {
	if cfg.Slide >= 0 {
		return errors.New("the clock slide has to be behind real time")
	}
	if cfg.Slide < MaxSlide {
		return fmt.Errorf("the clock slide can't be further behind real time than %g s", MaxSlide.Seconds())
	}
	names := map[string]bool{}
	for _, s := range cfg.Sources {
		_, idErr := RelayStreamID(s.Name)
		switch {
		case s.Name == "":
			return errors.New("every source needs a name")
		case idErr != nil:
			return fmt.Errorf("the source %q can't have a slash in its name", s.Name)
		case names[s.Name]:
			return fmt.Errorf("two sources are named %q", s.Name)
		case s.Hostname == "":
			return fmt.Errorf("the source %q needs a hostname", s.Name)
		case s.Port == 0:
			return fmt.Errorf("the source %q needs a port", s.Name)
		}
		names[s.Name] = true
	}
	return nil
}

// Start listens on loopback and calls every source. It returns an error if cfg isn't valid
// or the port can't be listened on.
func Start(cfg Config) (*Engine, error) {
	if err := Validate(cfg); err != nil {
		return nil, err
	}
	port := cfg.Port
	if port == 0 {
		port = Port
	}
	address := netip.AddrPortFrom(netip.MustParseAddr(Hostname), port)
	// gosrt binds its listener with SO_REUSEADDR (net_windows.go, ListenControl), with which
	// Windows lets a socket bind a port that another socket holds, so its listen succeeds on a
	// taken port. A bind without it fails there instead.
	probe, err := net.ListenPacket("udp", address.String())
	if err != nil {
		return nil, fmt.Errorf("listening on %v: %w", address, err)
	}
	probe.Close()
	ctx, cancel := context.WithCancel(context.Background())
	manager := timesync.NewManager(timesync.Config{TargetLatency: -cfg.Slide})
	server := srt.NewServer(&srt.Config{
		Server: srt.ServerConfig{
			Addresses: []netip.AddrPort{address},
			// The address receivers call, which GetStatistics would otherwise guess from the
			// computer's name, and log.
			PublicAddress: address.String(),
			LatencyMs:     LatencyMs,
			PacketSize:    packetSize,
			// Receivers only play: publishers are the engine's own callers, which hand their
			// connections to the server directly, where no authenticator looks at them.
			Auth: auth.NewStaticAuth(auth.StaticAuthConfig{Allow: []string{"play/*"}}),
			Sync: manager,
		},
		Relay: relay.RelayConfig{BufferSize: bufferSize, PacketSize: packetSize},
	})
	if err := server.Listen(ctx); err != nil {
		cancel()
		return nil, fmt.Errorf("listening on %v: %w", address, err)
	}
	e := &Engine{server: server, sync: manager, cancel: cancel}
	e.done.Add(1)
	go func() {
		defer e.done.Done()
		defer diagnostics.Recover("srtrelay's alignment", nil)
		manager.Run(ctx)
	}()
	for _, source := range cfg.Sources {
		c := &caller{source: source, server: server}
		e.callers = append(e.callers, c)
		e.done.Add(1)
		go func() {
			defer e.done.Done()
			// A panic stops this source alone.
			defer diagnostics.Recover("calling a source", c.panicked)
			c.run(ctx)
		}()
	}
	return e, nil
}

// Stop hangs up on every source, closes the port, and waits for both.
func (e *Engine) Stop() {
	e.cancel()
	e.server.Wait()
	e.done.Wait()
}

// Status is a source's state.
type Status struct {
	Name string
	// Connected is whether the source's call is up.
	Connected bool
	// Err is why the last call ended or failed, or why srtrelay refused to publish it, if it
	// did.
	Err error
	// State is srtrelay's state of the source's alignment, such as "aligned", "waiting",
	// "no_stamps" or "dropped" (timesync/manager.go), empty while it isn't connected. A source
	// srtrelay dropped stays "dropped", with the latency it was dropped at, while its caller
	// publishes the call again or calls again, until the source gets past waiting.
	State string
	// Latency is from capture, by the source's time stamps, to its arrival here, if
	// HasLatency. srtrelay drops a source whose latency is beyond the clock slide's length,
	// or negative.
	Latency    time.Duration
	HasLatency bool
	// Receivers is how many receivers play the source's relay stream, as vMix's inputs do, by
	// srtrelay's count of the stream's clients (relay/relay.go).
	Receivers int
}

// Statuses reports every source, in the order of the Config.
func (e *Engine) Statuses() []Status {
	stats := map[string]timesync.StreamStatistics{}
	for _, st := range e.sync.Statistics() {
		stats[st.Name] = st
	}
	receivers := map[string]int{}
	for _, st := range e.server.GetStatistics() {
		receivers[st.Name] = st.Clients
	}
	statuses := make([]Status, len(e.callers))
	for i, c := range e.callers {
		var st *timesync.StreamStatistics
		if s, ok := stats[c.source.Name]; ok {
			st = &s
		}
		statuses[i] = c.status(st)
		statuses[i].Receivers = receivers[c.source.Name]
		c.seeReceivers(statuses[i].Receivers)
	}
	return statuses
}

// Usage reports every source's run so far, in the order of the Config. Its delays, states and
// receivers are what Statuses saw, which the window calls for twice a second.
func (e *Engine) Usage() []Usage {
	usage := make([]Usage, len(e.callers))
	for i, c := range e.callers {
		c.mu.Lock()
		usage[i] = c.usage
		c.mu.Unlock()
	}
	return usage
}
