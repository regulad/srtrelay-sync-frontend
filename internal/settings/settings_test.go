package settings

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestRoundTrip(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.toml")
	if s, err := load(p); err != nil || !reflect.DeepEqual(s, Default()) {
		t.Fatalf("missing file: %+v, %v", s, err)
	}
	want := Settings{
		File: `C:\shows\show.srtsf.toml`,
		Untitled: Document{
			ClockSlide: -1.5,
			Sources: []Source{
				{Name: "cam1", Hostname: "relay.example.com", Port: 1337, StreamID: "play/cam1"},
				{Name: "cam2", Hostname: "2001:db8::1", Port: 9000, StreamID: "play/cam2"},
			},
		},
	}
	if err := save(p, want); err != nil {
		t.Fatal(err)
	}
	got, err := load(p)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v, want %+v", got, want)
	}
	if entries, _ := os.ReadDir(filepath.Dir(p)); len(entries) != 1 {
		t.Errorf("left %d files beside the settings", len(entries)-1)
	}
	if got.Untitled.Slide() != -1500*time.Millisecond {
		t.Errorf("slide %v", got.Untitled.Slide())
	}
	if cfg := got.Untitled.Config(); len(cfg.Sources) != 2 || cfg.Sources[1].Port != 9000 {
		t.Errorf("config %+v", cfg)
	}
}

// Settings saved before the frontend opened files hold the sources at the top level, and load as
// Untitled.
func TestLoadEarlierSettings(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.toml")
	earlier := "clock_slide = -5.0\n\n[[sources]]\nname = 'cam1'\nhostname = '172.24.45.207'\nport = 9001\nstream_id = ''\n"
	if err := os.WriteFile(p, []byte(earlier), 0o600); err != nil {
		t.Fatal(err)
	}
	s, err := load(p)
	if err != nil {
		t.Fatal(err)
	}
	want := Settings{Untitled: Document{ClockSlide: -5, Sources: []Source{{Name: "cam1", Hostname: "172.24.45.207", Port: 9001}}}}
	if !reflect.DeepEqual(s, want) {
		t.Errorf("got %+v, want %+v", s, want)
	}
}

func TestDocumentRoundTrip(t *testing.T) {
	p := filepath.Join(t.TempDir(), "show"+Extension)
	if _, err := LoadDocument(p); err == nil {
		t.Error("a missing sources file loaded")
	}
	want := Document{ClockSlide: -3.25, Sources: []Source{{Name: "wide", Hostname: "obs1.example.com", Port: 9000, StreamID: "cam"}}}
	if err := SaveDocument(p, want); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(string(b), "# srtrelay-sync-frontend") {
		t.Errorf("no header: %q", b)
	}
	got, err := LoadDocument(p)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("got %+v, want %+v", got, want)
	}
	if entries, _ := os.ReadDir(filepath.Dir(p)); len(entries) != 1 {
		t.Errorf("left %d files beside the sources file", len(entries)-1)
	}
}

func TestNamed(t *testing.T) {
	d := Document{Sources: []Source{{}, {Name: "wide"}, {}}}
	got := d.Named()
	var names []string
	for _, source := range got.Sources {
		names = append(names, source.Name)
	}
	if want := []string{"cam1", "wide", "cam3"}; !reflect.DeepEqual(names, want) {
		t.Errorf("names %q, want %q", names, want)
	}
	if d.Sources[0].Name != "" {
		t.Error("Named changed the document it was called on")
	}
}

func TestEqual(t *testing.T) {
	a := Document{ClockSlide: -2, Sources: []Source{}}
	if !a.Equal(Document{ClockSlide: -2.0000001}) {
		t.Error("an empty and a nil list of sources, or slides within a millisecond, differ")
	}
	if a.Equal(Document{ClockSlide: -2.1}) {
		t.Error("slides 100 ms apart are equal")
	}
	if a.Equal(Document{ClockSlide: -2, Sources: []Source{{Name: "cam1"}}}) {
		t.Error("documents with different sources are equal")
	}
}

func TestWithExtension(t *testing.T) {
	for in, want := range map[string]string{
		`C:\show`:            `C:\show.srtsf.toml`,
		`C:\show.srtsf.toml`: `C:\show.srtsf.toml`,
		`C:\SHOW.SRTSF.TOML`: `C:\SHOW.SRTSF.TOML`,
		`C:\show.toml`:       `C:\show.toml.srtsf.toml`,
	} {
		if got := WithExtension(in); got != want {
			t.Errorf("WithExtension(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestLoadKeepsDefaultsForMissingKeys(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.toml")
	if err := os.WriteFile(p, []byte("[[sources]]\nname = \"cam1\"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	s, err := load(p)
	if err != nil {
		t.Fatal(err)
	}
	if s.Untitled.Slide() != DefaultSlide || len(s.Untitled.Sources) != 1 || s.File != "" {
		t.Errorf("%+v", s)
	}
}
