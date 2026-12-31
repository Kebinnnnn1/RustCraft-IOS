package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"sync/atomic"
	"testing"
)

const abcHash = "a9993e364706816aba3e25717850c26c9cd0d89d"

func sampleRelease(t *testing.T) (release, []byte) {
	t.Helper()
	v := release{ID: version}
	v.Downloads.Client = artifact{URL: "https://" + dataHost + "/client.jar", SHA1: clientHash, Size: 10}
	for _, suffix := range []string{"common", "natives-windows", "natives-windows-arm64", "natives-linux"} {
		name := suffix + ".jar"
		l := library{Name: "test:lib:1:" + suffix}
		if suffix == "natives-linux" {
			must(t, json.Unmarshal([]byte(`{"rules":[{"action":"allow","os":{"name":"linux"}}]}`), &l))
		}
		l.Downloads.Artifact = artifact{Path: name, URL: "https://" + libraryHost + "/" + name, SHA1: abcHash, Size: 3}
		v.Libraries = append(v.Libraries, l)
	}
	index, err := json.Marshal(map[string]map[string]asset{"objects": {
		"minecraft/sounds.json":             {abcHash, 3},
		"minecraft/sounds/example.ogg":      {abcHash, 3},
		"minecraft/sounds/music/test.ogg":   {strings.Repeat("a", 40), 5},
		"minecraft/sounds/records/disc.ogg": {strings.Repeat("b", 40), 6},
		"minecraft/lang/fr_fr.json":         {strings.Repeat("c", 40), 4},
	}})
	must(t, err)
	return v, index
}

func TestWindowsDownloadPlan(t *testing.T) {
	v, index := sampleRelease(t)
	for arch, native := range map[string]string{"amd64": "natives-windows.jar", "arm64": "natives-windows-arm64.jar"} {
		p, err := makePlan(v, index, arch, true)
		must(t, err)
		want := map[string]bool{
			"versions/26.4/26.4.jar": true, "libraries/common.jar": true, "libraries/" + native: true,
			objectPath(abcHash): true, objectPath(strings.Repeat("c", 40)): true,
		}
		for _, f := range p.files {
			if !want[f.name] {
				t.Fatalf("%s: unexpected or duplicate %s", arch, f.name)
			}
			delete(want, f.name)
		}
		if len(want) > 0 || len(p.sounds) != 2 {
			t.Fatalf("%s: missing %v, sounds %v", arch, want, p.sounds)
		}
	}
}
func TestSkipSoundEffects(t *testing.T) {
	v, index := sampleRelease(t)
	for _, arch := range []string{"amd64", "arm64"} {
		p, err := makePlan(v, index, arch, false)
		must(t, err)
		if len(p.sounds) != 0 || len(p.files) != 4 {
			t.Fatalf("%s: unexpected silent plan: %+v", arch, p)
		}
		for _, f := range p.files {
			if f.host == objectHost && f.hash != strings.Repeat("c", 40) {
				t.Fatalf("unexpected asset %s", f.name)
			}
		}
	}

	a := fixture(t)
	stage := a.private("prepared")
	resources(t, stage)
	put(t, join(stage, ".piston"), version)
	if a.state(Request{}).SkipEffects {
		t.Fatal("sound effects should be selected by default")
	}
	put(t, join(stage, ".no-effects"), "")
	if !a.state(Request{}).SkipEffects {
		t.Fatal("repair did not remember the choice")
	}
}

func TestInvalidDownloadPlan(t *testing.T) {
	v, index := sampleRelease(t)
	for _, s := range []string{"../outside", "C:/outside", "/outside", "unsafe\\file", "bad//name"} {
		f := &v.Libraries[0].Downloads.Artifact
		f.Path = s
		f.URL = "https://" + libraryHost + "/" + s
		if _, err := makePlan(v, index, "amd64", true); err == nil {
			t.Fatalf("accepted %s", s)
		}
	}
	v, index = sampleRelease(t)
	for _, value := range []string{"minecraft/sounds/../../../outside", "C:/x", "../escape"} {
		data := strings.Replace(string(index), "minecraft/sounds/example.ogg", value, 1)
		if _, err := makePlan(v, []byte(data), "amd64", true); err == nil {
			t.Fatalf("accepted %s", value)
		}
	}
	v.Libraries[0].Downloads.Artifact.URL = "https://example.org/common.jar"
	if _, err := makePlan(v, index, "amd64", true); err == nil {
		t.Fatal("unexpected library origin")
	}
}
func TestVerifiedTransferAndRepair(t *testing.T) {
	a := fixture(t)
	a.config.Minecraft = a.path("user-installation")
	old := httpClient
	defer func() { httpClient = old }()
	var calls atomic.Int32
	httpClient = &http.Client{Transport: fakeTransport(func(r *http.Request) (*http.Response, error) {
		calls.Add(1)
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader("abc"))}, nil
	})}
	var files []job
	for i := range 15 {
		files = append(files, job{fmt.Sprintf("libraries/test/%d.jar", i), libraryHost, "https://" + libraryHost + "/test", abcHash, 3})
	}
	ctx := context.Background()
	var progress float64
	a.progress = func(_ string, n float64) { progress = n }
	must(t, a.transfer(ctx, files))
	if progress < .629999 || progress > .630001 || calls.Load() != 15 {
		t.Fatalf("progress %g, calls %d", progress, calls.Load())
	}
	path := a.private("minecraft", files[0].name)
	put(t, path, "bad")
	must(t, a.transfer(ctx, files))
	if calls.Load() != 16 || read(t, path) != "abc" {
		t.Fatal("failed to reuse valid files and replace the damaged one")
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if err := a.transfer(cancelled, files); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	for _, size := range []int64{2, 4} {
		if _, err := a.downloadFile(ctx, "test.jar", files[0].url, libraryHost, abcHash, size, true); err == nil || file(a.private("test.jar")) {
			t.Fatal("accepted an incorrect size")
		}
	}
	if _, err := os.Stat(clientJar(a.config.Minecraft)); !os.IsNotExist(err) {
		t.Fatal("modified local installation")
	}
}
func TestEffectStaging(t *testing.T) {
	a := fixture(t)
	v, index := sampleRelease(t)
	p, err := makePlan(v, index, "arm64", true)
	must(t, err)
	object := a.private("minecraft", objectPath(abcHash))
	put(t, object, "abc")
	stage := a.private("stage")
	must(t, a.installEffects(context.Background(), stage, p))
	if read(t, join(stage, "assets", "minecraft", "sounds", "example.ogg")) != "abc" {
		t.Fatal("missing effect")
	}
	put(t, object, "xyz")
	if err := a.installEffects(context.Background(), stage, p); err == nil {
		t.Fatal("changed object accepted")
	}
}
