package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"time"
)

const version = "26.4"
const repo = "Kebinnnnn1/RustCraft-IOS"
const releases = "https://github.com/" + repo + "/releases/latest"

var revision = "798abd42a58bcbf8cc2de9c06d41604d065af35c"
var join = filepath.Join

type Config struct {
	Minecraft       string
	Profile         string
	Enabled         bool
	MinimizeToTray  bool
	MicrophoneGrant string
}
type Request struct {
	Host                                                  HostConfig
	Picks                                                 []string
	AcceptEULA                                            bool
	Offset                                                int
	Action, Kind, World, Name, Address, Previous, Profile string
	Enabled, Folder, SkipEffects                          bool
}
type State struct {
	MicrophoneStale                    bool
	Hosted                             []Hosted
	HostStatus                         HostStatus
	Config                             Config
	Ready, Client, Installed, Managed  bool
	PrivateJDK, SystemJDK, SkipEffects bool
	Root, Resources, Revision, Problem string
	Worlds                             []string
	Servers                            []Server
	Items                              []Item
}
type App struct {
	micStale, micDirty bool
	host               *hostSession
	hostCatalog        packPage
	picks              map[string]hostPick
	catalog            packPage
	restart            func(string, string) error
	gameRunning        func(bool)
	root               string
	programs           string
	config             Config
	progress           func(string, float64)
	choose             func(string, bool) ([]string, error)
	open               func(string) error
	setupCmd           func(*exec.Cmd)
}

func file(p string) bool { s, e := os.Stat(p); return e == nil && s.Mode().IsRegular() }
func dir(p string) bool  { s, e := os.Stat(p); return e == nil && s.IsDir() }
func simple(s string) bool {
	return filepath.IsLocal(s) && s != "." && filepath.Base(s) == s && !strings.ContainsAny(s, "/\\:\r\n\x00") && s == strings.TrimRight(s, " .")
}
func (a *App) path(parts ...string) string    { return join(a.root, join(parts...)) }
func (a *App) private(parts ...string) string { return a.path(".rustcraft", join(parts...)) }
func (a *App) init() error {
	a.config = Config{Minecraft: join(os.Getenv("APPDATA"), ".minecraft"), Profile: "Balanced"}
	if err := os.MkdirAll(a.private(), 0755); err != nil {
		return err
	}
	b, e := os.ReadFile(a.private("launcher.json"))
	if e == nil {
		if err := json.Unmarshal(b, &a.config); err != nil {
			return fmt.Errorf("Read launcher.json: %w", err)
		}
	} else if !os.IsNotExist(e) {
		return e
	}
	a.micDirty = true
	return a.restore()
}
func write(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".rc-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(data)
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}
func (a *App) save(c Config) error {
	b, _ := json.MarshalIndent(c, "", "  ")
	if err := write(a.private("launcher.json"), b); err != nil {
		return err
	}
	a.config = c
	return nil
}
func prepared(p string) bool {
	var m struct {
		Minecraft string
		Schema    int
		Data      int `json:"data_version"`
	}
	d, err := os.ReadFile(join(p, "horizon-resources.json"))
	if err != nil || json.Unmarshal(d, &m) != nil || m.Minecraft != version || m.Schema != 7 || m.Data != 5136 {
		return false
	}
	for _, n := range []string{"assets", "data", "worldgen"} {
		if !dir(join(p, n)) {
			return false
		}
	}
	for _, n := range []string{"asset-index.json", "block-tags.json", "facts.json"} {
		if !file(join(p, n)) {
			return false
		}
	}
	return true
}
func (a *App) resources() string {
	for _, p := range []string{a.private("prepared"), a.path(version), a.path(".local", "horizon-client", version), a.path("resources")} {
		if prepared(p) {
			return p
		}
	}
	return ""
}
func (a *App) state(r Request) State {
	// Validate at most once per batch of library changes, off the UI thread.
	if a.micDirty {
		a.refreshMicrophone()
		a.micDirty = false
	}
	p := a.resources()
	s := State{MicrophoneStale: a.micStale, Config: a.config, Root: a.root, Ready: p != "", Managed: p != "" && file(join(p, ".piston")), Resources: p, Client: file(a.program("horizon-client.exe")), Installed: file(clientJar(a.config.Minecraft)), Revision: revision}
	s.SkipEffects = s.Managed && file(join(p, ".no-effects"))
	s.PrivateJDK = a.privateJDK()
	s.SystemJDK = !s.PrivateJDK && systemJDK()
	es, e := os.ReadDir(a.path("saves"))
	if e != nil && !os.IsNotExist(e) {
		s.Problem = e.Error()
	}
	for _, d := range es {
		if d.IsDir() && file(a.path("saves", d.Name(), "level.dat")) {
			s.Worlds = append(s.Worlds, d.Name())
		}
	}
	s.HostStatus = a.hostStatus()
	s.Hosted, e = a.hosts()
	if e != nil {
		s.Problem = "Cannot read hosted servers. " + e.Error()
	}
	s.Servers, e = a.servers(nil)
	if e != nil {
		s.Problem = "Cannot read servers.dat. " + e.Error()
	}
	if r.Kind != "" {
		if !slices.Contains(s.Worlds, r.World) {
			r.World = ""
			if len(s.Worlds) > 0 {
				r.World = s.Worlds[0]
			}
		}
		if r.Kind != "data" || r.World != "" {
			s.Items, e = a.items(r)
			if e != nil {
				s.Problem = e.Error()
			}
		}
	}
	return s
}
func (a *App) run(ctx context.Context, r Request) (any, error) {
	if (r.Action == "prepare" || r.Action == "installUpdate") && a.hostStatus().Active {
		return nil, errors.New("Stop your hosted server first so it can save")
	}
	switch r.Action {
	case "saveHost":
		return nil, a.saveHost(ctx, r)
	case "pickHost":
		return a.pickHost(r)
	case "clearHostPicks":
		a.picks = nil
		return nil, nil
	case "hostEULA":
		return nil, a.open("https://aka.ms/MinecraftEULA")
	case "searchHostPacks":
		page, err := searchPackPage(ctx, r.Name, r.Offset)
		if err == nil {
			a.hostCatalog = page
		}
		return page, err
	case "chooseHostPack":
		return a.chooseHostPack(ctx, r.Name)
	case "packChecksum":
		return a.packChecksum()
	case "hostStatus":
		return a.hostStatus(), nil
	case "hostLog", "hostFolder", "startHost", "stopHost", "joinHost", "hostWhitelist":
		return a.hostAction(r)
	case "state":
		return a.state(r), nil
	case "microphone":
		c := a.config
		c.MicrophoneGrant = ""
		if r.Enabled {
			digest, err := a.suiteDigest()
			if err != nil {
				return nil, err
			}
			c.MicrophoneGrant = digest
		}
		err := a.save(c)
		if err == nil {
			a.micStale = false
		}
		return nil, err
	case "tray":
		c := a.config
		c.MinimizeToTray = r.Enabled
		return nil, a.save(c)
	case "packDetails":
		return a.packDetails(ctx, r.Name)
	case "searchPacks":
		return a.searchPacks(ctx, r.Name, r.Offset)
	case "installPack":
		return a.installPack(ctx, r.Name)
	case "profile":
		if _, ok := profiles[r.Profile]; !ok {
			return nil, errors.New("Choose a desktop profile")
		}
		c := a.config
		c.Profile = r.Profile
		c.Enabled = r.Enabled
		return nil, a.save(c)
	case "minecraft":
		paths, e := a.choose("minecraft", true)
		if e != nil || len(paths) == 0 {
			return nil, e
		}
		if !file(clientJar(paths[0])) {
			return nil, errors.New("Choose the .minecraft folder containing versions/26.4")
		}
		c := a.config
		c.Minecraft = paths[0]
		return nil, a.save(c)
	case "prepare":
		err := a.prepare(ctx, r.Kind == "piston", !r.SkipEffects)
		if err != nil && ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, err
	case "play":
		return nil, a.play(r)
	case "add", "edit", "forget":
		_, err := a.servers(&r)
		return nil, err
	case "import", "toggle", "archive", "backup":
		err := a.manage(r)
		if r.Kind == "mod" {
			a.micDirty = true
		}
		return nil, err
	case "folder":
		return nil, a.open(a.root)
	case "backups":
		p := a.private("archive")
		if err := os.MkdirAll(p, 0755); err != nil {
			return nil, err
		}
		return nil, a.open(p)
	case "jdk":
		err := a.installJDK(ctx, jdks[runtime.GOARCH])
		if err != nil && ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, err
	case "installUpdate":
		return nil, a.installUpdate(ctx, r.Name)
	case "updates":
		return updates(ctx)
	case "download":
		return nil, a.open(releases)
	}
	return nil, errors.New("Unknown action")
}
func (a *App) play(r Request) error {
	return a.playWithResources(r, a.resources())
}
func (a *App) playWithResources(r Request, res string) (result error) {
	if res == "" {
		return errors.New("Prepare Horizon 26.4 before playing")
	}
	args := []string{"--resources", res, "--game-dir", a.root}
	if r.World != "" {
		if !simple(r.World) || !file(a.path("saves", r.World, "level.dat")) {
			return errors.New("World no longer exists")
		}
		args = append(args, "--quickPlaySingleplayer", r.World)
	} else if r.Address != "" {
		if !validHost(r.Address) {
			return errors.New("Invalid server address")
		}
		args = append(args, "--quickPlayMultiplayer", r.Address)
	}
	log, err := os.Create(a.private("last-launch.log"))
	if err != nil {
		return err
	}
	defer log.Close()
	if err = a.restore(); err != nil {
		return err
	}
	if a.config.Enabled {
		defer func() { result = errors.Join(result, a.restore()) }()
		if err = a.apply(); err != nil {
			return err
		}
	}
	a.progress("Game running. Close Horizon to resume managing your files.", -1)
	cmd := exec.Command(a.program("horizon-client.exe"), args...)
	cmd.Dir = a.root
	permission := a.microphonePermission()
	a.micStale = a.config.MicrophoneGrant != "" && permission == "0"
	cmd.Env = append(os.Environ(), "RUSTCRAFT_SUITE_MIC="+permission)
	cmd.Stdout = log
	cmd.Stderr = log
	a.setupCmd(cmd)
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("Could not start Horizon: %w", err)
	}
	if a.config.MinimizeToTray && a.gameRunning != nil {
		a.gameRunning(true)
		defer a.gameRunning(false)
	}
	if err := cmd.Wait(); err != nil {
		return fmt.Errorf("Horizon stopped (%v). See .rustcraft/last-launch.log", err)
	}
	return nil
}

// Profiles only own these keys for the duration of a game. Never replace an
// options file wholesale on exit, since Horizon also saves bindings and packs.
var profiles = map[string][4]int{
	"Efficiency": {60, 8, 70, 6}, "Balanced": {90, 12, 85, 8}, "High refresh": {144, 10, 75, 6}, "Quality": {90, 18, 100, 10},
}

type changes map[string]*string

func str(s string) *string { return &s }
func lines(p string) ([]byte, error) {
	b, e := os.ReadFile(p)
	if os.IsNotExist(e) {
		return nil, nil
	}
	return b, e
}
func value(b []byte, key string) *string {
	var found *string
	for _, l := range strings.Split(string(b), "\n") {
		if v, ok := strings.CutPrefix(strings.TrimSuffix(l, "\r"), key+":"); ok {
			found = str(v)
		}
	}
	return found
}
func patch(p string, m changes) error {
	b, e := lines(p)
	if e != nil {
		return e
	}
	out := bytes.Buffer{}
	for len(b) > 0 {
		i := bytes.IndexByte(b, '\n')
		if i < 0 {
			i = len(b)
		} else {
			i++
		}
		l := b[:i]
		b = b[i:]
		k, _, ok := strings.Cut(string(l), ":")
		if _, set := m[k]; !set || !ok {
			out.Write(l)
		}
	}
	for k, v := range m {
		if v != nil {
			if out.Len() > 0 && out.Bytes()[out.Len()-1] != '\n' {
				out.WriteByte('\n')
			}
			fmt.Fprintf(&out, "%s:%s\n", k, *v)
		}
	}
	if out.Len() == 0 {
		return write(p, nil)
	}
	return write(p, out.Bytes())
}

const opts = "options.txt"
const graphics = "horizon-graphics.txt"

type snapshot struct {
	Keys    changes
	Missing bool
}

func (a *App) apply() error {
	p, ok := profiles[a.config.Profile]
	if !ok {
		return errors.New("Unknown profile")
	}
	n := func(i int) *string { return str(fmt.Sprint(p[i])) }
	edits := map[string]changes{
		opts:     {"maxFps": n(0), "renderDistance": n(1), "simulationDistance": n(3), "enableVsync": str("false")},
		graphics: {"targetFps": n(0), "resolutionScale": n(2), "dynamicResolution": str(fmt.Sprint(p[2] < 100))},
	}
	old := map[string]snapshot{}
	for f, keys := range edits {
		b, e := lines(a.path(f))
		if e != nil {
			return e
		}
		old[f] = snapshot{changes{}, b == nil}
		for k := range keys {
			old[f].Keys[k] = value(b, k)
		}
	}
	b, _ := json.Marshal(old)
	if e := write(a.private("restore.json"), b); e != nil {
		return e
	}
	for f, m := range edits {
		if e := patch(a.path(f), m); e != nil {
			return e
		}
	}
	return nil
}
func (a *App) restore() error {
	p := a.private("restore.json")
	b, e := os.ReadFile(p)
	if os.IsNotExist(e) {
		return nil
	}
	if e != nil {
		return e
	}
	var old map[string]snapshot
	if e = json.Unmarshal(b, &old); e != nil {
		return e
	}
	for _, f := range []string{opts, graphics} {
		s, ok := old[f]
		if !ok {
			continue
		}
		path := a.path(f)
		if e = patch(path, s.Keys); e != nil {
			return e
		}
		if s.Missing {
			if info, err := os.Stat(path); err == nil && info.Size() == 0 {
				if err = os.Remove(path); err != nil {
					return err
				}
			}
		}
	}
	return os.Remove(p)
}
func archiveName() string { return time.Now().Format("20060102-150405.000") }
