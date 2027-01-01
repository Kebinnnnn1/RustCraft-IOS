package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha512"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"slices"
	"strings"
	"testing"
)

func TestModrinthResourcePacks(t *testing.T) {
	a := fixture(t)
	var archive bytes.Buffer
	z := zip.NewWriter(&archive)
	entry, err := z.Create("pack.mcmeta")
	must(t, err)
	_, err = io.WriteString(entry, `{"pack":{"pack_format":1}}`)
	must(t, err)
	must(t, z.Close())
	old := httpClient
	defer func() { httpClient = old }()
	filename := "Green.zip"
	host := packCDN
	hash := fmt.Sprintf("%x", sha512.Sum512(archive.Bytes()))
	data := archive.String()
	var transfers int
	httpClient = &http.Client{Transport: fakeTransport(func(r *http.Request) (*http.Response, error) {
		var body string
		switch r.URL.Host + r.URL.Path {
		case modrinthAPI + "/v2/search":
			q := r.URL.Query()
			if q.Get("facets") != `[["project_type:resourcepack"],["versions:26.4"]]` || q.Get("query") != "green & blue" || q.Get("offset") != "12" {
				t.Fatal(q)
			}
			body = `{"total_hits":25,"hits":[{"project_type":"resourcepack","project_id":"abc123","title":"Green"},{"project_type":"mod","project_id":"javaMod"}]}`
		case modrinthAPI + "/v2/project/abc123/version":
			if r.URL.Query().Get("game_versions") != `["26.4"]` {
				t.Fatal(r.URL)
			}
			body = fmt.Sprintf(`[{"project_id":"abc123","version_type":"release","game_versions":["26.4"],"files":[{"primary":true,"filename":%q,"url":"https://%s/data/abc123/versions/v1/Green.zip","size":%d,"hashes":{"sha512":%q}}]}]`, filename, host, len(data), hash)
		case packCDN + "/data/abc123/versions/v1/Green.zip":
			transfers++
			body = data
		default:
			t.Fatal(r.URL)
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	ctx := t.Context()
	page, err := a.searchPacks(ctx, "green & blue", 12)
	must(t, err)
	if !page.More || len(page.Hits) != 1 || page.Hits[0].Title != "Green" {
		t.Fatal(page)
	}
	if _, err := a.installPack(ctx, "javaMod"); err == nil {
		t.Fatal("non-pack accepted")
	}
	for _, name := range []string{"../escape.zip", "java.jar", "pack.exe"} {
		filename = name
		if _, err := a.installPack(ctx, "abc123"); err == nil {
			t.Fatal(name)
		}
	}
	filename = "Green.zip"
	host = "invalid.example"
	if _, err := a.installPack(ctx, "abc123"); err == nil || transfers != 0 {
		t.Fatal("unchecked host")
	}
	host = packCDN
	data = strings.Repeat("x", archive.Len())
	if _, err := a.installPack(ctx, "abc123"); err == nil || file(a.path("resourcepacks", filename)) {
		t.Fatal("bad digest installed")
	}
	data = archive.String()
	got, err := a.run(ctx, Request{Action: "installPack", Name: "abc123"})
	must(t, err)
	if got != filename || read(t, a.path("resourcepacks", filename)) != data {
		t.Fatal(got)
	}
	if _, err := a.installPack(ctx, "abc123"); err == nil || transfers != 2 {
		t.Fatal("duplicate download")
	}
	items, err := a.items(Request{Kind: "resource"})
	must(t, err)
	if len(items) != 1 || items[0].Enabled || items[0].Problem != "" {
		t.Fatal(items)
	}
}

func TestTrayFollowsGame(t *testing.T) {
	a := fixture(t)
	resources(t, a.path(version))
	if a.config.MinimizeToTray {
		t.Fatal("must be opt in")
	}
	_, err := a.run(t.Context(), Request{Action: "tray", Enabled: true})
	must(t, err)
	must(t, a.init())
	if !a.config.MinimizeToTray {
		t.Fatal("tray preference lost")
	}
	var states []bool
	a.gameRunning = func(running bool) { states = append(states, running) }
	if a.play(Request{}) == nil || len(states) > 0 {
		t.Fatal("hidden when start failed")
	}
	exe, err := os.Executable()
	must(t, err)
	a.setupCmd = func(cmd *exec.Cmd) { cmd.Path = exe; cmd.Args = []string{exe, "-test.run=^$"} }
	must(t, a.play(Request{}))
	if !slices.Equal(states, []bool{true, false}) {
		t.Fatal(states)
	}
	a.config.MinimizeToTray = false
	states = nil
	must(t, a.play(Request{}))
	if len(states) > 0 {
		t.Fatal(states)
	}
}

func TestCancelledPicker(t *testing.T) {
	a := fixture(t)
	a.choose = func(string, bool) ([]string, error) { return nil, nil }
	for _, kind := range []string{"resource", "mod", "shader", "data"} {
		put(t, a.path("saves", "home", "level.dat"), "world")
		_, err := a.run(context.Background(), Request{Action: "import", Kind: kind, World: "home"})
		must(t, err)
		_, err = a.run(context.Background(), Request{Action: "state", Kind: kind})
		must(t, err)
	}
}

func TestDescriptionAndIconSafety(t *testing.T) {
	a := fixture(t)
	a.catalog.Hits = []packHit{{ID: "abc", Type: "resourcepack"}}
	old := httpClient
	defer func() { httpClient = old }()
	httpClient = &http.Client{Transport: fakeTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host != modrinthAPI || r.URL.Path != "/v2/project/abc" {
			t.Fatal(r.URL)
		}
		body := `{"project_type":"resourcepack","id":"abc","body":"# Title\n\nA **full** description\n\n<img src='https://cdn.modrinth.com/data/abc/a.png' onerror='attack()'><script>attack()</script><a href='javascript:attack()'>more</a><img src='https://evil.example'>" }`
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	if _, err := a.packDetails(t.Context(), "another"); err == nil {
		t.Fatal("unknown project")
	}
	body, err := a.packDetails(t.Context(), "abc")
	must(t, err)
	for _, bad := range []string{"evil", "<script", "attack", "onerror", "href"} {
		if strings.Contains(body, bad) {
			t.Fatal(body)
		}
	}
	for _, ok := range []string{"<h1>Title", "<strong>full", "https://cdn.modrinth.com/data/abc/a.png", "more"} {
		if !strings.Contains(body, ok) {
			t.Fatal(body)
		}
	}
	for _, raw := range []string{"javascript:alert(1)", "http://cdn.modrinth.com/data/x", "https://cdn.modrinth.com@evil.example/data/"} {
		if packImage(raw) {
			t.Fatal(raw)
		}
	}
}

func TestMicrophoneGrant(t *testing.T) {
	a := fixture(t)
	enable := Request{Action: "microphone", Enabled: true}
	if _, err := a.run(t.Context(), enable); err == nil || a.microphonePermission() != "0" {
		t.Fatal("granted without suite")
	}
	path := a.path("horizon-mods", "suite.hmod")
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	entry, err := z.Create("horizon-mod.toml")
	must(t, err)
	_, err = io.WriteString(entry, "id = \"rustcraft_suite\"\nname = \"Suite\"\n")
	must(t, err)
	must(t, z.Close())
	put(t, path, buf.String())
	put(t, a.path(mods), "mod.rustcraft_suite:true\n")
	_, err = a.run(t.Context(), enable)
	must(t, err)
	if a.microphonePermission() != "1" {
		t.Fatal("grant missing")
	}
	put(t, path, buf.String()+"changed")
	if a.microphonePermission() != "0" {
		t.Fatal("grant carried over to modified package")
	}
	restarted := &App{root: a.root}
	must(t, restarted.init())
	if !restarted.state(Request{}).MicrophoneStale {
		t.Fatal("stale microphone grant displayed as active")
	}
	_, err = restarted.run(t.Context(), enable)
	must(t, err)
	if restarted.state(Request{}).MicrophoneStale || restarted.microphonePermission() != "1" {
		t.Fatal("reapproval failed")
	}
}
