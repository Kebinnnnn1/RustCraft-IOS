package main

import (
	"archive/zip"
	"bytes"
	"context"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
func fixture(t *testing.T) *App {
	t.Helper()
	a := &App{root: t.TempDir(), progress: func(string, float64) {}, setupCmd: func(*exec.Cmd) {}}
	must(t, a.init())
	return a
}
func put(t *testing.T, p, s string) {
	must(t, os.MkdirAll(filepath.Dir(p), 0755))
	must(t, os.WriteFile(p, []byte(s), 0644))
}
func read(t *testing.T, p string) string {
	b, e := os.ReadFile(p)
	must(t, e)
	return string(b)
}
func resources(t *testing.T, p string) {
	for _, n := range []string{"assets", "worldgen", "data"} {
		must(t, os.MkdirAll(join(p, n), 0755))
	}
	for _, n := range []string{"facts.json", "block-tags.json", "asset-index.json"} {
		put(t, join(p, n), "{}")
	}
	put(t, join(p, "horizon-resources.json"), "{\"minecraft\":\"26.4\",\"schema\":7,\"data_version\":5136}")
}
func TestFreshLaunchAndOlderResources(t *testing.T) {
	a := fixture(t)
	if a.state(Request{}).Ready || a.config.Enabled {
		t.Fatal("unexpected first run state")
	}
	resources(t, a.path(version))
	if a.resources() != a.path(version) {
		t.Fatal("legacy folder missed")
	}
	resources(t, a.private("prepared"))
	if a.resources() != a.private("prepared") {
		t.Fatal("new version missed")
	}
	put(t, a.private("prepared", "horizon-resources.json"), "{}")
	if a.resources() != a.path(version) {
		t.Fatal("invalid preferred")
	}
}
func TestSettingsReversible(t *testing.T) {
	a := fixture(t)
	put(t, a.path(opts), "maxFps:73\nlang:fr_fr\n")
	put(t, a.path(graphics), "dynamicResolution:false\npickedShaderPack:a.zip\n")
	must(t, a.init())
	if read(t, a.path(opts)) != "maxFps:73\nlang:fr_fr\n" || file(a.private("restore.json")) {
		t.Fatal("profile off wrote settings")
	}
	for k, p := range profiles {
		_, e := a.run(context.Background(), Request{Action: "profile", Enabled: true, Profile: k})
		must(t, e)
		must(t, a.apply())
		if value([]byte(read(t, a.path(opts))), "maxFps") == nil || p[0] < 60 {
			t.Fatal(k)
		}
		must(t, patch(a.path(opts), changes{"lang": str("de_de")}))
		must(t, a.init()) // interrupted session
		b := read(t, a.path(opts))
		if !strings.Contains(b, "lang:de_de") || !strings.Contains(b, "maxFps:73") || strings.Contains(b, "renderDistance:") {
			t.Fatal(b)
		}
		if !strings.Contains(read(t, a.path(graphics)), "pickedShaderPack:a.zip") {
			t.Fatal(k)
		}
	}
}
func TestLaunchAndFailure(t *testing.T) {
	a := fixture(t)
	resources(t, a.path(version))
	put(t, a.path("saves", "World Name", "level.dat"), "x")
	a.config.Enabled = true
	var args []string
	a.setupCmd = func(cmd *exec.Cmd) { args = cmd.Args }
	if a.play(Request{World: "World Name"}) == nil {
		t.Fatal("missing client")
	}
	if !slices.Equal(args[1:], []string{"--resources", a.path(version), "--game-dir", a.root, "--quickPlaySingleplayer", "World Name"}) {
		t.Fatal(args)
	}
	if file(a.path(opts)) || file(a.path(graphics)) {
		t.Fatal("failure left graphics overrides")
	}
	a.config.Enabled = false
	a.play(Request{Address: "localhost:25565"})
	if !slices.Contains(args, "--quickPlayMultiplayer") {
		t.Fatal(args)
	}
}
func TestServerRoundTrip(t *testing.T) {
	a := fixture(t)
	edit := func(r Request) { _, err := a.servers(&r); must(t, err) }
	edit(Request{Action: "add", Name: "Islands 🌊", Address: "localhost:25565"})
	list, e := a.servers(nil)
	must(t, e)
	if len(list) != 1 || list[0].Name != "Islands 🌊" {
		t.Fatal(list)
	}
	edit(Request{Action: "edit", Name: "World", Previous: list[0].Address, Address: "[::1]:25565"})
	list, e = a.servers(nil)
	must(t, e)
	if len(list) != 1 || list[0].Name != "World" {
		t.Fatal(list)
	}
	edit(Request{Action: "forget", Previous: list[0].Address})
	list, e = a.servers(nil)
	must(t, e)
	if len(list) != 0 {
		t.Fatal(list)
	}
}
func TestHiddenAndMalformed(t *testing.T) {
	hidden := serverTag(Server{"one", "host"}, []byte("\x01\x00\x06hidden\x01"))
	b := append([]byte("\x0a\x00\x00\x09\x00\x07servers\x0a\x00\x00\x00\x01"), hidden...)
	b = append(b, 0)
	list, out, err := parseServers(b, &Request{Action: "add", Name: "Other", Address: "test"})
	must(t, err)
	if len(list) != 0 || !bytes.Contains(out, hidden) {
		t.Fatal("hidden entry changed")
	}
	for i := 0; i < len(b); i++ {
		if _, _, e := parseServers(b[:i], nil); e == nil {
			t.Fatal("accepted truncated list")
		}
	}
	a := fixture(t)
	put(t, a.path("servers.dat"), "oops")
	_, err = a.servers(&Request{Action: "add", Name: "x", Address: "test"})
	if err == nil || read(t, a.path("servers.dat")) != "oops" {
		t.Fatal("overwrote corrupt list")
	}
}
func TestWorldsAndPacks(t *testing.T) {
	a := fixture(t)
	src := t.TempDir()
	put(t, join(src, "level.dat"), "original")
	name := filepath.Base(src)
	must(t, a.importOne(a.path("saves"), src, Request{Kind: "world"}))
	if !slices.Contains(a.state(Request{}).Worlds, name) {
		t.Fatal("world missing")
	}
	for _, test := range []struct{ kind, file, entry, body string }{
		{"mod", "example.hmod", "horizon-mod.toml", "id=\"example\"\nname=\"Example\"\nversion=\"1.0\""},
		{"shader", "Blue.zip", "shaders/sky.fsh", "shader"},
		{"shader", "Native.hshader", "horizon-shaders.toml", "id=\"day\"\nname=\"Day\"\nversion=\"2\""},
		{"resource", "Example.zip", "pack.mcmeta", "{}"},
		{"data", "Example.zip", "pack.mcmeta", "{}"},
	} {
		t.Run(test.file, func(t *testing.T) {
			path := join(t.TempDir(), test.file)
			b := new(bytes.Buffer)
			z := zip.NewWriter(b)
			f, e := z.Create(test.entry)
			must(t, e)
			_, e = io.WriteString(f, test.body)
			must(t, e)
			must(t, z.Close())
			put(t, path, b.String())
			a.choose = func(_ string, _ bool) ([]string, error) { return []string{path}, nil }
			r := Request{Action: "import", World: name, Kind: test.kind}
			must(t, a.manage(r))
			if a.manage(r) == nil {
				t.Fatal("overwrote duplicate")
			}
			list, e := a.items(r)
			must(t, e)
			if len(list) != 1 || list[0].Problem != "" {
				t.Fatal(list)
			}
			r.Name = list[0].Name
			if test.kind != "data" {
				r.Action = "toggle"
				r.Enabled = true
				must(t, a.manage(r))
				list, e = a.items(r)
				must(t, e)
				if !list[0].Enabled {
					t.Fatal(list)
				}
			}
			r.Action = "archive"
			must(t, a.manage(r))
			list, e = a.items(r)
			must(t, e)
			if len(list) != 0 {
				t.Fatal(list)
			}
		})
	}
	if !file(join(src, "level.dat")) {
		t.Fatal("original changed")
	}
	must(t, a.manage(Request{Kind: "world", Name: name, Action: "backup"}))
	if !file(a.path("saves", name, "level.dat")) {
		t.Fatal("backup moved save")
	}
}
func TestRejectOutside(t *testing.T) {
	a := fixture(t)
	for _, path := range []string{".", "..", "../there", "a/b", "a\\b", "d:other", ".. ", ""} {
		if _, e := a.location(Request{Kind: "data", World: path}); e == nil || simple(path) {
			t.Fatal(path)
		}
	}
}

type fakeTransport func(*http.Request) (*http.Response, error)

func (f fakeTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestPinnedDownloadAndUpdates(t *testing.T) {
	a := fixture(t)
	old := httpClient
	defer func() { httpClient = old }()
	body := "bad"
	calls := 0
	httpClient = &http.Client{Transport: fakeTransport(func(req *http.Request) (*http.Response, error) {
		calls++
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	ctx := context.Background()
	const hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
	get := func() error {
		_, e := a.download(ctx, "test.json", manifestURL, "piston-meta.mojang.com", hash, 128)
		return e
	}
	if get() == nil || file(a.private("test.json")) {
		t.Fatal("unverified download")
	}
	body = "abc"
	must(t, get())
	must(t, get())
	if calls != 2 {
		t.Fatal("cache miss")
	}
	body = `{"target_commitish":"` + revision + `","assets":[]}`
	if _, e := updates(ctx); e == nil {
		t.Fatal("accepted a release without the Windows executable")
	}
	body = `{"target_commitish":"` + revision + `","assets":[{"name":"RustCraft-x64.exe"},{"name":"RustCraft-arm64.exe"}]}`
	u, e := updates(ctx)
	must(t, e)
	if !u.Current {
		t.Fatal(u)
	}
	var opened string
	a.open = func(url string) error { opened = url; return nil }
	_, e = a.run(ctx, Request{Action: "download"})
	must(t, e)
	if opened != "https://github.com/"+repo+"/releases/latest" {
		t.Fatal(opened)
	}
	if _, e := fetch(ctx, "https://bad.example/test", "piston-meta.mojang.com"); e == nil {
		t.Fatal("unchecked host")
	}
}
func TestIncompleteSetupKeepsExistingResources(t *testing.T) {
	a := fixture(t)
	resources(t, a.path(version))
	if e := a.prepare(context.Background(), false, true); e == nil || !prepared(a.path(version)) {
		t.Fatal("lost existing files")
	}
}
