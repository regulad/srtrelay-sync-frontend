package main

import (
	_ "embed"
	"encoding/json"
)

// winresJSON is what go-winres builds the program's resources from, its version resource among
// them.
//
//go:embed winres/winres.json
var winresJSON []byte

// versionResource is the version resource, as winres.json gives it.
type versionResource struct {
	Fixed struct {
		File    string `json:"file_version"`
		Product string `json:"product_version"`
	} `json:"fixed"`
	// Info is the strings, by language.
	Info map[string]map[string]string `json:"info"`
}

// readVersionResource reads the version resource from winres.json.
func readVersionResource() (versionResource, error) {
	var resources struct {
		Version map[string]map[string]versionResource `json:"RT_VERSION"`
	}
	if err := json.Unmarshal(winresJSON, &resources); err != nil {
		return versionResource{}, err
	}
	return resources.Version["#1"]["0000"], nil
}

// version is the frontend's version, its version resource's ProductVersion string, which the
// installer takes too.
func version() string {
	if v, err := readVersionResource(); err == nil {
		if product := v.Info["0409"]["ProductVersion"]; product != "" {
			return product
		}
	}
	return "unknown"
}
