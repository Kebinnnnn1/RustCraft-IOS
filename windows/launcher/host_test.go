package main

import (
	"bufio"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

func hostDefaults() HostConfig {
	return HostConfig{Name: "My server", Access: "local", Port: 25565, Players: 8, Mode: "survival", Difficulty: "normal", Protection: 16, Terrain: "normal", Structures: true, View: 10, Simulation: 8, EntityRange: 100, Compression: 256, Pause: 60}
}
func TestHostAccess(t *testing.T) {
	for _, access := range []string{"local", "online", "lan"} {
		c := hostDefaults()
		c.Access = access
		must(t, c.validate())
		for _, enabled := range []bool{false, true} {
			c.Whitelist = enabled
			p := string(c.properties())
			for _, key := range []string{"white-list", "enforce-whitelist"} {
				if !strings.Contains(p, fmt.Sprintf("\n%s=%t\n", key, enabled)) {
					t.Fatal(p)
				}
			}
			if strings.Contains(p, "online-mode=true") != (access == "online") || strings.Contains(p, "server-ip=127.0.0.1") != (access == "local") {
				t.Fatal(p)
			}
		}
	}
	c := hostDefaults()
	c.Name = "bad\nwhite-list=true"
	if c.validate() == nil {
		t.Fatal("property injection")
	}
}
func TestHostedFilesAndEdit(t *testing.T) {
	a := fixture(t)
	r := Request{Host: hostDefaults(), World: "original"}
	put(t, a.path("saves", "original", "level.dat"), "world")
	if a.saveHost(t.Context(), r) == nil {
		t.Fatal("no agreement")
	}
	r.AcceptEULA = true
	mod := join(t.TempDir(), "shared")
	put(t, join(mod, "horizon-mod.toml"), "id='shared'\nside='both'\n")
	a.choose = func(string, bool) ([]string, error) { return []string{mod}, nil }
	files, err := a.pickHost(Request{Kind: "mod", Folder: true})
	must(t, err)
	r.Picks = []string{files[0].Token}
	must(t, a.saveHost(t.Context(), r))
	hosts, err := a.hosts()
	must(t, err)
	if len(hosts) != 1 || hosts[0].Config.Whitelist {
		t.Fatal(hosts)
	}
	h := hosts[0]
	base := a.hostDir(h.ID)
	for _, root := range []string{base, join(base, "player")} {
		if !strings.Contains(read(t, join(root, mods)), "mod.shared:true") {
			t.Fatal(root)
		}
	}
	put(t, join(base, "whitelist.json"), "[]")
	h.Config.Whitelist = true
	must(t, a.saveHost(t.Context(), Request{Name: h.ID, Host: h.Config}))
	got, err := a.readHost(h.ID)
	must(t, err)
	if !got.Config.Whitelist || read(t, join(base, "whitelist.json")) != "[]" || read(t, join(base, "world", "level.dat")) != "world" || len(got.Content) != 1 {
		t.Fatal(got)
	}
	if _, err = a.readHost("../"); err == nil {
		t.Fatal("invalid id")
	}
	if a.saveHost(t.Context(), r) == nil {
		t.Fatal("expired picker token")
	}
}

// Reuse the test executable as a child so the same lifecycle runs on
// Windows and Linux, without a network listener or game assets.
func TestHostHelper(t *testing.T) {
	if os.Getenv("RUSTCRAFT_TEST_SERVER") != "1" {
		return
	}
	fmt.Println(`[Server thread/INFO]: Done (2.000s)! For help, type "help"`)
	in := bufio.NewScanner(os.Stdin)
	for in.Scan() {
		fmt.Println(in.Text())
		if in.Text() == "stop" {
			return
		}
	}
	t.Fatal("missing stop")
}
func TestHostLifecycle(t *testing.T) {
	a := fixture(t)
	resources(t, a.path(version))
	must(t, a.saveHost(t.Context(), Request{Host: hostDefaults(), AcceptEULA: true}))
	hosts, err := a.hosts()
	must(t, err)
	h := hosts[0]
	exe, err := os.Executable()
	must(t, err)
	a.setupCmd = func(c *exec.Cmd) {
		if !strings.Contains(strings.Join(c.Args, " "), "--dedicated --nogui") || c.Dir != a.hostDir(h.ID) {
			t.Fatal(c.Args, c.Dir)
		}
		c.Path = exe
		c.Args = []string{exe, "-test.run=^TestHostHelper$"}
		c.Env = append(c.Env, "RUSTCRAFT_TEST_SERVER=1")
	}
	put(t, join(a.hostDir(h.ID), "server.properties"), "white-list=true\n")
	must(t, a.startHost(h))
	defer a.shutdownHost()
	deadline := time.Now().Add(10 * time.Second)
	for !a.hostStatus().Ready {
		if time.Now().After(deadline) || !a.hostStatus().Active {
			t.Fatal(a.hostStatus())
		}
		time.Sleep(10 * time.Millisecond)
	}
	if !strings.Contains(read(t, join(a.hostDir(h.ID), "server.properties")), "white-list=false\n") {
		t.Fatal("stale whitelist")
	}
	if a.startHost(h) == nil || a.saveHost(t.Context(), Request{Name: h.ID, Host: h.Config}) == nil {
		t.Fatal("live profile changed")
	}
	r := Request{Action: "hostWhitelist", Name: h.ID, Kind: "add", Profile: "Alex\nstop"}
	if _, err = a.hostAction(r); err == nil {
		t.Fatal("command injection")
	}
	r.Profile = "Alex"
	_, err = a.hostAction(r)
	must(t, err)
	must(t, a.stopHost())
	select {
	case <-a.host.done:
	case <-time.After(10 * time.Second):
		t.Fatal("server did not stop")
	}
	log, err := hostLog(a.hostDir(h.ID))
	must(t, err)
	if !strings.Contains(log, "whitelist add Alex") || a.hostStatus().Active || a.hostStatus().Problem != "" {
		t.Fatal(log, a.hostStatus())
	}
}
