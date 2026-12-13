// Package files writes files whole.
package files

import (
	"os"
	"path/filepath"
)

// Replace writes data to the file at p, through a file beside it that it then renames over p,
// so that a failed write leaves the file as it was.
func Replace(p string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(p), filepath.Base(p)+".*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), p)
}
