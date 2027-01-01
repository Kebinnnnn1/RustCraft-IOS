package main

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Grant the selected package, not a permanent privilege to any future
// download declaring the same mod ID. An ambiguous install fails closed.
func (a *App) suiteDigest() (string, error) {
	items, err := a.items(Request{Kind: "mod"})
	if err != nil {
		return "", err
	}
	var name string
	for _, item := range items {
		if item.ID != "rustcraft_suite" {
			continue
		}
		if name != "" {
			return "", errors.New("Keep only one RustCraft Suite package in the Mods library")
		}
		if !item.Enabled || item.Problem != "" || !strings.EqualFold(filepath.Ext(item.Name), ".hmod") {
			return "", errors.New("Enable the trusted RustCraft Suite .hmod in Library first")
		}
		name = item.Name
	}
	if name == "" {
		return "", errors.New("Import and enable RustCraft Suite in Library first")
	}
	f, err := os.Open(a.path("horizon-mods", name))
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err = io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}
func (a *App) microphonePermission() string {
	if a.config.MicrophoneGrant != "" {
		if digest, err := a.suiteDigest(); err == nil && digest == a.config.MicrophoneGrant {
			return "1"
		}
	}
	return "0"
}

// Keep the UI honest when a mod is replaced. Launch still verifies the
// installed bytes independently, including in an isolated hosted profile.
func (a *App) refreshMicrophone() {
	a.micStale = a.config.MicrophoneGrant != "" && a.microphonePermission() != "1"
}
