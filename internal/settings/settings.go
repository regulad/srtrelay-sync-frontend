// Package settings keeps what the operator configures: documents, each the clock slide and the
// sources, in sources files of the operator's, and the frontend's own settings in the local app
// data folder.
package settings

import (
	"errors"
	"io/fs"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/pelletier/go-toml/v2"
	"github.com/regulad/srtrelay-sync-frontend/internal/engine"
	"github.com/regulad/srtrelay-sync-frontend/internal/files"
	"golang.org/x/sys/windows"
)

// Name is the folder the frontend keeps its files in, under the local app data folder.
const Name = "srtrelay-sync-frontend"

// Extension is a sources file's extension, as Parker chose it.
const Extension = ".srtsf.toml"

// DefaultSlide is the clock slide until the operator sets one.
const DefaultSlide = -2 * time.Second

// Document is what the operator configures, and what a sources file holds.
type Document struct {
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

// NewDocument is the document that File > New opens: the default clock slide, and no sources.
func NewDocument() Document {
	return Document{ClockSlide: DefaultSlide.Seconds()}
}

// DefaultName is the name of the source in the slot i, counted from 0, until the operator
// names it: cam1 for the first.
func DefaultName(i int) string {
	return "cam" + strconv.Itoa(i+1)
}

// Named is the document with each source the operator didn't name named by its DefaultName.
func (d Document) Named() Document {
	d.Sources = slices.Clone(d.Sources)
	for i := range d.Sources {
		if d.Sources[i].Name == "" {
			d.Sources[i].Name = DefaultName(i)
		}
	}
	return d
}

// Slide is the clock slide, rounded to the millisecond.
func (d Document) Slide() time.Duration {
	return time.Duration(math.Round(d.ClockSlide*1000)) * time.Millisecond
}

// Equal reports whether the two documents run the same, by the clock slide to the millisecond.
func (d Document) Equal(other Document) bool {
	return d.Slide() == other.Slide() && slices.Equal(d.Sources, other.Sources)
}

// Config is what the engine runs for the document.
func (d Document) Config() engine.Config {
	cfg := engine.Config{Slide: d.Slide()}
	for _, source := range d.Sources {
		cfg.Sources = append(cfg.Sources, engine.Source(source))
	}
	return cfg
}

// WithExtension is p, with the sources file's extension added unless it has it.
func WithExtension(p string) string {
	if strings.HasSuffix(strings.ToLower(p), Extension) {
		return p
	}
	return p + Extension
}

// LoadDocument reads a sources file, a key it doesn't hold keeping NewDocument's value.
func LoadDocument(p string) (Document, error) {
	b, err := os.ReadFile(p)
	if err != nil {
		return NewDocument(), err
	}
	d := NewDocument()
	if err := toml.Unmarshal(b, &d); err != nil {
		return NewDocument(), err
	}
	return d, nil
}

// header opens each sources file, for whoever opens one in an editor.
const header = "# srtrelay-sync-frontend's sources: https://github.com/regulad/srtrelay-sync-frontend\n\n"

// SaveDocument writes a sources file, replacing it whole, so that a failed write leaves it as it
// was.
func SaveDocument(p string, d Document) error {
	b, err := toml.Marshal(d)
	if err != nil {
		return err
	}
	return files.Replace(p, append([]byte(header), b...))
}

// Settings is the frontend's own: the sources file it had open when it last closed, and the
// document it had open while none was, Untitled.
type Settings struct {
	// File is the sources file it had open, or empty if it had Untitled open.
	File     string
	Untitled Document
}

// stored is the settings as settings.toml holds them: Untitled's keys at the top level, where the
// sources were before the frontend opened files.
type stored struct {
	File       string   `toml:"file,omitempty"`
	ClockSlide float64  `toml:"clock_slide"`
	Sources    []Source `toml:"sources"`
}

// Default is the settings until the operator saves any.
func Default() Settings {
	return Settings{Untitled: NewDocument()}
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
	s := stored{ClockSlide: NewDocument().ClockSlide}
	if err := toml.Unmarshal(b, &s); err != nil {
		return Default(), err
	}
	return Settings{File: s.File, Untitled: Document{ClockSlide: s.ClockSlide, Sources: s.Sources}}, nil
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
	b, err := toml.Marshal(stored{File: s.File, ClockSlide: s.Untitled.ClockSlide, Sources: s.Untitled.Sources})
	if err != nil {
		return err
	}
	return files.Replace(p, b)
}
