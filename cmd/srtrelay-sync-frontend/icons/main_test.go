package main

import (
	"bytes"
	"image"
	"image/color"
	"testing"

	"github.com/srwiley/rasterx"
)

// bounds is the part of img that's drawn on.
func bounds(img *image.RGBA) image.Rectangle {
	var drawn image.Rectangle
	for y := img.Rect.Min.Y; y < img.Rect.Max.Y; y++ {
		for x := img.Rect.Min.X; x < img.Rect.Max.X; x++ {
			if img.RGBAAt(x, y).A != 0 {
				drawn = drawn.Union(image.Rect(x, y, x+1, y+1))
			}
		}
	}
	return drawn
}

func TestInked(t *testing.T) {
	ink, err := inked()
	if err != nil {
		t.Fatal(err)
	}
	// Read from the path itself: the horizontal line starts at x 32, the bar above it at y 0, and
	// the lock's body, at the right, ends at x 576 and y 544.
	if want := (box{32, 0, 544, 544}); ink != want {
		t.Errorf("inked = %+v, want %+v", ink, want)
	}
}

func TestRender(t *testing.T) {
	ink, err := inked()
	if err != nil {
		t.Fatal(err)
	}
	c := icons["all-aligned.ico"]
	for _, size := range sizes {
		img, err := render(size, c, ink)
		if err != nil {
			t.Fatal(err)
		}
		// The inked part is square, so it spans the whole square.
		if drawn := bounds(img); drawn != img.Rect {
			t.Errorf("%d px: drawn on %v", size, drawn)
		}
		var solid int
		for y := range size {
			for x := range size {
				if img.RGBAAt(x, y) == c {
					solid++
				}
			}
		}
		if share := float64(solid) / float64(size*size); share < 0.2 || share > 0.8 {
			t.Errorf("%d px: %.0f%% of the square is the icon's color", size, share*100)
		}
		if corner := img.RGBAAt(0, 0); corner != (color.RGBA{}) {
			t.Errorf("%d px: the corner is %v, not transparent", size, corner)
		}
	}
}

func TestFramed(t *testing.T) {
	ink, err := inked()
	if err != nil {
		t.Fatal(err)
	}
	b, err := framed(appColor, ink)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(b, []byte(`viewBox="32 0 544 544"`)) || !bytes.Contains(b, []byte(`fill="#1f6feb"`)) ||
		bytes.Contains(b, []byte("currentColor")) {
		t.Errorf("framed = %s", b)
	}
	// Drawn to fill its viewBox, as an image shows it, it fills the viewBox and falls nowhere
	// outside it, on a canvas larger than the viewBox.
	icon, err := parse(b)
	if err != nil {
		t.Fatal(err)
	}
	icon.SetTarget(0, 0, 544, 544)
	img := image.NewRGBA(image.Rect(0, 0, 600, 600))
	icon.Draw(rasterx.NewDasher(600, 600, rasterx.NewScannerGV(600, 600, img, img.Bounds())), 1)
	if drawn := bounds(img); drawn != image.Rect(0, 0, 544, 544) {
		t.Errorf("drawn on %v", drawn)
	}
}
