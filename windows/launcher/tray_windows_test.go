package main

import (
	"runtime"
	"testing"
	"unsafe"
)

// Exercise the real window subclass and second-launch signal without a shell
// notification area or a visible game window on the Windows CI runners.
func TestHiddenLauncherActivation(t *testing.T) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	hwnd, _, err := user.NewProc("CreateWindowExW").Call(0, uintptr(unsafe.Pointer(wide("STATIC"))), 0,
		0x80000000, 0, 0, 0, 0, 0, 0, 0, 0)
	if hwnd == 0 {
		t.Fatal(err)
	}
	defer user.NewProc("DestroyWindow").Call(hwnd)
	root := t.TempDir()
	tray := &launcherTray{window: hwnd}
	must(t, tray.attach(root))
	if activateExisting(t.TempDir()) {
		t.Fatal("activated another installation")
	}
	if !activateExisting(root) {
		t.Fatal("hidden launcher not found")
	}
	var msg [8]uintptr
	found, _, _ := user.NewProc("PeekMessageW").Call(uintptr(unsafe.Pointer(&msg[0])), hwnd, restoreMessage, restoreMessage, 1)
	if found == 0 {
		t.Fatal("missing restore message")
	}
}
