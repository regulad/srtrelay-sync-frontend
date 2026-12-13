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

	"github.com/regulad/srtrelay-sync-frontend/internal/diagnostics"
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
		// Sends the error, which os.Exit wouldn't wait for.
		diagnostics.Stop()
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

	dir, err := setUpLog()
	if err != nil {
		return err
	}
	crashed := diagnostics.Start(diagnostics.Options{Version: version(), Dir: dir})
	defer diagnostics.Stop()
	// This run, one of the usage statistics (AGENTS.md, "Diagnostics"), which runApp ends as the
	// frontend has started. It's sent then, not as the frontend quits, so that a run is counted
	// however it ends, a crash or a killed process included.
	run := diagnostics.Begin("run", "app.run")
	run.Set("crashed_before", crashed)
	// After diagnostics start, so that the clock's state goes with what they send.
	timesync.CheckClock()
	err = runApp(show, quit, run)
	run.End(diagnostics.InternalError)
	return err
}

// setUpLog writes the log to log.txt in the frontend's folder, keeping the last run's as
// log.old.txt, and returns the folder.
func setUpLog() (string, error) {
	dir, err := settings.Dir()
	if err != nil {
		return "", fmt.Errorf("making the frontend's folder: %w", err)
	}
	p := filepath.Join(dir, "log.txt")
	os.Rename(p, filepath.Join(dir, "log.old.txt"))
	f, err := os.Create(p)
	if err != nil {
		return "", fmt.Errorf("opening the log: %w", err)
	}
	// The log package, which srtrelay also logs through, writes through this handler too, and
	// diagnostics report what the frontend itself logs.
	slog.SetDefault(slog.New(diagnostics.Handler(slog.NewTextHandler(f, nil))))
	return dir, nil
}
