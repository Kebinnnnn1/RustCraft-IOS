package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	webview "github.com/jchv/go-webview2"
	"github.com/jchv/go-webview2/webviewloader"
	"golang.org/x/sys/windows"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sync"
	"syscall"
	"unsafe"
)

var shell = windows.NewLazySystemDLL("shell32.dll")
var user = windows.NewLazySystemDLL("user32.dll")
var ole = windows.NewLazySystemDLL("ole32.dll")

func wide(s string) *uint16 { p, _ := windows.UTF16PtrFromString(s); return p }
func notice(msg string) {
	user.NewProc("MessageBoxW").Call(0, uintptr(unsafe.Pointer(wide(msg))), uintptr(unsafe.Pointer(wide("RustCraft"))), 0x30)
}
func show(p string) error {
	rc, _, _ := shell.NewProc("ShellExecuteW").Call(0, uintptr(unsafe.Pointer(wide("open"))), uintptr(unsafe.Pointer(wide(p))), 0, 0, 1)
	if rc <= 32 {
		return fmt.Errorf("Windows could not open %s", p)
	}
	return nil
}

// OPENFILENAMEW, using the Explorer style multi-select buffer.
type openFile struct {
	Size                           uint32
	Owner, Instance                uintptr
	Filter, Custom                 *uint16
	MaxCustom, Index               uint32
	File                           *uint16
	Max                            uint32
	TitleBuffer                    *uint16
	TitleMax                       uint32
	Initial, Title                 *uint16
	Flags                          uint32
	Offset, Ext                    uint16
	Default                        *uint16
	Data, Hook, Template, Reserved uintptr
	Reserved2, FlagsEx             uint32
}
type browseInfo struct {
	Owner, Root     uintptr
	Display, Title  *uint16
	Flags           uint32
	Callback, Param uintptr
	Image           int32
}

func pick(owner uintptr, kind string, folder bool) ([]string, error) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	hr, _, _ := ole.NewProc("CoInitializeEx").Call(0, 2)
	if hr > 1 {
		return nil, fmt.Errorf("Cannot open file dialog (%x)", hr)
	}
	defer ole.NewProc("CoUninitialize").Call()
	buf := make([]uint16, 65536)
	if folder {
		title := "Choose a folder to import"
		if kind == "minecraft" {
			title = "Select the .minecraft folder containing versions, libraries and assets"
		}
		info := browseInfo{Owner: owner, Title: wide(title), Flags: 0x51, Display: &buf[0]}
		id, _, _ := shell.NewProc("SHBrowseForFolderW").Call(uintptr(unsafe.Pointer(&info)))
		if id == 0 {
			return nil, nil
		}
		defer ole.NewProc("CoTaskMemFree").Call(id)
		ok, _, _ := shell.NewProc("SHGetPathFromIDListW").Call(id, uintptr(unsafe.Pointer(&buf[0])))
		if ok == 0 {
			return nil, fmt.Errorf("Choose a local folder")
		}
		return []string{windows.UTF16ToString(buf)}, nil
	}
	filter := map[string]string{"mod": "*.hmod;*.zip", "shader": "*.zip;*.hshader", "resource": "*.zip", "data": "*.zip"}[kind]
	filters := append(windows.StringToUTF16("Packages ("+filter+")"), windows.StringToUTF16(filter)...)
	filters = append(filters, 0)
	o := openFile{Owner: owner, Filter: &filters[0], Index: 1, File: &buf[0], Max: uint32(len(buf)), Title: wide("Import into RustCraft"), Flags: 0x80000 | 0x1000 | 0x800 | 0x200 | 8}
	o.Size = uint32(unsafe.Sizeof(o))
	dlg := windows.NewLazySystemDLL("comdlg32.dll")
	ok, _, _ := dlg.NewProc("GetOpenFileNameW").Call(uintptr(unsafe.Pointer(&o)))
	if ok == 0 {
		code, _, _ := dlg.NewProc("CommDlgExtendedError").Call()
		if code != 0 {
			return nil, fmt.Errorf("File dialog error %x. Try a smaller batch", code)
		}
		return nil, nil
	}
	var paths []string
	for i, start := 0, 0; i < len(buf); i++ {
		if buf[i] != 0 {
			continue
		}
		if i == start {
			break
		}
		paths = append(paths, windows.UTF16ToString(buf[start:i]))
		start = i + 1
	}
	if len(paths) > 1 {
		for i := 1; i < len(paths); i++ {
			paths[i] = join(paths[0], paths[i])
		}
		paths = paths[1:]
	}
	return paths, nil
}

func main() {
	if len(os.Args) == 2 && os.Args[1] == "--verify-bundle" {
		if err := verifyBundle(runtimeZip); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	runtime.LockOSThread()
	// Let WebView2 render fonts and paths at the display's pixel density.
	// The Win32 window sizes below are in physical pixels.
	user.NewProc("SetProcessDPIAware").Call()
	dpi := uintptr(96)
	if proc := user.NewProc("GetDpiForSystem"); proc.Find() == nil {
		if d, _, _ := proc.Call(); d > 0 {
			dpi = d
		}
	}
	px := func(logical uint) uint { return (logical*uint(dpi) + 48) / 96 }
	exe, e := os.Executable()
	if e != nil {
		notice(e.Error())
		return
	}
	if err := finishUpdate(exe); err != nil {
		notice(err.Error())
		return
	}
	local, e := os.UserCacheDir()
	if e != nil {
		notice(e.Error())
		return
	}
	root := gameFolder(filepath.Dir(exe), local, runtimeZip != "")
	if e = os.MkdirAll(root, 0700); e != nil {
		notice(e.Error())
		return
	}
	m, e := windows.CreateFile(wide(join(root, ".rustcraft.lock")), windows.GENERIC_WRITE, 0, nil, windows.OPEN_ALWAYS, windows.FILE_ATTRIBUTE_HIDDEN, 0)
	if e != nil {
		if activateExisting(root) {
			return
		}
		notice("Close any running copy of RustCraft and check that the game folder is writable. " + e.Error())
		return
	}
	defer windows.CloseHandle(m)
	app := &App{root: root, open: show, setupCmd: func(c *exec.Cmd) { c.SysProcAttr = &syscall.SysProcAttr{CreationFlags: 0x08000000} }}
	if e = app.init(); e != nil {
		notice("Use a writable folder. " + e.Error())
		return
	}
	if runtimeZip != "" {
		app.restart = restartUpdated
		if err := app.installRuntime(runtimeZip); err != nil {
			notice("RustCraft could not set up its game files. " + err.Error())
			return
		}
		// A downloaded EXE may be started from a shared downloads folder.
		// Only search the verified runtime and Windows for WebView2Loader.
		if err := windows.SetDefaultDllDirectories(windows.LOAD_LIBRARY_SEARCH_SYSTEM32 | windows.LOAD_LIBRARY_SEARCH_USER_DIRS); err != nil {
			notice(err.Error())
			return
		}
		add := windows.NewLazySystemDLL("kernel32.dll").NewProc("AddDllDirectory")
		if cookie, _, err := add.Call(uintptr(unsafe.Pointer(wide(app.programs)))); cookie == 0 {
			notice(err.Error())
			return
		}
	}
	if installed, err := webviewloader.GetInstalledVersion(); err != nil || installed == "" {
		notice("Install Microsoft Edge WebView2 Runtime from microsoft.com/edge/webview2 and reopen RustCraft.")
		return
	}
	logFile, err := os.Create(app.private("desktop.log"))
	if err == nil {
		defer logFile.Close()
		log.SetOutput(logFile)
	}
	metric := user.NewProc("GetSystemMetrics")
	sw, _, _ := metric.Call(0)
	sh, _, _ := metric.Call(1)
	width, height := min(px(1160), uint(sw)*94/100), min(px(760), uint(sh)*90/100)
	w := webview.NewWithOptions(webview.WebViewOptions{
		AutoFocus: true,
		DataPath:  join(local, "RustCraft", "WebView"),
		WindowOptions: webview.WindowOptions{
			Title: "RustCraft", IconId: 1, Width: width, Height: height, Center: true,
		},
	})
	if w == nil {
		notice("Install the Microsoft Edge WebView2 Runtime, then reopen RustCraft.")
		return
	}
	defer w.Destroy()
	w.SetSize(int(min(width, px(740))), int(min(height, px(500))), webview.HintMin)
	owner := uintptr(w.Window())
	tray := &launcherTray{window: owner}
	if err := tray.attach(root); err != nil {
		log.Printf("Tray unavailable: %v", err)
	} else {
		app.gameRunning = func(running bool) { w.Dispatch(func() { tray.game(running) }) }
	}
	// Run native modal dialogs on the owner's STA after the WebView callback
	// returns. Only the worker waits for selection and copies the files.
	closed := make(chan struct{})
	app.choose = func(k string, f bool) ([]string, error) {
		type selection struct {
			paths []string
			err   error
		}
		ch := make(chan selection, 1)
		w.Dispatch(func() {
			focus, _, _ := user.NewProc("GetFocus").Call()
			paths, err := pick(owner, k, f)
			user.NewProc("EnableWindow").Call(owner, 1)
			if focus != 0 {
				user.NewProc("SetFocus").Call(focus)
			}
			ch <- selection{paths, err}
		})
		select {
		case result := <-ch:
			return result.paths, result.err
		case <-closed:
			return nil, context.Canceled
		}
	}
	// Only the embedded document knows this launch's capability. No web server,
	// shell strings, caller-selected executable paths or generic URL handlers.
	key := rand.Text()
	var busy bool
	var cancel context.CancelFunc
	var jobs sync.WaitGroup
	// Keep at most one UI callback outstanding for progress, even when a
	// large import produces thousands of events before WebView can paint.
	var progressMu sync.Mutex
	var progressPending bool
	var latest []byte
	app.progress = func(msg string, n float64) {
		event, err := json.Marshal(map[string]any{"progress": msg, "fraction": n})
		if err != nil {
			return
		}
		progressMu.Lock()
		latest = event
		pending := progressPending
		progressPending = true
		progressMu.Unlock()
		if !pending {
			w.Dispatch(func() {
				progressMu.Lock()
				b := latest
				progressPending = false
				progressMu.Unlock()
				w.Eval("window.receive(" + string(b) + ")")
			})
		}
	}
	err = w.Bind("desktop", func(token string, r Request) error {
		if token != key {
			return fmt.Errorf("Untrusted document")
		}
		if r.Action == "hideTray" {
			w.Dispatch(tray.hide)
			return nil
		}
		if r.Action == "cancel" {
			if cancel != nil {
				cancel()
			}
			return nil
		}
		if busy {
			return fmt.Errorf("Wait for the current task")
		}
		busy = true
		ctx, stop := context.WithCancel(context.Background())
		cancel = stop
		jobs.Add(1)
		go func() {
			defer jobs.Done()
			defer stop()
			data, e := app.run(ctx, r)
			reply := map[string]any{"result": data}
			if e != nil {
				reply["error"] = e.Error()
			}
			b, err := json.Marshal(reply)
			if err != nil {
				b = []byte(`{"error":"Could not encode the launcher response"}`)
			}
			w.Dispatch(func() {
				if r.Action == "installUpdate" && e == nil {
					w.Terminate()
					return
				}
				busy = false
				cancel = nil
				w.Eval("window.receive(" + string(b) + ")")
			})
		}()
		return nil
	})
	if err != nil {
		notice(err.Error())
		return
	}
	w.SetHtml(launcherPage(key))
	w.Run()
	close(closed)
	if cancel != nil {
		cancel()
	}
	// If the launcher closes during gameplay, keep the lock until the client's
	// settings have been restored. The game is never forcibly terminated.
	jobs.Wait()
	app.shutdownHost()
}
