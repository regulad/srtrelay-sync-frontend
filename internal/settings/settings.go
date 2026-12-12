// Package settings keeps what the operator configures, in the local app data folder.
package settings

import (
	"errors"
	"io/fs"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"time"

	"github.com/pelletier/go-toml/v2"
	"github.com/regulad/srtrelay-sync-frontend/internal/engine"
	"golang.org/x/sys/windows"
)

// Name is the folder the frontend keeps its files in, under the local app data folder.
const Name = "srtrelay-sync-frontend"

// DefaultSlide is the clock slide until the operator sets one.
const DefaultSlide = -2 * time.Second

// Settings is what the operator configures.
type Settings struct {
	// ClockSlide is the clock slide in seconds, negative, to the millisecond.
	ClockSlide float64  `toml:"clock_slide"`
	Sources    []Source `toml:"sources"`
}

// Source is a source as the operator enters it.
type Source struct {
	Name     string `toml:"name"`
	Hostname string `toml:"hostname"`
	Port     uint16 `toml:"port"`
	// StreamID is the source's own stream ID: the window's Source Stream ID.
	StreamID string `toml:"stream_id"`
}

// Default is the settings until the operator saves any.
func Default() Settings {
	return Settings{ClockSlide: DefaultSlide.Seconds()}
}

// DefaultName is the name of the source in the slot i, counted from 0, until the operator
// names it: cam1 for the first.
func DefaultName(i int) string {
	return "cam" + strconv.Itoa(i+1)
}

// Named is the settings with each source the operator didn't name named by its DefaultName.
func (s Settings) Named() Settings {
	s.Sources = slices.Clone(s.Sources)
	for i := range s.Sources {
		if s.Sources[i].Name == "" {
			s.Sources[i].Name = DefaultName(i)
		}
	}
	return s
}

// Slide is the clock slide, rounded to the millisecond.
func (s Settings) Slide() time.Duration {
	return time.Duration(math.Round(s.ClockSlide*1000)) * time.Millisecond
}

// Config is what the engine runs for these settings.
func (s Settings) Config() engine.Config {
	cfg := engine.Config{Slide: s.Slide()}
	for _, source := range s.Sources {
		cfg.Sources = append(cfg.Sources, engine.Source(source))
	}
	return cfg
}

// Dir is the folder the frontend keeps its files in, which it makes if it has to.
func Dir() (string, error) {
	local, err := windows.KnownFolderPath(windows.FOLDERID_LocalAppData, windows.KF_FLAG_CREATE)
	if err != nil {
		return "", err
	}
	dir := filepath.Join(local, Name)
	return dir, os.MkdirAll(dir, 0o700)
}

func path() (string, error) {
	dir, err := Dir()
	return filepath.Join(dir, "settings.toml"), err
}

// Load reads the settings, or gives the defaults if none were saved.
func Load() (Settings, error) {
	p, err := path()
	if err != nil {
		return Default(), err
	}
	return load(p)
}

func load(p string) (Settings, error) {
	b, err := os.ReadFile(p)
	if errors.Is(err, fs.ErrNotExist) {
		return Default(), nil
	} else if err != nil {
		return Default(), err
	}
	s := Default()
	if err := toml.Unmarshal(b, &s); err != nil {
		return Default(), err
	}
	return s, nil
}

// Save writes the settings, replacing the file whole, so that a failed write leaves the last
// settings as they were.
func Save(s Settings) error {
	p, err := path()
	if err != nil {
		return err
	}
	return save(p, s)
}

func save(p string, s Settings) error {
	b, err := toml.Marshal(s)
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(p), "settings-*.toml")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err := f.Write(b); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), p)
}
