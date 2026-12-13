package main

import (
	"fmt"
	"log/slog"
	"os"
	"path/filepath"

	"github.com/regulad/srtrelay-sync-frontend/internal/settings"
	"github.com/tailscale/walk"
	"github.com/tailscale/win"
)

// fileFilter is what the File menu's dialogs list.
const fileFilter = title + " sources (*" + settings.Extension + ")|*" + settings.Extension

// documentName is the open document's name, as the title bar and the questions show it.
func (a *app) documentName() string {
	if a.file == "" {
		return "Untitled"
	}
	return filepath.Base(a.file)
}

// modified reports whether the window shows other than where the open document is kept.
func (a *app) modified() bool {
	return !a.edited().Equal(a.saved)
}

// showTitle names the open document in the title bar, marked while it's modified.
func (a *app) showTitle() {
	t := a.documentName() + " - " + title
	if a.modified() {
		t = "*" + t
	}
	if a.mw.Title() != t {
		a.mw.SetTitle(t)
	}
}

// keep saves d where the open document is kept: its sources file, or settings.toml for Untitled.
func (a *app) keep(d settings.Document) error {
	var err error
	if a.file != "" {
		err = settings.SaveDocument(a.file, d)
	} else {
		err = settings.Save(settings.Settings{Untitled: d})
	}
	if err == nil {
		a.saved = d
	}
	a.showTitle()
	return err
}

// remember records in settings.toml which document is open, so that the next start opens it.
// Untitled is kept there only while it's open.
func (a *app) remember() {
	s := settings.Settings{File: a.file, Untitled: settings.NewDocument()}
	if a.file == "" {
		s.Untitled = a.saved
	}
	if err := settings.Save(s); err != nil {
		slog.Error("saving the settings", "error", err)
		walk.MsgBox(a.mw, title, "Couldn't save the settings, so the next start may open another document: "+
			err.Error(), walk.MsgBoxIconWarning)
	}
}

// offerToSave asks whether to save the open document's changes before they're lost, and saves
// them if asked to. replacing is whether another document takes its place, which loses
// Untitled's sources too, since only settings.toml holds them. It reports whether to go on.
func (a *app) offerToSave(replacing bool) bool {
	if !a.modified() && !(replacing && a.file == "" && len(a.edited().Sources) > 0) {
		return true
	}
	a.showWindow()
	switch walk.MsgBox(a.mw, title, "Save changes to "+a.documentName()+"?", walk.MsgBoxYesNoCancel|walk.MsgBoxIconQuestion) {
	case walk.DlgCmdYes:
		return a.save()
	case walk.DlgCmdNo:
		return true
	}
	return false
}

// save saves the document as the window shows it to its sources file, or asks for one while
// Untitled is open. It reports whether it saved.
func (a *app) save() bool {
	if a.file == "" {
		return a.saveAs()
	}
	if err := a.keep(a.edited()); err != nil {
		walk.MsgBox(a.mw, title, "Couldn't save "+a.documentName()+": "+err.Error(), walk.MsgBoxIconError)
		return false
	}
	return true
}

// saveAs saves the document as the window shows it to a sources file the operator chooses, which
// is then the one open. It reports whether it saved.
func (a *app) saveAs() bool {
	dialog := walk.FileDialog{Title: "Save the sources", Filter: fileFilter, FilePath: a.file, Flags: win.OFN_OVERWRITEPROMPT}
	if a.file == "" {
		dialog.FilePath = "sources" + settings.Extension
	}
	if ok, err := dialog.ShowSave(a.mw); err != nil {
		walk.MsgBox(a.mw, title, "Couldn't ask where to save the sources: "+err.Error(), walk.MsgBoxIconError)
		return false
	} else if !ok {
		return false
	}
	// The dialog asked before replacing the file named, but not one with the extension added.
	p := settings.WithExtension(dialog.FilePath)
	if p != dialog.FilePath {
		if _, err := os.Stat(p); err == nil && walk.MsgBox(a.mw, title, filepath.Base(p)+" already exists. Replace it?",
			walk.MsgBoxYesNo|walk.MsgBoxIconWarning) != walk.DlgCmdYes {
			return false
		}
	}
	d := a.edited()
	if err := settings.SaveDocument(p, d); err != nil {
		walk.MsgBox(a.mw, title, "Couldn't save "+filepath.Base(p)+": "+err.Error(), walk.MsgBoxIconError)
		return false
	}
	a.file, a.saved = p, d
	a.remember()
	a.showTitle()
	return true
}

// newDocument opens a new Untitled, with no sources, which stops the sources that run, as Parker
// decided.
func (a *app) newDocument() {
	if !a.offerToSave(true) {
		return
	}
	a.file, a.saved = "", settings.NewDocument()
	a.show(a.saved)
	a.remember()
	a.stopAll()
}

// open opens a sources file the operator chooses, and starts its sources, as the frontend's start
// does, as Parker decided.
func (a *app) open() {
	if !a.offerToSave(true) {
		return
	}
	dialog := walk.FileDialog{Title: "Open sources", Filter: fileFilter}
	if a.file != "" {
		dialog.InitialDirPath = filepath.Dir(a.file)
	}
	if ok, err := dialog.ShowOpen(a.mw); err != nil {
		walk.MsgBox(a.mw, title, "Couldn't ask which file to open: "+err.Error(), walk.MsgBoxIconError)
		return
	} else if !ok {
		return
	}
	d, err := settings.LoadDocument(dialog.FilePath)
	if err != nil {
		walk.MsgBox(a.mw, title, fmt.Sprintf("Couldn't open %s: %v", filepath.Base(dialog.FilePath), err), walk.MsgBoxIconError)
		return
	}
	a.file, a.saved = dialog.FilePath, d
	a.show(d)
	a.remember()
	if len(d.Sources) > 0 {
		a.start(d.Named())
	} else {
		a.stopAll()
	}
}

// quit quits, once the open document's changes are saved or let go. The quit that a copy started
// with --quit asks for doesn't come here: it comes as vMix closes, when nobody may be there to
// answer.
func (a *app) quit() {
	if a.offerToSave(false) {
		walk.App().Exit(0)
	}
}
