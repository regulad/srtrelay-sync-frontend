package vmix

import (
	"fmt"
	"net/netip"
	"strings"

	"github.com/regulad/srtrelay-sync-frontend/internal/engine"
	"github.com/regulad/srtrelay-sync-frontend/internal/settings"
)

// Relay is where vMix's inputs call the frontend.
type Relay struct {
	Hostname  string
	Port      int
	LatencyMs int
}

// Adopted is an input that Adopt pointed at the relay, and the source it plays there.
type Adopted struct {
	Input  Input
	Source string
}

// Skipped is an input that Adopt left as it was, and why: Reason in words, and Code as the
// frontend's usage statistics count it (AGENTS.md, "Diagnostics").
type Skipped struct {
	Input  Input
	Code   string
	Reason string
}

// Adoption is what Adopt makes of a preset.
type Adoption struct {
	// Preset is the preset with every adopted input pointed at the relay, or nil if none was.
	Preset []byte
	// Document is the document with a source for each adopted input that none of its sources
	// matched, and every source named.
	Document settings.Document
	Adopted  []Adopted
	Skipped  []Skipped
}

// Adopt takes the preset's SRT callers into doc as sources, and points each at its source's
// relay stream. A caller whose hostname, port and stream ID match a source's plays that source;
// the rest each get a source of their own, named by its slot.
func Adopt(preset []byte, doc settings.Document, relay Relay) (Adoption, error) {
	inputs, err := Inputs(preset)
	if err != nil {
		return Adoption{}, err
	}
	// An input that already calls the relay plays a stream that doc may not define. A new source
	// never takes its name, which would put another camera on that input.
	played := map[string]bool{}
	for _, in := range inputs {
		if callsRelay(in, relay) {
			played[in.StreamID] = true
		}
	}
	a := Adoption{Document: doc.Named()}
	targets := map[int]Target{}
	for _, in := range inputs {
		if code, reason := a.skip(in, relay); code != "" {
			a.Skipped = append(a.Skipped, Skipped{in, code, reason})
			continue
		}
		name := a.source(in, played)
		id, err := engine.RelayStreamID(name)
		if err != nil {
			return Adoption{}, fmt.Errorf("the source %q can't have a slash in its name", name)
		}
		targets[in.Number] = Target{Hostname: relay.Hostname, Port: relay.Port, StreamID: id, LatencyMs: relay.LatencyMs}
		a.Adopted = append(a.Adopted, Adopted{in, name})
	}
	if len(targets) == 0 {
		return a, nil
	}
	if a.Preset, err = Rewrite(preset, targets); err != nil {
		return Adoption{}, err
	}
	return a, nil
}

// skip says why the input isn't adopted, as a code and in words, or nothing if it is.
func (a *Adoption) skip(in Input, relay Relay) (code, reason string) {
	switch {
	case in.StreamType == StreamTypeListener:
		return "listener", "it's a listener"
	case in.StreamType == StreamTypeRendezvous:
		return "rendezvous", "it's a rendezvous input"
	case in.StreamType != StreamTypeCaller:
		return "stream_type", fmt.Sprintf("its Stream Type, %d, isn't one this frontend knows", in.StreamType)
	case in.Hostname == "":
		return "no_hostname", "it has no hostname"
	case in.Port == 0:
		return "no_port", "it has no port"
	case in.Passphrase:
		return "passphrase", "it has a passphrase, and the frontend doesn't support SRT's encryption"
	case callsRelay(in, relay):
		return "calls_relay", "it already calls the frontend"
	case !in.Rewritable:
		return "unrewritable", "it isn't saved as vMix 30 saves SRT inputs"
	}
	return "", ""
}

// callsRelay reports whether the input is a caller that already calls the relay.
func callsRelay(in Input, relay Relay) bool {
	return in.StreamType == StreamTypeCaller && in.Port == relay.Port && isLoopback(in.Hostname)
}

func isLoopback(host string) bool {
	if strings.EqualFold(host, "localhost") {
		return true
	}
	addr, err := netip.ParseAddr(withoutBrackets(host))
	return err == nil && addr.IsLoopback()
}

// withoutBrackets is an IPv6 address without the brackets a URL puts around it, which the frontend's
// callers add themselves, and any other hostname as it is.
func withoutBrackets(host string) string {
	if inner, ok := strings.CutPrefix(host, "["); ok && strings.HasSuffix(inner, "]") {
		if addr, err := netip.ParseAddr(strings.TrimSuffix(inner, "]")); err == nil {
			return addr.String()
		}
	}
	return host
}

// source is the name of the source that plays the input: the document's source that matches it,
// or a new one, whose relay stream no input plays yet.
func (a *Adoption) source(in Input, played map[string]bool) string {
	host := withoutBrackets(in.Hostname)
	for _, s := range a.Document.Sources {
		if strings.EqualFold(s.Hostname, host) && int(s.Port) == in.Port && s.StreamID == in.StreamID {
			return s.Name
		}
	}
	taken := map[string]bool{}
	for _, s := range a.Document.Sources {
		taken[s.Name] = true
	}
	var name string
	for i := len(a.Document.Sources); ; i++ {
		name = settings.DefaultName(i)
		// A slot's name has no slash, so it has a relay stream.
		id, _ := engine.RelayStreamID(name)
		if !taken[name] && !played[id] {
			break
		}
	}
	a.Document.Sources = append(a.Document.Sources, settings.Source{
		Name: name, Hostname: host, Port: uint16(in.Port), StreamID: in.StreamID,
	})
	return name
}
