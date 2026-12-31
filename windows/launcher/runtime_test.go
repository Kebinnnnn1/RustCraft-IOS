package main

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

func bundleFixture(t *testing.T, version, extra string, corrupt bool) string {
	t.Helper()
	var b bytes.Buffer
	w := zip.NewWriter(&b)
	names := append([]string{}, requiredPrograms...)
	if extra != "" {
		names = append(names, extra)
	}
	for _, name := range names {
		content := name + "-" + version
		sum := fmt.Sprintf("%x", sha256.Sum256([]byte(content)))
		if corrupt && name == "horizon-client.exe" {
			sum = strings.Repeat("0", 64)
		}
		f, err := w.CreateHeader(&zip.FileHeader{Name: name, Comment: sum, Method: zip.Deflate})
		must(t, err)
		_, err = f.Write([]byte(content))
		must(t, err)
	}
	must(t, w.Close())
	return b.String()
}
func TestBundledGameLocation(t *testing.T) {
	local, downloads := t.TempDir(), t.TempDir()
	if gameFolder(downloads, local, true) != join(local, "RustCraft", "Game") {
		t.Fatal("game would be stored in Downloads")
	}
	put(t, join(downloads, "horizon-client.exe"), "old")
	put(t, join(downloads, "horizon-prepare.exe"), "old")
	if gameFolder(downloads, local, true) != downloads {
		t.Fatal("did not pick up portable installation")
	}
}
func TestRuntimeInstallRepairUpdate(t *testing.T) {
	a := fixture(t)
	put(t, a.path("saves", "Home", "level.dat"), "world")
	put(t, a.path("horizon-client.exe"), "legacy")
	put(t, a.path("options.txt"), "user")
	resources(t, a.private("prepared"))
	payload := bundleFixture(t, "a", "", false)
	must(t, verifyBundle(payload))
	must(t, a.installRuntime(payload))
	client := a.program("horizon-client.exe")
	if !a.state(Request{}).Client || client == a.path("horizon-client.exe") {
		t.Fatal("using old client")
	}
	stamp := time.Unix(1600000000, 0)
	must(t, os.Chtimes(client, stamp, stamp))
	must(t, os.Remove(a.program("horizon-prepare.exe")))
	must(t, a.installRuntime(payload))
	info, err := os.Stat(client)
	must(t, err)
	if !info.ModTime().Equal(stamp) || !file(a.program("horizon-prepare.exe")) {
		t.Fatal("cache reuse or repair failed")
	}
	put(t, client, "horizon-client.exe-z")
	must(t, a.installRuntime(payload))
	if read(t, client) != "horizon-client.exe-a" {
		t.Fatal("did not repair a same-size change")
	}
	must(t, a.installRuntime(bundleFixture(t, "b", "", false)))
	if read(t, client) != "horizon-client.exe-b" || read(t, a.path("horizon-client.exe")) != "legacy" || read(t, a.path("saves", "Home", "level.dat")) != "world" || read(t, a.path("options.txt")) != "user" || !prepared(a.private("prepared")) {
		t.Fatal("runtime update changed game files or left old client")
	}
}
func TestRejectDamagedRuntime(t *testing.T) {
	a := fixture(t)
	must(t, a.installRuntime(bundleFixture(t, "a", "", false)))
	for _, bad := range []string{"", bundleFixture(t, "b", "../escape", false), bundleFixture(t, "b", "Horizon-Client.exe", false), bundleFixture(t, "b", "", true)} {
		if err := a.installRuntime(bad); err == nil {
			t.Fatal("accepted invalid runtime")
		}
		if read(t, a.program("horizon-client.exe")) != "horizon-client.exe-a" {
			t.Fatal("damaged previous program")
		}
	}
}
