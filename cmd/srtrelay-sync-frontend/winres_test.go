package main

import (
	"os"
	"regexp"
	"testing"
)

// dateVersion is the frontend's version, its release's date (AGENTS.md, "Scope"): YYYY.M.D
// without leading zeros, and _1 to _99 for a later release on the same day, as fe-msi-kit's
// date_product_version takes it for the installer.
var dateVersion = regexp.MustCompile(`^(\d{4})\.([1-9]|1[0-2])\.([1-9]|[12]\d|3[01])(?:_([1-9]\d?))?$`)

// TestVersion holds the version resource's four versions to the one in its ProductVersion
// string: FileVersion the same, and the fixed versions the same numbers, with the same day's
// release as the fourth, 0 for the first.
func TestVersion(t *testing.T) {
	resource, err := readVersionResource()
	if err != nil {
		t.Fatal(err)
	}
	strings := resource.Info["0409"]
	product := strings["ProductVersion"]
	if version() != product {
		t.Errorf("version() is %q, not ProductVersion %q", version(), product)
	}
	m := dateVersion.FindStringSubmatch(product)
	if m == nil {
		t.Fatalf("ProductVersion %q isn't YYYY.M.D or YYYY.M.D_N", product)
	}
	if strings["FileVersion"] != product {
		t.Errorf("FileVersion %q isn't ProductVersion %q", strings["FileVersion"], product)
	}
	release := m[4]
	if release == "" {
		release = "0"
	}
	fixed := m[1] + "." + m[2] + "." + m[3] + "." + release
	if resource.Fixed.Product != fixed || resource.Fixed.File != fixed {
		t.Errorf("fixed versions %q and %q, want %q for %q", resource.Fixed.Product, resource.Fixed.File, fixed, product)
	}
}

// TestQuitEventMatchesInstaller holds the installer's custom action, which quits a running copy
// before its files are replaced or removed, to the event that --quit signals.
func TestQuitEventMatchesInstaller(t *testing.T) {
	source, err := os.ReadFile("../../crates/srtrelay-sync-frontend-msi-ca/src/frontend.rs")
	if err != nil {
		t.Fatal(err)
	}
	want := regexp.MustCompile(`const QUIT_EVENT: &str = r"` + regexp.QuoteMeta(quitEvent) + `";`)
	if !want.Match(source) {
		t.Errorf("crates/srtrelay-sync-frontend-msi-ca/src/frontend.rs doesn't define QUIT_EVENT as %q", quitEvent)
	}
}
