// Command srtrelay-sync-frontend is the frontend's tray application (AGENTS.md, "Scope").
//
// With --quit, it asks the running copy to quit, as the task that closes it when vMix closes
// does, and exits.
package main

// The icons first, which go-winres then builds into the program with the manifest and the
// version.
//go:generate go run ./icons -ico winres -svg icons/app.svg
//go:generate go tool go-winres make --arch amd64

import (
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"

	"github.com/regulad/srtrelay-sync-frontend/internal/settings"
	"github.com/tailscale/walk"
	"github.com/voc/srtrelay/timesync"
	"golang.org/x/sys/windows"
)

// The named events a copy started later signals the running copy through, in the session's own
// namespace: show opens its window, and quit quits it.
const (
	showEvent = `Local\srtrelay-sync-frontend.show`
	quitEvent = `Local\srtrelay-sync-frontend.quit`
)

func main() {
	quit := flag.Bool("quit", false, "ask the running copy to quit, and exit")
	flag.Parse()
	if *quit {
		// Nothing to quit if no copy runs.
		signal(quitEvent)
		return
	}
	if err := run(); err != nil {
		slog.Error("exiting", "error", err)
		walk.MsgBox(nil, "srtrelay-sync-frontend", err.Error(), walk.MsgBoxIconError)
		os.Exit(1)
	}
}

// signal sets the named event, if it exists, and reports whether it did.
func signal(name string) bool {
	p, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return false
	}
	h, err := windows.OpenEvent(windows.EVENT_MODIFY_STATE, false, p)
	if err != nil {
		return false
	}
	defer windows.CloseHandle(h)
	return windows.SetEvent(h) == nil
}

// createEvent creates the named event, auto-resetting, and reports whether this copy is the
// first to: a copy started while another runs opens the running copy's event instead.
func createEvent(name string) (windows.Handle, bool, error) {
	p, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return 0, false, err
	}
	h, err := windows.CreateEvent(nil, 0, 0, p)
	if errors.Is(err, windows.ERROR_ALREADY_EXISTS) {
		return h, false, nil
	} else if err != nil {
		return 0, false, err
	}
	return h, true, nil
}

func run() error {
	show, first, err := createEvent(showEvent)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(show)
	if !first {
		// The running copy opens its window instead.
		windows.SetEvent(show)
		return nil
	}
	quit, _, err := createEvent(quitEvent)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(quit)

	if err := setUpLog(); err != nil {
		return err
	}
	timesync.CheckClock()
	return runApp(show, quit)
}

// setUpLog writes the log to log.txt in the frontend's folder, keeping the last run's as
// log.old.txt.
func setUpLog() error {
	dir, err := settings.Dir()
	if err != nil {
		return fmt.Errorf("making the frontend's folder: %w", err)
	}
	p := filepath.Join(dir, "log.txt")
	os.Rename(p, filepath.Join(dir, "log.old.txt"))
	f, err := os.Create(p)
	if err != nil {
		return fmt.Errorf("opening the log: %w", err)
	}
	// The log package, which srtrelay also logs through, writes through this handler too.
	slog.SetDefault(slog.New(slog.NewTextHandler(f, nil)))
	return nil
}
