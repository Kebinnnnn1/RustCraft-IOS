package main

import (
	"errors"
	"golang.org/x/sys/windows"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
)

func restartUpdated(exe, stage string) error {
	cmd := exec.Command(exe, "--after-update", strconv.Itoa(os.Getpid()), stage)
	cmd.Dir = filepath.Dir(exe)
	if err := cmd.Start(); err != nil {
		return err
	}
	_ = cmd.Process.Release()
	return nil
}

// Wait before opening the game-directory lock or WebView profile. Only
// remove the named backup in a real, adjacent staging directory.
func finishUpdate(exe string) error {
	if len(os.Args) != 4 || os.Args[1] != "--after-update" {
		return nil
	}
	pid, err := strconv.ParseUint(os.Args[2], 10, 32)
	if err != nil || pid == 0 || !regexp.MustCompile(`^\.rustcraft-update-[0-9]{1,10}$`).MatchString(os.Args[3]) {
		return errors.New("Invalid update handoff")
	}
	parent, err := windows.OpenProcess(windows.SYNCHRONIZE, false, uint32(pid))
	if err == nil {
		defer windows.CloseHandle(parent)
		status, err := windows.WaitForSingleObject(parent, 30000)
		if err != nil || status != windows.WAIT_OBJECT_0 {
			return errors.New("Close the previous launcher and reopen RustCraft")
		}
	} else if !errors.Is(err, windows.ERROR_INVALID_PARAMETER) {
		return err
	}
	dir := join(filepath.Dir(exe), os.Args[3])
	if info, err := os.Lstat(dir); err == nil && info.IsDir() && info.Mode()&os.ModeSymlink == 0 {
		_ = os.Remove(join(dir, "previous.exe"))
		_ = os.Remove(dir)
	}
	return nil
}
