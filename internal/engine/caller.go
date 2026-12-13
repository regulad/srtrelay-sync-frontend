package engine

import (
	"context"
	"errors"
	"net"
	"strconv"
	"sync"
	"time"

	gosrt "github.com/datarhei/gosrt"
	"github.com/regulad/srtrelay-sync-frontend/internal/diagnostics"
	"github.com/voc/srtrelay/srt"
	"github.com/voc/srtrelay/timesync"
)

// Source is a stream to call, in the fields of vMix's SRT input (AGENTS.md, "Parker's
// decisions").
type Source struct {
	// Name is the stream's name on loopback, which receivers play by its RelayStreamID.
	Name     string
	Hostname string
	Port     uint16
	// StreamID is the source's own stream ID, which the caller calls it with: the window's
	// Source Stream ID. Sources on different hosts may share one.
	StreamID string
}

// How long a caller waits before calling again, after a call fails or ends, and before
// publishing a call again that srtrelay's server refused.
const redialDelay = 2 * time.Second

// How long a caller reads a call that srtrelay dropped before publishing it again: long enough
// for srtrelay to free the stream's name, which it does just after dropping the stream
// (relay/relay.go, Publish).
const republishDelay = 100 * time.Millisecond

// errRefused is why srtrelay's server refused to publish a call before reading from it: another
// publisher holds the name.
var errRefused = errors.New("srtrelay refused to publish the stream: is its name taken?")

// errPanicked is why a caller stopped after a panic, which diagnostics.Recover stopped.
var errPanicked = errors.New("an internal error stopped calling the source; Start/Restart calls it again")

// Usage is a source's run, as the frontend's usage statistics count it (AGENTS.md,
// "Diagnostics").
type Usage struct {
	// Calls is how many calls to the source got through, and DialFailures how many didn't.
	Calls, DialFailures int
	// Drops and Refusals are how many times srtrelay dropped a call of the source, or refused to
	// publish one.
	Drops, Refusals int
	// Hangups is how many calls ended on a read's error.
	Hangups int
	// Delay is the source's last delay, from capture to its arrival here, and MaxDelay its
	// longest, as Statuses saw them, if HasDelay.
	Delay, MaxDelay time.Duration
	HasDelay        bool
	// State is srtrelay's last state of the source's alignment that Statuses saw.
	State string
	// MaxReceivers is the most receivers Statuses saw play the source.
	MaxReceivers int
	// Panicked is whether a panic stopped the source's caller.
	Panicked bool
}

type caller struct {
	source Source
	server *srt.Server

	mu        sync.Mutex
	connected bool
	err       error
	// tracker follows the current call's time stamps, as srtrelay's own tracker of the
	// stream does, so that the call's latency is known after srtrelay drops the stream and
	// forgets its own (timesync/manager.go).
	tracker *timesync.Tracker
	// dropped is the latency of the last call srtrelay dropped, kept until a later call has
	// a latency of its own.
	dropped    time.Duration
	hasDropped bool
	// publishes counts the times the caller has handed srtrelay a call, which the tests read.
	publishes int
	usage     Usage
}

// panicked stops the caller after diagnostics.Recover stopped a panic in it.
func (c *caller) panicked() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.connected, c.tracker, c.err = false, nil, errPanicked
	c.usage.Panicked = true
}

// run calls the source, hands the call to srtrelay as a publisher of the source's name, and
// calls again whenever the call fails or ends, until ctx is done.
func (c *caller) run(ctx context.Context) {
	address := net.JoinHostPort(c.source.Hostname, strconv.Itoa(int(c.source.Port)))
	for {
		config := gosrt.DefaultConfig()
		config.StreamId = c.source.StreamID
		conn, err := dial(ctx, address, config)
		if err == nil {
			c.mu.Lock()
			c.usage.Calls++
			c.mu.Unlock()
			c.handle(ctx, conn)
		} else if ctx.Err() == nil {
			c.mu.Lock()
			c.err = err
			c.usage.DialFailures++
			c.mu.Unlock()
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(redialDelay):
		}
	}
}

// dial calls address, giving up when ctx is done.
func dial(ctx context.Context, address string, config gosrt.Config) (gosrt.Conn, error) {
	type result struct {
		conn gosrt.Conn
		err  error
	}
	results := make(chan result, 1)
	go func() {
		defer diagnostics.Recover("calling a source", func() { results <- result{nil, errPanicked} })
		conn, err := gosrt.Dial("srt", address, config)
		results <- result{conn, err}
	}()
	select {
	case r := <-results:
		return r.conn, r.err
	case <-ctx.Done():
		go func() {
			defer diagnostics.Recover("hanging up on a source", nil)
			if r := <-results; r.conn != nil {
				r.conn.Close()
			}
		}()
		return nil, ctx.Err()
	}
}

// handle runs srtrelay's own publishing path on the call, alignment included, until a read
// from the call fails or ctx is done. A call that srtrelay drops or refuses stays up, and is
// published again.
func (c *caller) handle(ctx context.Context, conn gosrt.Conn) {
	callCtx, hangUp := context.WithCancel(ctx)
	defer hangUp()
	go func() {
		defer diagnostics.Recover("hanging up on a source", nil)
		<-callCtx.Done()
		conn.Close()
	}()
	call := &call{Conn: conn, tracker: timesync.NewTracker()}
	c.mu.Lock()
	c.connected, c.err, c.tracker = true, nil, call.tracker
	c.mu.Unlock()
	defer func() {
		c.mu.Lock()
		c.connected, c.tracker = false, nil
		c.mu.Unlock()
	}()

	for {
		p := &publisher{call: call, streamID: "publish/" + c.source.Name}
		c.mu.Lock()
		c.err = nil
		c.publishes++
		c.mu.Unlock()

		c.server.Handle(callCtx, p)

		// srtrelay's publishing path ends on a read's error, or on its stream's refusal of a
		// packet, which it gives only for a stream it dropped (srt/server.go, publish). So a
		// publication that ends after reads without an error, while ctx isn't done, is one
		// srtrelay dropped, and one that ends before any read is one it refused.
		if ctx.Err() != nil {
			return
		}
		snapshot := call.tracker.Snapshot()
		wait := republishDelay
		c.mu.Lock()
		switch {
		case p.readErr != nil:
			c.err = p.readErr
			c.usage.Hangups++
			c.mu.Unlock()
			return
		case !p.read:
			c.err, wait = errRefused, redialDelay
			c.usage.Refusals++
		default:
			c.usage.Drops++
			if snapshot.Ready() {
				c.dropped, c.hasDropped = snapshot.Latency, true
			}
		}
		c.mu.Unlock()

		if err := call.discard(wait); err != nil {
			if ctx.Err() == nil {
				c.mu.Lock()
				c.err = err
				c.usage.Hangups++
				c.mu.Unlock()
			}
			return
		}
	}
}

// call is a call to a source. Its reads feed its tracker, at their arrival, as srtrelay's
// publishing path times them.
type call struct {
	gosrt.Conn
	tracker *timesync.Tracker
}

func (c *call) Read(b []byte) (int, error) {
	n, err := c.Conn.Read(b)
	if n > 0 {
		c.tracker.Write(b[:n], time.Now())
	}
	return n, err
}

// discard reads the call for d without publishing what it reads, so that srtrelay, once it
// publishes the call again, times each packet by its arrival rather than by when a backlog of
// them was read.
func (c *call) discard(d time.Duration) error {
	buf := make([]byte, gosrt.MAX_PAYLOAD_SIZE)
	for deadline := time.Now().Add(d); time.Now().Before(deadline); {
		if _, err := c.Read(buf); err != nil {
			return err
		}
	}
	return nil
}

// publisher is one publication of a call, as srtrelay's server sees it. Server.Handle publishes
// or plays by the connection's stream ID, so the publisher reports the local stream it
// publishes in place of the stream ID the source was called with. Server.Handle closes the
// connection it handled (srt/server.go), so Close leaves the call up, for its caller to publish
// again or hang up.
type publisher struct {
	*call
	streamID string

	// Only Server.Handle's goroutine reads these, and handle once that has returned.
	read    bool
	readErr error
}

func (p *publisher) StreamId() string { return p.streamID }

func (p *publisher) Close() error { return nil }

func (p *publisher) Read(b []byte) (int, error) {
	n, err := p.call.Read(b)
	p.read, p.readErr = true, err
	return n, err
}

// status reports the source, given srtrelay's statistics of its stream, if it has any.
func (c *caller) status(st *timesync.StreamStatistics) Status {
	c.mu.Lock()
	defer c.mu.Unlock()
	s := Status{Name: c.source.Name, Connected: c.connected, Err: c.err}
	if c.connected && st != nil {
		s.State = st.State
		if snapshot := c.tracker.Snapshot(); snapshot.Ready() {
			s.Latency, s.HasLatency = snapshot.Latency, true
		}
		// srtrelay drops a late stream as it leaves waiting, so a call still waiting may be
		// dropped as the last one was.
		if st.State != "waiting" {
			c.hasDropped = false
		}
	}
	if c.hasDropped {
		s.State, s.Latency, s.HasLatency = "dropped", c.dropped, true
	}
	if s.HasLatency {
		c.usage.Delay, c.usage.HasDelay = s.Latency, true
		c.usage.MaxDelay = max(c.usage.MaxDelay, s.Latency)
	}
	c.usage.State = s.State
	return s
}

// seeReceivers records that Statuses saw n receivers play the source.
func (c *caller) seeReceivers(n int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.usage.MaxReceivers = max(c.usage.MaxReceivers, n)
}
