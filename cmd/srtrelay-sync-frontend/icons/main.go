// Command icons draws the frontend's icons, Font Awesome Free's arrow-down-up-lock in the colors
// below: one ICO file each for go-winres, which builds them into the program (main.go's
// go:generate lines, and winres/winres.json), and app.svg, which README.md shows.
//
//	go run ./icons -ico winres -svg icons/app.svg
package main

import (
	"bytes"
	_ "embed"
	"errors"
	"flag"
	"fmt"
	"image"
	"image/color"
	"log"
	"os"
	"path/filepath"

	"github.com/srwiley/oksvg"
	"github.com/srwiley/rasterx"
	"github.com/tc-hib/winres"
)

// svg is Font Awesome Free 7.3.1's svgs/solid/arrow-down-up-lock.svg, byte for byte, from
// FortAwesome/Font-Awesome at 14c65a3747d0f3b751f15831fc719236aea8729d, the tag 7.3.1 (Git's
// blob 817a4edb591a3c2f3ee7a8d4761e8fcab3bcc40f). Font Awesome Free's icons are under CC BY 4.0
// (its LICENSE.txt), and the file carries its attribution in a comment. It fills its one path
// with currentColor, which the icons below replace with their own.
//
//go:embed arrow-down-up-lock.svg
var svg []byte

// appColor is the program's own icon's, a blue that shows on light backgrounds and dark ones.
var appColor = color.RGBA{0x1f, 0x6f, 0xeb, 0xff}

// icons are the ICO files go-winres reads, by the color each is drawn in: app.ico is the
// program's, which Explorer shows, and the others the tray's and the window's, by how the
// sources are (health, in ../status.go).
var icons = map[string]color.RGBA{
	"app.ico":              appColor,
	"stopped.ico":          {0x80, 0x80, 0x80, 0xff},
	"all-aligned.ico":      {0x2e, 0xa0, 0x43, 0xff},
	"some-not-aligned.ico": {0xe0, 0xa0, 0x00, 0xff},
	"failing.ico":          {0xd0, 0x30, 0x30, 0xff},
}

// sizes are the sizes, in pixels, that Windows may show an icon at, from Microsoft Learn's
// "Construct your Windows app's icon": Windows uses the image of that size, or scales the next
// larger one down.
var sizes = []int{16, 20, 24, 30, 32, 36, 40, 48, 60, 64, 72, 80, 96, 256}

func main() {
	log.SetFlags(0)
	icoDir := flag.String("ico", "", "the `folder` to write the ICO files to")
	svgPath := flag.String("svg", "", "the `file` to write the program's icon to, as SVG")
	flag.Parse()
	if *icoDir == "" || *svgPath == "" || flag.NArg() > 0 {
		flag.Usage()
		os.Exit(2)
	}
	ink, err := inked()
	if err != nil {
		log.Fatal(err)
	}
	for name, c := range icons {
		if err := writeICO(filepath.Join(*icoDir, name), c, ink); err != nil {
			log.Fatal(err)
		}
	}
	framed, err := framed(appColor, ink)
	if err != nil {
		log.Fatal(err)
	}
	if err := os.WriteFile(*svgPath, framed, 0o644); err != nil {
		log.Fatal(err)
	}
}

// box is a rectangle of the SVG's plane, in its units.
type box struct{ x, y, w, h float64 }

// colored is the icon's SVG, drawn in c.
func colored(c color.RGBA) []byte {
	return bytes.ReplaceAll(svg, []byte("currentColor"), fmt.Appendf(nil, "#%02x%02x%02x", c.R, c.G, c.B))
}

// parse reads an SVG, which oksvg reads only once its currentColor is replaced.
func parse(svg []byte) (*oksvg.SvgIcon, error) {
	return oksvg.ReadIconStream(bytes.NewReader(svg), oksvg.StrictErrorMode)
}

// inked is the part of the SVG's plane that its path covers, to the unit. It isn't the SVG's
// viewBox: the lock's body runs 32 units below it.
func inked() (box, error) {
	icon, err := parse(colored(appColor))
	if err != nil {
		return box{}, err
	}
	vb := icon.ViewBox
	margin := max(vb.W, vb.H) / 2
	w, h := int(vb.W+2*margin), int(vb.H+2*margin)
	icon.Transform = rasterx.Identity.Translate(margin-vb.X, margin-vb.Y)
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	icon.Draw(rasterx.NewDasher(w, h, rasterx.NewScannerGV(w, h, img, img.Bounds())), 1)
	var ink image.Rectangle
	for y := range h {
		for x := range w {
			if img.RGBAAt(x, y).A != 0 {
				ink = ink.Union(image.Rect(x, y, x+1, y+1))
			}
		}
	}
	if ink.Empty() || ink.Min.X == 0 || ink.Min.Y == 0 || ink.Max.X == w || ink.Max.Y == h {
		return box{}, errors.New("the icon is empty, or runs too far past its viewBox to measure")
	}
	return box{
		float64(ink.Min.X) - margin + vb.X, float64(ink.Min.Y) - margin + vb.Y,
		float64(ink.Dx()), float64(ink.Dy()),
	}, nil
}

// framed is the icon's SVG drawn in c, with ink as its viewBox: an SVG shown as an image shows
// only its viewBox, which would cut the lock's body off.
func framed(c color.RGBA, ink box) ([]byte, error) {
	icon, err := parse(colored(c))
	if err != nil {
		return nil, err
	}
	vb := icon.ViewBox
	old := fmt.Appendf(nil, `viewBox="%g %g %g %g"`, vb.X, vb.Y, vb.W, vb.H)
	if bytes.Count(svg, old) != 1 {
		return nil, fmt.Errorf("the SVG doesn't hold %s once", old)
	}
	return bytes.Replace(colored(c), old, fmt.Appendf(nil, `viewBox="%g %g %g %g"`, ink.x, ink.y, ink.w, ink.h), 1), nil
}

// render draws the icon in c, its inked part ink centered on a transparent square of size
// pixels, which its longer side spans.
func render(size int, c color.RGBA, ink box) (*image.RGBA, error) {
	icon, err := parse(colored(c))
	if err != nil {
		return nil, err
	}
	s := float64(size) / max(ink.w, ink.h)
	icon.Transform = rasterx.Identity.
		Translate((float64(size)-ink.w*s)/2-ink.x*s, (float64(size)-ink.h*s)/2-ink.y*s).
		Scale(s, s)
	img := image.NewRGBA(image.Rect(0, 0, size, size))
	icon.Draw(rasterx.NewDasher(size, size, rasterx.NewScannerGV(size, size, img, img.Bounds())), 1)
	return img, nil
}

// writeICO writes an ICO file of the icon in c, at every size.
func writeICO(path string, c color.RGBA, ink box) error {
	var images []image.Image
	for _, size := range sizes {
		img, err := render(size, c, ink)
		if err != nil {
			return err
		}
		images = append(images, img)
	}
	icon, err := winres.NewIconFromImages(images)
	if err != nil {
		return err
	}
	var b bytes.Buffer
	if err := icon.SaveICO(&b); err != nil {
		return err
	}
	return os.WriteFile(path, b.Bytes(), 0o644)
}
