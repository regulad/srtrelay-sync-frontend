package vmix

import (
	"encoding/xml"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// executable is vMix's program, as Windows names its process.
const executable = "vMix64.exe"

// apiURL is vMix's API, at its Web Controller's default port, which answers its state as XML.
const apiURL = "http://127.0.0.1:8088/api"

// apiTimeout is how long the frontend waits for vMix's API to answer.
const apiTimeout = 3 * time.Second

// CheckNotOpen returns an error if vMix has the preset at p open, or if vMix runs and its API
// doesn't answer, so that the frontend can't tell, as Parker decided. vMix doesn't keep a
// preset's file open once it has loaded it (AGENTS.md, "Pitfalls"), so only its API can say.
func CheckNotOpen(p string) error {
	running, err := running()
	if err != nil {
		return fmt.Errorf("couldn't tell whether vMix runs: %w", err)
	}
	if !running {
		return nil
	}
	open, err := openPreset()
	if err != nil {
		return fmt.Errorf("vMix is running, but its API at %s doesn't answer, so the frontend can't tell "+
			"whether it has %s open: %w", apiURL, filepath.Base(p), err)
	}
	if open != "" && samePath(open, p) {
		return fmt.Errorf("vMix has %s open", filepath.Base(p))
	}
	return nil
}

// running reports whether vMix runs.
func running() (bool, error) {
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return false, err
	}
	defer windows.CloseHandle(snapshot)
	entry := windows.ProcessEntry32{Size: uint32(unsafe.Sizeof(windows.ProcessEntry32{}))}
	for err = windows.Process32First(snapshot, &entry); err == nil; err = windows.Process32Next(snapshot, &entry) {
		if strings.EqualFold(windows.UTF16ToString(entry.ExeFile[:]), executable) {
			return true, nil
		}
	}
	if errors.Is(err, windows.ERROR_NO_MORE_FILES) {
		return false, nil
	}
	return false, err
}

// openPreset is the preset vMix has open, as its API's state names it, or empty if it names
// none.
func openPreset() (string, error) {
	client := http.Client{Timeout: apiTimeout}
	resp, err := client.Get(apiURL)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("it answered %s", resp.Status)
	}
	var state struct {
		XMLName xml.Name `xml:"vmix"`
		Preset  string   `xml:"preset"`
	}
	if err := xml.NewDecoder(resp.Body).Decode(&state); err != nil {
		return "", err
	}
	return state.Preset, nil
}

// samePath reports whether two paths name the same file, by the file itself where both exist.
func samePath(a, b string) bool {
	ai, aErr := os.Stat(a)
	bi, bErr := os.Stat(b)
	if aErr == nil && bErr == nil {
		return os.SameFile(ai, bi)
	}
	return strings.EqualFold(filepath.Clean(a), filepath.Clean(b))
}
