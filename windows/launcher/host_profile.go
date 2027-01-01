package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"unicode"
)

type HostConfig struct {
	Name, Access, Mode, Difficulty, Seed, Terrain                               string
	Port, Players, Protection                                                   int
	Flight, ForceMode, Structures, Hardcore, Parallel, Whitelist                bool
	View, Simulation, EntityRange, Compression, Pause, Idle, RateLimit, FarView int
	PackURL, PackSHA1, PackTitle                                                string
	RequirePack                                                                 bool
}

type Hosted struct {
	ID, World string
	Config    HostConfig
	Content   []hostFile
}

type hostFile struct {
	Name, Kind, Side string
	Token            string `json:",omitempty"`
}
type hostPick struct {
	file hostFile
	path string
}

var hostID = regexp.MustCompile("^[a-z2-7]{26}$")

func (c HostConfig) validate() error {
	for _, v := range []string{c.Name, c.Seed, c.PackURL, c.PackTitle} {
		if strings.IndexFunc(v, unicode.IsControl) >= 0 || strings.Contains(v, "\\") {
			return errors.New("Invalid server text")
		}
	}
	if strings.TrimSpace(c.Name) == "" || len([]rune(c.Name)) > 64 || len([]rune(c.Seed)) > 128 ||
		!slices.Contains([]string{"local", "lan", "online"}, c.Access) ||
		!slices.Contains([]string{"survival", "creative", "adventure", "spectator"}, c.Mode) ||
		!slices.Contains([]string{"peaceful", "easy", "normal", "hard"}, c.Difficulty) ||
		!slices.Contains([]string{"normal", "flat", "large_biomes", "amplified"}, c.Terrain) {
		return errors.New("Invalid server settings")
	}
	for _, r := range []struct {
		label       string
		n, min, max int
	}{
		{"Port", c.Port, 1, 65535}, {"Player limit", c.Players, 1, 1000}, {"Spawn protection", c.Protection, 0, 10000},
		{"View distance", c.View, 2, 32}, {"Simulation distance", c.Simulation, 2, 32}, {"Entity range", c.EntityRange, 10, 1000},
		{"Compression", c.Compression, -1, 1048576}, {"Pause delay", c.Pause, 0, 86400}, {"Idle timeout", c.Idle, 0, 1440},
		{"Packet limit", c.RateLimit, 0, 100000}, {"Saved chunk distance", c.FarView, 0, 64},
	} {
		if r.n < r.min || r.n > r.max {
			return fmt.Errorf("%s must be between %d and %d", r.label, r.min, r.max)
		}
	}
	if c.PackURL != "" {
		u, err := url.Parse(c.PackURL)
		if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || len(c.PackURL) > 2048 || strings.ContainsAny(c.PackURL, " #") {
			return errors.New("Use a public HTTPS link without credentials or fragments")
		}
	} else if c.RequirePack || c.PackSHA1 != "" {
		return errors.New("Choose a resource pack first")
	}
	if c.PackSHA1 != "" && !validHash(c.PackSHA1) {
		return errors.New("Invalid resource pack SHA-1")
	}
	return nil
}

// Write both keys explicitly. Horizon 26.4 defaults white-list to true.
// Access controls binding and authentication independently of list membership.
func (c HostConfig) properties() []byte {
	var b strings.Builder
	set := func(k string, v any) { fmt.Fprintf(&b, "%s=%v\n", k, v) }
	ip := "0.0.0.0"
	if c.Access == "local" {
		ip = "127.0.0.1"
	}
	set("server-ip", ip)
	set("server-port", c.Port)
	set("online-mode", c.Access == "online")
	set("enforce-secure-profile", c.Access == "online")
	set("white-list", c.Whitelist)
	set("enforce-whitelist", c.Whitelist)
	set("max-players", c.Players)
	set("motd", c.Name)
	set("level-name", "world")
	set("level-seed", c.Seed)
	set("level-type", "minecraft:"+c.Terrain)
	set("generate-structures", c.Structures)
	set("hardcore", c.Hardcore)
	if c.Hardcore {
		c.Difficulty = "hard"
	}
	set("gamemode", c.Mode)
	set("difficulty", c.Difficulty)
	set("spawn-protection", c.Protection)
	set("allow-flight", c.Flight)
	set("force-gamemode", c.ForceMode)
	set("view-distance", c.View)
	set("simulation-distance", c.Simulation)
	set("entity-broadcast-range-percentage", c.EntityRange)
	set("network-compression-threshold", c.Compression)
	set("pause-when-empty-seconds", c.Pause)
	set("player-idle-timeout", c.Idle)
	set("rate-limit", c.RateLimit)
	set("horizon-max-view-distance", c.FarView)
	set("resource-pack", c.PackURL)
	set("resource-pack-sha1", c.PackSHA1)
	set("require-resource-pack", c.RequirePack)
	return []byte(b.String())
}

func (a *App) hostDir(id string) string { return a.private("servers", id) }

func (a *App) readHost(id string) (Hosted, error) {
	var h Hosted
	if !hostID.MatchString(id) {
		return h, errors.New("Invalid server ID")
	}
	base := a.hostDir(id)
	for _, p := range []string{a.hostDir(""), base, join(base, "profile.json")} {
		if err := regular(p); err != nil {
			return h, err
		}
	}
	b, err := os.ReadFile(join(base, "profile.json"))
	if err != nil {
		return h, err
	}
	if json.Unmarshal(b, &h) != nil || h.ID != "" && h.ID != id {
		return Hosted{}, errors.New("Invalid server profile")
	}
	h.ID = id
	h.Config.PackSHA1 = strings.ToLower(h.Config.PackSHA1)
	return h, h.Config.validate()
}
func (a *App) hosts() ([]Hosted, error) {
	entries, err := os.ReadDir(a.hostDir(""))
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var list []Hosted
	var problem error
	for _, e := range entries {
		if !e.IsDir() || !hostID.MatchString(e.Name()) {
			continue
		}
		h, err := a.readHost(e.Name())
		if err != nil {
			problem = err
			continue
		}
		list = append(list, h)
	}
	slices.SortFunc(list, func(a, b Hosted) int { return strings.Compare(a.Config.Name, b.Config.Name) })
	return list, problem
}

func (a *App) saveHost(ctx context.Context, r Request) error {
	r.Host.PackSHA1 = strings.ToLower(r.Host.PackSHA1)
	if err := r.Host.validate(); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if r.Name != "" {
		h, err := a.readHost(r.Name)
		if err != nil {
			return err
		}
		if st := a.hostStatus(); st.Active && st.ID == h.ID {
			return errors.New("Stop this server before editing it")
		}
		h.Config = r.Host
		return h.save(a.hostDir(h.ID))
	}
	if !r.AcceptEULA {
		return errors.New("Review and accept the Minecraft EULA first")
	}
	if err := os.MkdirAll(a.hostDir(""), 0700); err != nil {
		return err
	}
	if err := regular(a.hostDir("")); err != nil {
		return err
	}
	tmp, err := os.MkdirTemp(a.hostDir(""), ".new-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	h := Hosted{ID: strings.ToLower(rand.Text()), Config: r.Host}
	if err = a.installHostFiles(ctx, tmp, &h, r); err != nil {
		return err
	}
	if err = write(join(tmp, "eula.txt"), []byte("eula=true\n")); err != nil {
		return err
	}
	if err = h.save(tmp); err != nil {
		return err
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	if err = os.Rename(tmp, a.hostDir(h.ID)); err != nil {
		return err
	}
	a.picks = nil
	return nil
}
func (h Hosted) save(base string) error {
	b, err := json.MarshalIndent(h, "", "  ")
	if err != nil {
		return err
	}
	return write(join(base, "profile.json"), b)
}

func (a *App) pickHost(r Request) ([]hostFile, error) {
	if !slices.Contains([]string{"mod", "world", "shader", "resource", "data"}, r.Kind) {
		return nil, errors.New("Unknown server content")
	}
	paths, err := a.choose(r.Kind, r.Folder || r.Kind == "world")
	if err != nil {
		return nil, err
	}
	if (r.Kind == "world" || r.Kind == "shader") && len(paths) > 1 {
		return nil, errors.New("Choose one item at a time")
	}
	if a.picks == nil {
		a.picks = map[string]hostPick{}
	}
	var files []hostFile
	for _, p := range paths {
		it, err := inspect(p, r.Kind)
		if err != nil {
			return nil, err
		}
		f := hostFile{it.Name, r.Kind, it.Side, rand.Text()}
		a.picks[f.Token] = hostPick{f, p}
		files = append(files, f)
	}
	return files, nil
}

func (a *App) installHostFiles(ctx context.Context, base string, h *Hosted, r Request) error {
	var world string
	if r.World != "" {
		if !simple(r.World) {
			return errors.New("Invalid world")
		}
		world = a.path("saves", r.World)
	}
	var files []hostPick
	for _, token := range r.Picks {
		p, ok := a.picks[token]
		if !ok {
			return errors.New("Choose the server files again")
		}
		if p.file.Kind == "world" {
			if world != "" {
				return errors.New("Select only one world")
			}
			world = p.path
		} else {
			files = append(files, p)
		}
	}
	if world != "" {
		if _, err := inspect(world, "world"); err != nil {
			return err
		}
		h.World = filepath.Base(world)
		a.progress("Copying "+h.World, -1)
		if err := a.copyWithContext(ctx, world, join(base, "world")); err != nil {
			return err
		}
	}
	server, player := &App{root: base}, &App{root: join(base, "player")}
	shader := false
	for i, p := range files {
		f := p.file
		f.Token = ""
		a.progress("Installing "+f.Name, float64(i)/float64(len(files)))
		it, err := inspect(p.path, f.Kind)
		if err != nil {
			return err
		}
		if it.Side != f.Side {
			return errors.New("Manifest changed. Choose the mod again")
		}
		switch f.Kind {
		case "data":
			err = a.copyWithContext(ctx, p.path, join(base, "world", "datapacks", it.Name))
		case "resource", "shader":
			if f.Kind == "shader" && shader {
				return errors.New("Select only one shader")
			}
			shader = shader || f.Kind == "shader"
			err = player.installHostPackage(ctx, p)
		case "mod":
			switch f.Side {
			case "server", "both":
				err = server.installHostPackage(ctx, p)
			case "", "client":
			default:
				return errors.New("Unknown Horizon mod side")
			}
			if err == nil && f.Side != "server" {
				err = player.installHostPackage(ctx, p)
			}
		default:
			return errors.New("Invalid server content")
		}
		if err != nil {
			return err
		}
		h.Content = append(h.Content, f)
	}
	return nil
}

func (a *App) installHostPackage(ctx context.Context, p hostPick) error {
	req := Request{Kind: p.file.Kind, Enabled: true}
	base, err := a.location(req)
	if err != nil {
		return err
	}
	if err = os.MkdirAll(a.private(), 0700); err != nil {
		return err
	}
	it, err := inspect(p.path, req.Kind)
	if err != nil {
		return err
	}
	if err = a.importWithContext(ctx, base, p.path, req); err != nil {
		return err
	}
	return a.toggle(it, req)
}
