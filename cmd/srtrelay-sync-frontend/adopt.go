package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/regulad/srtrelay-sync-frontend/internal/diagnostics"
	"github.com/regulad/srtrelay-sync-frontend/internal/engine"
	"github.com/regulad/srtrelay-sync-frontend/internal/files"
	"github.com/regulad/srtrelay-sync-frontend/internal/settings"
	"github.com/regulad/srtrelay-sync-frontend/internal/vmix"
	"github.com/tailscale/walk"
)

// adopt takes the SRT callers of a vMix preset the operator chooses as the sources of a new sources
// file beside it, of the same name, points them at the relay, saves the preset, then opens the file
// and runs its sources, as Parker decided. It changes nothing while vMix has the preset open, since
// vMix would save its own copy over it.
//
// Each adoption is one of the usage statistics (AGENTS.md, "Diagnostics"): how it ended, as its
// outcome, how many inputs it adopted and left alone, and why, and vMix's version and edition,
// where its API gave them.
func (a *app) adopt() {
	usage := diagnostics.Begin("adopt", "vmix.adopt")
	outcome, status := "canceled", diagnostics.Canceled
	defer func() {
		usage.Set("outcome", outcome)
		usage.End(status)
	}()
	end := func(o string, s diagnostics.Status) { outcome, status = o, s }

	dialog := walk.FileDialog{Title: "Adopt SRT callers from a vMix preset", Filter: "vMix presets (*.vmix)|*.vmix"}
	if ok, err := dialog.ShowOpen(a.mw); err != nil {
		end("dialog_failed", diagnostics.InternalError)
		walk.MsgBox(a.mw, title, "Couldn't ask which preset to adopt from: "+err.Error(), walk.MsgBoxIconError)
		return
	} else if !ok {
		return
	}
	p := dialog.FilePath
	name := filepath.Base(p)
	check, err := vmix.CheckNotOpen(p)
	usage.Set("vmix.running", check.Running)
	if check.Answered {
		usage.Set("vmix.version", check.Version)
		usage.Set("vmix.edition", check.Edition)
		diagnostics.Tag("vmix_version", check.Version)
	}
	if err != nil {
		switch {
		case check.Answered:
			end("open_in_vmix", diagnostics.FailedPrecondition)
		case check.Running:
			end("vmix_api_unanswered", diagnostics.FailedPrecondition)
		default:
			end("vmix_unknown", diagnostics.InternalError)
		}
		walk.MsgBox(a.mw, title, "Adopting nothing: "+err.Error()+".\n\nOpen another preset in vMix, or close vMix, "+
			"and try again.", walk.MsgBoxIconWarning)
		return
	}
	original, err := os.ReadFile(p)
	if err != nil {
		end("unreadable", diagnostics.FailedPrecondition)
		walk.MsgBox(a.mw, title, fmt.Sprintf("Couldn't read %s: %v", name, err), walk.MsgBoxIconError)
		return
	}
	// The sources file holds the preset's callers alone, at File, New's clock slide, as Parker decided.
	adoption, err := vmix.Adopt(original, settings.NewDocument(),
		vmix.Relay{Hostname: engine.Hostname, Port: engine.Port, LatencyMs: engine.LatencyMs})
	if err != nil {
		end("not_a_preset", diagnostics.FailedPrecondition)
		walk.MsgBox(a.mw, title, fmt.Sprintf("Couldn't read %s as a vMix preset: %v", name, err), walk.MsgBoxIconError)
		return
	}
	usage.Set("inputs.adopted", len(adoption.Adopted))
	usage.Set("inputs.skipped", len(adoption.Skipped))
	for code, n := range skippedCounts(adoption.Skipped) {
		usage.Set("inputs.skipped."+code, n)
	}
	usage.Set("sources", len(adoption.Document.Sources))
	if len(adoption.Adopted) == 0 {
		end("no_callers", diagnostics.FailedPrecondition)
		walk.MsgBox(a.mw, title, name+" has no SRT callers to adopt."+skippedLines(adoption.Skipped), walk.MsgBoxIconInformation)
		return
	}
	if err := engine.Validate(adoption.Document.Config()); err != nil {
		end("invalid_sources", diagnostics.FailedPrecondition)
		walk.MsgBox(a.mw, title, "Adopting nothing, since the sources couldn't run: "+err.Error()+".", walk.MsgBoxIconWarning)
		return
	}
	stem := strings.TrimSuffix(p, filepath.Ext(p))
	file := stem + settings.Extension
	if !a.offerToSave(true) {
		return
	}
	if _, err := os.Stat(file); err == nil && walk.MsgBox(a.mw, title, filepath.Base(file)+" already exists. Replace it?",
		walk.MsgBoxYesNo|walk.MsgBoxIconWarning) != walk.DlgCmdYes {
		return
	}
	backup := stem + ".bak" + filepath.Ext(p)
	if err := files.Replace(backup, original); err != nil {
		end("backup_failed", diagnostics.InternalError)
		walk.MsgBox(a.mw, title, fmt.Sprintf("Adopting nothing, since %s couldn't be kept as %s: %v",
			name, filepath.Base(backup), err), walk.MsgBoxIconError)
		return
	}
	// The sources file goes first, so that the preset never calls streams that no file holds.
	if err := settings.SaveDocument(file, adoption.Document); err != nil {
		end("sources_save_failed", diagnostics.InternalError)
		walk.MsgBox(a.mw, title, fmt.Sprintf("Adopting nothing, since %s couldn't be saved: %v",
			filepath.Base(file), err), walk.MsgBoxIconError)
		return
	}
	if err := files.Replace(p, adoption.Preset); err != nil {
		end("preset_save_failed", diagnostics.InternalError)
		walk.MsgBox(a.mw, title, fmt.Sprintf("Adopting nothing, since %s couldn't be saved: %v.\n\n%s holds its callers' "+
			"sources, though the preset still calls them itself.", name, err, filepath.Base(file)), walk.MsgBoxIconError)
		return
	}
	end("adopted", diagnostics.OK)
	a.file, a.saved = file, adoption.Document
	a.show(adoption.Document)
	a.remember()
	// The preset now plays these sources from here, so they run at once, as Parker decided.
	a.start(adoption.Document)

	var b strings.Builder
	fmt.Fprintf(&b, "Adopted %d SRT callers from %s into %s, which is open now. The preset plays these sources from here:\n",
		len(adoption.Adopted), name, filepath.Base(file))
	for _, x := range adoption.Adopted {
		fmt.Fprintf(&b, "\nInput %d, %s: %s", x.Input.Number, x.Input.Title, x.Source)
	}
	b.WriteString(skippedLines(adoption.Skipped))
	fmt.Fprintf(&b, "\n\nA backup of %s was placed in %s.", name, filepath.Base(backup))
	walk.MsgBox(a.mw, title, b.String(), walk.MsgBoxIconInformation)
}

// skippedCounts counts the inputs adopting left as they were by why.
func skippedCounts(skipped []vmix.Skipped) map[string]int {
	counts := map[string]int{}
	for _, x := range skipped {
		counts[x.Code]++
	}
	return counts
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
