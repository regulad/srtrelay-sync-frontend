package main

import (
	"encoding/json"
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
	data, err := os.ReadFile("winres/winres.json")
	if err != nil {
		t.Fatal(err)
	}
	var resources struct {
		Version map[string]map[string]struct {
			Fixed struct {
				File    string `json:"file_version"`
				Product string `json:"product_version"`
			} `json:"fixed"`
			Info map[string]map[string]string `json:"info"`
		} `json:"RT_VERSION"`
	}
	if err := json.Unmarshal(data, &resources); err != nil {
		t.Fatal(err)
	}
	version := resources.Version["#1"]["0000"]
	strings := version.Info["0409"]
	product := strings["ProductVersion"]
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
	if version.Fixed.Product != fixed || version.Fixed.File != fixed {
		t.Errorf("fixed versions %q and %q, want %q for %q", version.Fixed.Product, version.Fixed.File, fixed, product)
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
