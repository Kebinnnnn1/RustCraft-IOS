package main

import (
	"crypto/sha256"
	"fmt"
	"log"
	"path/filepath"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	trayMessage    = 0x8000 + 317
	restoreMessage = trayMessage + 1
)

var controls = windows.NewLazySystemDLL("comctl32.dll")

// Match the existing per-game-folder lock, including hidden windows. Do not
// activate unrelated WebView2 programs or other portable installations.
func instanceProperty(root string) *uint16 {
	sum := sha256.Sum256([]byte(strings.ToLower(filepath.Clean(root))))
	return wide(fmt.Sprintf("RustCraft-%x", sum[:16]))
}

func activateExisting(root string) bool {
	prop := instanceProperty(root)
	var target uintptr
	enum := windows.NewCallback(func(hwnd, _ uintptr) uintptr {
		v, _, _ := user.NewProc("GetPropW").Call(hwnd, uintptr(unsafe.Pointer(prop)))
		if v != 0 {
			target = hwnd
			return 0
		}
		return 1
	})
	user.NewProc("EnumWindows").Call(enum, 0)
	if target == 0 {
		return false
	}
	var pid uint32
	user.NewProc("GetWindowThreadProcessId").Call(target, uintptr(unsafe.Pointer(&pid)))
	if pid != 0 {
		user.NewProc("AllowSetForegroundWindow").Call(uintptr(pid))
	}
	ok, _, _ := user.NewProc("PostMessageW").Call(target, restoreMessage, 0, 0)
	return ok != 0
}

// NOTIFYICONDATAW for 64-bit Windows. Use the default notification protocol.
type notifyIcon struct {
	Size                uint32
	Window              uintptr
	ID, Flags, Callback uint32
	Icon                uintptr
	Tip                 [128]uint16
	State, Mask         uint32
	Info                [256]uint16
	Version             uint32
	Title               [64]uint16
	InfoFlags           uint32
	GUID                windows.GUID
	Balloon             uintptr
}

type launcherTray struct {
	window          uintptr
	running, hidden bool
}

func (t *launcherTray) notify(action uintptr) bool {
	n := notifyIcon{Window: t.window, ID: 1, Flags: 7, Callback: trayMessage}
	n.Size = uint32(unsafe.Sizeof(n))
	n.Icon, _, _ = user.NewProc("GetClassLongPtrW").Call(t.window, ^uintptr(13)) // GCLP_HICON
	copy(n.Tip[:], windows.StringToUTF16("RustCraft · Click to restore"))
	ok, _, _ := shell.NewProc("Shell_NotifyIconW").Call(action, uintptr(unsafe.Pointer(&n)))
	return ok != 0
}

func (t *launcherTray) hide() {
	if !t.running || t.hidden {
		return
	}
	// Keep the launcher reachable if Explorer cannot create the icon.
	if !t.notify(0) {
		log.Print("Could not create tray icon")
		return
	}
	t.hidden = true
	user.NewProc("ShowWindow").Call(t.window, 0)
}

func (t *launcherTray) restore() {
	if t.hidden {
		t.notify(2)
		t.hidden = false
	}
	show := uintptr(5) // SW_SHOW preserves a maximized window
	if iconic, _, _ := user.NewProc("IsIconic").Call(t.window); iconic != 0 {
		show = 9
	}
	user.NewProc("ShowWindow").Call(t.window, show)
	user.NewProc("SetForegroundWindow").Call(t.window)
}

func (t *launcherTray) game(running bool) {
	t.running = running
	if running {
		t.hide()
	} else if t.hidden {
		t.restore()
	}
}

// Install and service the subclass on WebView2's window thread.
func (t *launcherTray) attach(root string) error {
	prop := instanceProperty(root)
	taskbar, _, _ := user.NewProc("RegisterWindowMessageW").Call(uintptr(unsafe.Pointer(wide("TaskbarCreated"))))
	cb := windows.NewCallback(func(hwnd, msg, wp, lp, id, ref uintptr) uintptr {
		switch msg {
		case restoreMessage:
			t.restore()
			return 0
		case trayMessage:
			if lp == 0x202 || lp == 0x205 {
				t.restore()
			} // left/right button up
			return 0
		case 0x10, 0x112: // close or minimize while playing
			if t.running && (msg == 0x10 || wp&0xfff0 == 0xf020) {
				t.hide()
				if t.hidden {
					return 0
				}
			}
		case 0x82: // WM_NCDESTROY
			if t.hidden {
				t.notify(2)
			}
			user.NewProc("RemovePropW").Call(hwnd, uintptr(unsafe.Pointer(prop)))
		case taskbar:
			if taskbar != 0 && t.hidden && !t.notify(0) {
				t.restore()
			}
		}
		r, _, _ := controls.NewProc("DefSubclassProc").Call(hwnd, msg, wp, lp)
		return r
	})
	if ok, _, err := controls.NewProc("SetWindowSubclass").Call(t.window, cb, 1, 0); ok == 0 {
		return err
	}
	if ok, _, err := user.NewProc("SetPropW").Call(t.window, uintptr(unsafe.Pointer(prop)), 1); ok == 0 {
		return err
	}
	return nil
}
