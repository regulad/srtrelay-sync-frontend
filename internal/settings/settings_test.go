package settings

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"
)

func TestRoundTrip(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.toml")
	if s, err := load(p); err != nil || !reflect.DeepEqual(s, Default()) {
		t.Fatalf("missing file: %+v, %v", s, err)
	}
	want := Settings{
		ClockSlide: -1.5,
		Sources: []Source{
			{Name: "cam1", Hostname: "relay.example.com", Port: 1337, StreamID: "play/cam1"},
			{Name: "cam2", Hostname: "2001:db8::1", Port: 9000, StreamID: "play/cam2"},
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
	if got.Slide() != -1500*time.Millisecond {
		t.Errorf("slide %v", got.Slide())
	}
	if cfg := got.Config(); len(cfg.Sources) != 2 || cfg.Sources[1].Port != 9000 {
		t.Errorf("config %+v", cfg)
	}
}

func TestNamed(t *testing.T) {
	s := Settings{Sources: []Source{{}, {Name: "wide"}, {}}}
	got := s.Named()
	var names []string
	for _, source := range got.Sources {
		names = append(names, source.Name)
	}
	if want := []string{"cam1", "wide", "cam3"}; !reflect.DeepEqual(names, want) {
		t.Errorf("names %q, want %q", names, want)
	}
	if s.Sources[0].Name != "" {
		t.Error("Named changed the settings it was called on")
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
	if s.Slide() != DefaultSlide || len(s.Sources) != 1 {
		t.Errorf("%+v", s)
	}
}
