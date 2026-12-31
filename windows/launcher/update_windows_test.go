package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
)

// Exercise the running-image rename on real x64 and Arm Windows runners.
// A copy in t.TempDir is the only image the child can move.
func TestRunningImageUpdate(t *testing.T) {
	exe, err := os.Executable()
	must(t, err)
	if os.Getenv("RC_UPDATE_TEST") == exe {
		dir := filepath.Dir(exe)
		must(t, replaceLauncher(exe, join(dir, "next.exe"), join(dir, "previous.exe"), func() error {
			return exec.Command(exe, "-test.run=^$").Run()
		}))
		return
	}
	dir := t.TempDir()
	src, err := os.ReadFile(exe)
	must(t, err)
	current := join(dir, "launcher.exe")
	must(t, os.WriteFile(current, src, 0700))
	must(t, os.WriteFile(join(dir, "next.exe"), src, 0700))
	must(t, verifyMachine(current, runtime.GOARCH))
	child := exec.Command(current, "-test.run=^TestRunningImageUpdate$")
	child.Env = append(os.Environ(), "RC_UPDATE_TEST="+current)
	if out, err := child.CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	if !file(current) || !file(join(dir, "previous.exe")) {
		t.Fatal("handoff failed")
	}
}
