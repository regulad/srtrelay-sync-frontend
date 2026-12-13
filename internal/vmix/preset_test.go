package vmix

import (
	"reflect"
	"strings"
	"testing"

	"github.com/regulad/srtrelay-sync-frontend/internal/settings"
)

// srtInput is an SRT input as vMix 30.0.0.38 saves one, its attributes abridged, in their order.
func srtInput(title, streamType, host, port, streamID, passphrase string) string {
	return `  <Input Type="10000" Position="0" State="Running" OriginalTitle="` + title + `" Key="k" ` +
		`StreamType="` + streamType + `" SRTPort="` + port + `" SRTLatencyMS="150" SRTDecoderDelay="0" ` +
		`SRTPassPhrase="` + passphrase + `" SRTKeyLength="32" SRTStreamID="` + streamID + `" SRTIPv6="False" ` +
		`SRTHardwareDecoder="True" AudioRackXML="&lt;Rack SRTPort=&quot;1&quot; /&gt;">` + host + "</Input>\r\n"
}

func preset(inputs ...string) []byte {
	return []byte("<XML>\r\n  <Version>9</Version>\r\n" +
		`  <Input Type="9" Key="c" OriginalTitle="Colour">#FFFFFF</Input>` + "\r\n" +
		strings.Join(inputs, "") + "</XML>")
}

func TestInputs(t *testing.T) {
	p := preset(
		srtInput("SRT a 9001", "200", "obs1.example.com", "9001", "cam", ""),
		srtInput("SRT  10001", "201", "", "10001", "", ""),
		srtInput("secret", "200", "2001:db8::1", "9002", "", "hunter22"),
	)
	inputs, err := Inputs(p)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, in := range inputs {
		got = append(got, strings.Join([]string{
			strings.Repeat("#", in.Number), in.Title, in.Hostname, in.StreamID,
		}, "|"))
		if !in.Rewritable {
			t.Errorf("input %d isn't rewritable", in.Number)
		}
	}
	want := []string{"##|SRT a 9001|obs1.example.com|cam", "###|SRT  10001||", "####|secret|2001:db8::1|"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("got %q, want %q", got, want)
	}
	if inputs[0].StreamType != StreamTypeCaller || inputs[0].Port != 9001 || inputs[0].Passphrase || !inputs[2].Passphrase {
		t.Errorf("%+v", inputs)
	}
}

func TestRewriteKeepsTheRest(t *testing.T) {
	p := preset(
		srtInput("a", "200", "obs1.example.com", "9001", "cam", ""),
		srtInput("b", "200", "obs2.example.com", "9002", "", ""),
	)
	out, err := Rewrite(p, map[int]Target{3: {Hostname: "127.0.0.1", Port: 1337, StreamID: "play/x&y", LatencyMs: 120}})
	if err != nil {
		t.Fatal(err)
	}
	want := strings.Replace(string(p),
		`SRTPort="9002" SRTLatencyMS="150" SRTDecoderDelay="0" SRTPassPhrase="" SRTKeyLength="32" SRTStreamID=""`,
		`SRTPort="1337" SRTLatencyMS="120" SRTDecoderDelay="0" SRTPassPhrase="" SRTKeyLength="32" SRTStreamID="play/x&amp;y"`, 1)
	want = strings.Replace(want, ">obs2.example.com<", ">127.0.0.1<", 1)
	if string(out) != want {
		t.Errorf("got\n%s\nwant\n%s", out, want)
	}
}

func TestRewriteAddsMissingAttributes(t *testing.T) {
	p := []byte("<XML>\n<Input Type=\"10000\" StreamType='200' SRTPort=\"9001\">obs1</Input>\n</XML>")
	out, err := Rewrite(p, map[int]Target{1: {Hostname: "127.0.0.1", Port: 1337, StreamID: "play/cam1", LatencyMs: 120}})
	if err != nil {
		t.Fatal(err)
	}
	want := "<XML>\n<Input Type=\"10000\" StreamType='200' SRTPort=\"1337\" SRTIPv6=\"False\" SRTLatencyMS=\"120\" " +
		"SRTStreamID=\"play/cam1\">127.0.0.1</Input>\n</XML>"
	if string(out) != want {
		t.Errorf("got\n%s\nwant\n%s", out, want)
	}
}

func TestRewriteRefusesWhatItCantRewrite(t *testing.T) {
	for name, p := range map[string]string{
		"self-closing":   `<XML><Input Type="10000" StreamType="200" SRTPort="9001" /></XML>`,
		"child elements": `<XML><Input Type="10000" StreamType="200" SRTPort="9001">obs1<x/></Input></XML>`,
	} {
		if _, err := Rewrite([]byte(p), map[int]Target{1: {Hostname: "127.0.0.1"}}); err == nil {
			t.Errorf("%s: rewrote it", name)
		}
	}
	if _, err := Rewrite(preset(), map[int]Target{2: {}}); err == nil {
		t.Error("rewrote an input that isn't there")
	}
}

func TestAdopt(t *testing.T) {
	p := preset(
		srtInput("a", "200", "obs1.example.com", "9001", "cam", ""),
		srtInput("listener", "201", "", "10001", "", ""),
		srtInput("a again", "200", "OBS1.example.com", "9001", "cam", ""),
		srtInput("secret", "200", "obs3.example.com", "9003", "", "hunter22"),
		srtInput("relay", "200", "127.0.0.1", "1337", "play/cam1", ""),
		srtInput("known", "200", "obs4.example.com", "9004", "", ""),
		srtInput("new", "200", "[2001:db8::5]", "9005", "", ""),
	)
	doc := settings.Document{ClockSlide: -3, Sources: []settings.Source{
		{Hostname: "obs4.example.com", Port: 9004},
		{Name: "cam3", Hostname: "elsewhere.example.com", Port: 9000},
	}}
	relay := Relay{Hostname: "127.0.0.1", Port: 1337, LatencyMs: 120}
	a, err := Adopt(p, doc, relay)
	if err != nil {
		t.Fatal(err)
	}
	var adopted, skipped []string
	for _, x := range a.Adopted {
		adopted = append(adopted, x.Input.Title+"="+x.Source)
	}
	for _, x := range a.Skipped {
		skipped = append(skipped, x.Input.Title+"="+x.Code)
	}
	if want := []string{"a=cam4", "a again=cam4", "known=cam1", "new=cam5"}; !reflect.DeepEqual(adopted, want) {
		t.Errorf("adopted %q, want %q", adopted, want)
	}
	if want := []string{"listener=listener", "secret=passphrase", "relay=calls_relay"}; !reflect.DeepEqual(skipped, want) {
		t.Errorf("skipped %q, want %q", skipped, want)
	}
	wantDoc := settings.Document{ClockSlide: -3, Sources: []settings.Source{
		{Name: "cam1", Hostname: "obs4.example.com", Port: 9004},
		{Name: "cam3", Hostname: "elsewhere.example.com", Port: 9000},
		{Name: "cam4", Hostname: "obs1.example.com", Port: 9001, StreamID: "cam"},
		{Name: "cam5", Hostname: "2001:db8::5", Port: 9005},
	}}
	if !reflect.DeepEqual(a.Document, wantDoc) {
		t.Errorf("document %+v, want %+v", a.Document, wantDoc)
	}
	inputs, err := Inputs(a.Preset)
	if err != nil {
		t.Fatal(err)
	}
	for _, in := range inputs {
		if in.Title == "new" && (in.Hostname != "127.0.0.1" || in.Port != 1337 || in.StreamID != "play/cam5") {
			t.Errorf("rewrote %+v", in)
		}
		if in.Title == "secret" && in.Hostname != "obs3.example.com" {
			t.Errorf("rewrote a skipped input: %+v", in)
		}
	}
	// What was adopted calls the frontend, so adopting again adopts nothing.
	again, err := Adopt(a.Preset, a.Document, relay)
	if err != nil {
		t.Fatal(err)
	}
	if len(again.Adopted) != 0 || again.Preset != nil {
		t.Errorf("adopted again: %+v", again.Adopted)
	}
}

func TestAdoptLeavesStreamsInputsPlay(t *testing.T) {
	p := preset(
		srtInput("new", "200", "obs1.example.com", "9001", "", ""),
		// Adopted earlier, into a document this one doesn't name.
		srtInput("relay", "200", "127.0.0.1", "1337", "play/cam1", ""),
	)
	a, err := Adopt(p, settings.NewDocument(), Relay{Hostname: "127.0.0.1", Port: 1337, LatencyMs: 120})
	if err != nil {
		t.Fatal(err)
	}
	if len(a.Adopted) != 1 || a.Adopted[0].Source != "cam2" {
		t.Errorf("adopted %+v, want new=cam2", a.Adopted)
	}
}
