// Package vmix reads and rewrites vMix's presets, and asks vMix which preset it has open, through
// what vMix saves and serves as it ships (AGENTS.md, "Parker's decisions").
package vmix

import (
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"maps"
	"slices"
	"strconv"
	"strings"
)

// The Stream Types of SRT inputs in presets (AGENTS.md, "Measuring vMix").
const (
	StreamTypeCaller     = 200
	StreamTypeListener   = 201
	StreamTypeRendezvous = 202
)

// srtType is an SRT input's Type in presets.
const srtType = "10000"

// Input is an SRT input of a preset: the element <Input Type="10000">, a child of the preset's
// root, which holds its hostname as its text and the rest as attributes.
type Input struct {
	// Number is the input's number in vMix, which numbers a preset's inputs from 1, in order.
	Number int
	// Title is the input's title: the one the operator gave it, or else vMix's own.
	Title      string
	StreamType int
	Hostname   string
	// Port is 0 where the preset holds none, or none that is a port.
	Port       int
	StreamID   string
	Passphrase bool
	// Rewritable is whether Rewrite can point the input elsewhere: it holds only text, between
	// a start tag and an end tag, as vMix 30 saves SRT inputs.
	Rewritable bool

	tag  []attribute
	span struct{ tag, textStart, textEnd int }
}

// attribute is an attribute of a start tag, with its value's place in the preset, quotes left
// out.
type attribute struct {
	name       string
	start, end int
}

// Inputs reads a preset's SRT inputs, in order.
func Inputs(preset []byte) ([]Input, error) {
	d := xml.NewDecoder(bytes.NewReader(preset))
	var inputs []Input
	var cur *Input
	var text strings.Builder
	depth, number := 0, 0
	for {
		before := int(d.InputOffset())
		token, err := d.Token()
		if errors.Is(err, io.EOF) {
			break
		} else if err != nil {
			return nil, err
		}
		after := int(d.InputOffset())
		switch t := token.(type) {
		case xml.StartElement:
			depth++
			if depth == 3 && cur != nil {
				cur.Rewritable = false
			}
			if depth != 2 || t.Name.Local != "Input" {
				continue
			}
			number++
			if attr(t, "Type") != srtType {
				continue
			}
			in, err := newInput(preset, before, after, t)
			if err != nil {
				return nil, fmt.Errorf("input %d: %w", number, err)
			}
			in.Number = number
			cur = &in
			text.Reset()
		case xml.CharData:
			if depth == 2 && cur != nil {
				text.Write(t)
			}
		case xml.EndElement:
			if depth == 2 && cur != nil {
				cur.span.textEnd = before
				cur.Hostname = strings.TrimSpace(text.String())
				inputs = append(inputs, *cur)
				cur = nil
			}
			depth--
		}
	}
	return inputs, nil
}

func newInput(preset []byte, start, end int, t xml.StartElement) (Input, error) {
	in := Input{
		Title:      attr(t, "Title"),
		StreamID:   attr(t, "SRTStreamID"),
		Passphrase: attr(t, "SRTPassPhrase") != "",
	}
	if in.Title == "" {
		in.Title = attr(t, "OriginalTitle")
	}
	in.StreamType, _ = strconv.Atoi(attr(t, "StreamType"))
	if port, err := strconv.ParseUint(attr(t, "SRTPort"), 10, 16); err == nil {
		in.Port = int(port)
	}
	tag, err := scanTag(preset, start, end)
	if err != nil {
		return in, err
	}
	in.tag = tag
	in.span.tag = start
	in.span.textStart = end
	// A self-closing tag has no text to rewrite.
	in.Rewritable = !bytes.HasSuffix(preset[start:end], []byte("/>"))
	return in, nil
}

func attr(t xml.StartElement, name string) string {
	for _, a := range t.Attr {
		if a.Name.Space == "" && a.Name.Local == name {
			return a.Value
		}
	}
	return ""
}

// scanTag finds each attribute's value in the start tag at preset[start:end], which the XML
// decoder has already found well-formed.
func scanTag(preset []byte, start, end int) ([]attribute, error) {
	tag := preset[start:end]
	isSpace := func(c byte) bool { return c == ' ' || c == '\t' || c == '\r' || c == '\n' }
	i := bytes.IndexFunc(tag, func(r rune) bool { return r < 0x80 && isSpace(byte(r)) })
	if i < 0 {
		return nil, nil
	}
	var attrs []attribute
	for i < len(tag) {
		for i < len(tag) && isSpace(tag[i]) {
			i++
		}
		if i >= len(tag) || tag[i] == '>' || tag[i] == '/' {
			return attrs, nil
		}
		nameStart := i
		for i < len(tag) && tag[i] != '=' && !isSpace(tag[i]) {
			i++
		}
		name := string(tag[nameStart:i])
		for i < len(tag) && (isSpace(tag[i]) || tag[i] == '=') {
			i++
		}
		if i >= len(tag) || (tag[i] != '"' && tag[i] != '\'') {
			return nil, fmt.Errorf("the attribute %s has no quoted value", name)
		}
		quote := tag[i]
		valueEnd := bytes.IndexByte(tag[i+1:], quote)
		if valueEnd < 0 {
			return nil, fmt.Errorf("the attribute %s isn't closed", name)
		}
		attrs = append(attrs, attribute{name: name, start: start + i + 1, end: start + i + 1 + valueEnd})
		i += valueEnd + 2
	}
	return attrs, nil
}

// Target is what an input is to call instead.
type Target struct {
	Hostname  string
	Port      int
	StreamID  string
	LatencyMs int
}

// Rewrite points each input that targets names, by its Number, at its target: its hostname, its
// port, its stream ID, its latency, and IPv6 off. Every other byte of the preset stays as it was.
func Rewrite(preset []byte, targets map[int]Target) ([]byte, error) {
	inputs, err := Inputs(preset)
	if err != nil {
		return nil, err
	}
	type edit struct {
		start, end int
		with       string
	}
	var edits []edit
	found := 0
	for _, in := range inputs {
		target, ok := targets[in.Number]
		if !ok {
			continue
		}
		found++
		if !in.Rewritable {
			return nil, fmt.Errorf("input %d isn't saved as vMix 30 saves SRT inputs", in.Number)
		}
		values := map[string]string{
			"SRTPort":      strconv.Itoa(target.Port),
			"SRTStreamID":  target.StreamID,
			"SRTLatencyMS": strconv.Itoa(target.LatencyMs),
			"SRTIPv6":      "False",
		}
		for _, a := range in.tag {
			if v, ok := values[a.name]; ok {
				edits = append(edits, edit{a.start, a.end, escape(v)})
				delete(values, a.name)
			}
		}
		// What the tag doesn't hold goes before its end, in a fixed order.
		var missing strings.Builder
		for _, name := range slices.Sorted(maps.Keys(values)) {
			fmt.Fprintf(&missing, ` %s="%s"`, name, escape(values[name]))
		}
		if missing.Len() > 0 {
			end := in.span.textStart - 1
			edits = append(edits, edit{end, end, missing.String()})
		}
		edits = append(edits, edit{in.span.textStart, in.span.textEnd, escape(target.Hostname)})
	}
	if found != len(targets) {
		return nil, fmt.Errorf("the preset has %d of the %d SRT inputs to rewrite", found, len(targets))
	}
	slices.SortFunc(edits, func(a, b edit) int { return a.start - b.start })
	var out bytes.Buffer
	last := 0
	for _, e := range edits {
		out.Write(preset[last:e.start])
		out.WriteString(e.with)
		last = e.end
	}
	out.Write(preset[last:])
	return out.Bytes(), nil
}

func escape(s string) string {
	var b strings.Builder
	xml.EscapeText(&b, []byte(s))
	return b.String()
}
