package main

import (
	"archive/zip"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// Keep saves, downloaded resources and configuration outside the replaceable
// runtime. Only recognize the old portable layout beside an existing client.
func gameFolder(exeDir, local string, bundled bool) string {
	if !bundled || (file(join(exeDir, "horizon-client.exe")) && file(join(exeDir, "horizon-prepare.exe"))) {
		return exeDir
	}
	return join(local, "RustCraft", "Game")
}

func (a *App) program(name string) string {
	if a.programs == "" {
		return a.path(name)
	}
	return join(a.programs, name)
}

const oraclePath = "SetupFiles/mods/horizon/src/test/java/dev/horizonlab/parity/VanillaHeightmapOracle.java"

var requiredPrograms = []string{
	"horizon-client.exe", "horizon-prepare.exe", "horizon-wasm-std.wasm", "WebView2Loader.dll",
	"SetupFiles/research-lock.json", oraclePath, "LICENSE", "THIRD_PARTY_NOTICES.md",
	"Launcher-Licenses/poppins-OFL.txt", "Launcher-Licenses/arvo-OFL.txt", "README.md",
}

// The archive is a read-only string in RustCraft.exe. Read it in place, and
// stream one file at a time so startup doesn't need a second client-sized buffer.
func (a *App) installRuntime(payload string) error {
	z, err := zip.NewReader(strings.NewReader(payload), int64(len(payload)))
	if err != nil {
		return err
	}
	names := make(map[string]bool, len(z.File))
	for _, item := range z.File {
		key := strings.ToLower(item.Name)
		_, err := hex.DecodeString(item.Comment)
		if !relative(item.Name) || !item.Mode().IsRegular() || names[key] || len(item.Comment) != 64 || err != nil {
			return fmt.Errorf("invalid bundled file %q", item.Name)
		}
		names[key] = true
	}
	for _, name := range requiredPrograms {
		if !names[strings.ToLower(name)] {
			return fmt.Errorf("missing bundled file %s", name)
		}
	}
	folder := a.private("runtime-" + runtime.GOARCH)
	if err := os.MkdirAll(folder, 0700); err != nil {
		return err
	}
	root, err := os.OpenRoot(folder)
	if err != nil {
		return err
	}
	defer root.Close()
	for _, item := range z.File {
		if err := installProgram(root, item); err != nil {
			return fmt.Errorf("installing %s: %w", item.Name, err)
		}
	}
	a.programs = folder
	return nil
}

// Each ZIP entry carries the build's SHA-256. Verify cached programs before
// use, and never replace a working file with a partial or corrupt download.
func installProgram(root *os.Root, item *zip.File) error {
	name := filepath.FromSlash(item.Name)
	if info, err := root.Lstat(name); err == nil && info.Mode().IsRegular() && uint64(info.Size()) == item.UncompressedSize64 {
		f, err := root.Open(name)
		if err != nil {
			return err
		}
		h := sha256.New()
		_, err = io.Copy(h, f)
		f.Close()
		if err != nil {
			return err
		}
		if hex.EncodeToString(h.Sum(nil)) == item.Comment {
			return nil
		}
	}
	if err := root.MkdirAll(filepath.Dir(name), 0700); err != nil {
		return err
	}
	data, err := item.Open()
	if err != nil {
		return err
	}
	defer data.Close()
	tmp := ".install-" + rand.Text()
	f, err := root.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0700)
	if err != nil {
		return err
	}
	defer root.Remove(tmp)
	h := sha256.New()
	_, err = io.Copy(io.MultiWriter(f, h), data)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if hex.EncodeToString(h.Sum(nil)) != item.Comment {
		return errors.New("bundle checksum mismatch")
	}
	return root.Rename(tmp, name)
}

// Used by the native Windows build job. No WebView, game data or network.
func verifyBundle(payload string) error {
	tmp, err := os.MkdirTemp("", "RustCraft-check-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	a := App{root: tmp}
	if err = a.installRuntime(payload); err != nil {
		return err
	}
	if err = os.Remove(a.program("horizon-prepare.exe")); err != nil {
		return err
	}
	if err = a.installRuntime(payload); err != nil {
		return err
	}
	for _, name := range requiredPrograms {
		if !file(a.program(name)) {
			return fmt.Errorf("missing after extraction: %s", name)
		}
	}
	return nil
}
