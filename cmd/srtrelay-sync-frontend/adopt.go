package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/regulad/srtrelay-sync-frontend/internal/engine"
	"github.com/regulad/srtrelay-sync-frontend/internal/files"
	"github.com/regulad/srtrelay-sync-frontend/internal/vmix"
	"github.com/tailscale/walk"
)

// adopt takes the SRT callers of a vMix preset the operator chooses as sources, points them at
// the relay, saves the preset, and runs the sources, as Parker decided. It changes nothing while
// vMix has the preset open, since vMix would save its own copy over it.
func (a *app) adopt() {
	dialog := walk.FileDialog{Title: "Adopt SRT callers from a vMix preset", Filter: "vMix presets (*.vmix)|*.vmix"}
	if ok, err := dialog.ShowOpen(a.mw); err != nil {
		walk.MsgBox(a.mw, title, "Couldn't ask which preset to adopt from: "+err.Error(), walk.MsgBoxIconError)
		return
	} else if !ok {
		return
	}
	p := dialog.FilePath
	name := filepath.Base(p)
	if err := vmix.CheckNotOpen(p); err != nil {
		walk.MsgBox(a.mw, title, "Adopting nothing: "+err.Error()+".\n\nOpen another preset in vMix, or close vMix, "+
			"and try again.", walk.MsgBoxIconWarning)
		return
	}
	original, err := os.ReadFile(p)
	if err != nil {
		walk.MsgBox(a.mw, title, fmt.Sprintf("Couldn't read %s: %v", name, err), walk.MsgBoxIconError)
		return
	}
	adoption, err := vmix.Adopt(original, a.edited(), vmix.Relay{Hostname: engine.Hostname, Port: engine.Port, LatencyMs: engine.LatencyMs})
	if err != nil {
		walk.MsgBox(a.mw, title, fmt.Sprintf("Couldn't read %s as a vMix preset: %v", name, err), walk.MsgBoxIconError)
		return
	}
	if len(adoption.Adopted) == 0 {
		walk.MsgBox(a.mw, title, name+" has no SRT callers to adopt."+skippedLines(adoption.Skipped), walk.MsgBoxIconInformation)
		return
	}
	if err := engine.Validate(adoption.Document.Config()); err != nil {
		walk.MsgBox(a.mw, title, "Adopting nothing, since the sources couldn't run: "+err.Error()+".", walk.MsgBoxIconWarning)
		return
	}
	backup := strings.TrimSuffix(p, filepath.Ext(p)) + ".bak" + filepath.Ext(p)
	if err := files.Replace(backup, original); err != nil {
		walk.MsgBox(a.mw, title, fmt.Sprintf("Adopting nothing, since %s couldn't be kept as %s: %v",
			name, filepath.Base(backup), err), walk.MsgBoxIconError)
		return
	}
	if err := files.Replace(p, adoption.Preset); err != nil {
		walk.MsgBox(a.mw, title, fmt.Sprintf("Adopting nothing, since %s couldn't be saved: %v", name, err), walk.MsgBoxIconError)
		return
	}
	a.show(adoption.Document)
	// The preset now plays these sources from here, so they run at once, as Parker decided.
	a.restart()

	var b strings.Builder
	fmt.Fprintf(&b, "Adopted %d SRT callers from %s, which now play these sources from here:\n", len(adoption.Adopted), name)
	for _, x := range adoption.Adopted {
		fmt.Fprintf(&b, "\nInput %d, %s: %s", x.Input.Number, x.Input.Title, x.Source)
	}
	b.WriteString(skippedLines(adoption.Skipped))
	fmt.Fprintf(&b, "\n\n%s as it was is in %s.", name, filepath.Base(backup))
	walk.MsgBox(a.mw, title, b.String(), walk.MsgBoxIconInformation)
}

// skippedLines says which inputs adopting left as they were, and why.
func skippedLines(skipped []vmix.Skipped) string {
	if len(skipped) == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("\n\nLeft as they were:\n")
	for _, x := range skipped {
		fmt.Fprintf(&b, "\nInput %d, %s: %s", x.Input.Number, x.Input.Title, x.Reason)
	}
	return b.String()
}
