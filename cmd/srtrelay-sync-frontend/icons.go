package main

import (
	"github.com/tailscale/walk"
)

// healthIcons are the resource IDs, in winres/winres.json, of the icons that icons/ draws for how
// the sources are. ID 1 is the program's own icon.
var healthIcons = map[health]int{
	stopped:        2,
	allAligned:     3,
	someNotAligned: 4,
	failing:        5,
}

// createIcons loads the icons from the program's resources, where Windows picks the size for
// each place and scale it shows them at.
func (a *app) createIcons() error {
	a.icons = map[health]*walk.Icon{}
	for h, id := range healthIcons {
		icon, err := walk.NewIconFromResourceId(id)
		if err != nil {
			return err
		}
		a.icons[h] = icon
	}
	return nil
}
