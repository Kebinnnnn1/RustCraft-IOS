package main

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
)

func windowsReleaseFixture() githubRelease {
	r := githubRelease{Tag: "windows-9", SHA: revision}
	for _, name := range []string{"RustCraft-x64.exe", "RustCraft-arm64.exe"} {
		r.Assets = append(r.Assets, releaseAsset{Name: name, URL: "https://github.com/" + repo + "/releases/download/" + r.Tag + "/" + name, Size: 3, Digest: fmt.Sprintf("sha256:%x", sha256.Sum256([]byte("abc")))})
	}
	return r
}
func TestReleaseSelection(t *testing.T) {
	r := windowsReleaseFixture()
	r.SHA = strings.Repeat("a", 40)
	for arch, i := range map[string]int{"amd64": 0, "arm64": 1} {
		u, err := r.candidate(arch)
		must(t, err)
		if !u.Available || u.Current || u.url != r.Assets[i].URL {
			t.Fatal(u)
		}
	}
	old := buildNumber
	defer func() { buildNumber = old }()
	buildNumber = "10"
	if u, err := r.candidate("arm64"); err != nil || u.Available {
		t.Fatal("downgrade", err)
	}
	for _, change := range []func(*githubRelease){
		func(r *githubRelease) { r.Draft = true }, func(r *githubRelease) { r.Prerelease = true }, func(r *githubRelease) { r.Tag = "../windows-9" },
		func(r *githubRelease) { r.Assets[0].Digest = "sha256:bad" }, func(r *githubRelease) { r.Assets[0].Size = 0 }, func(r *githubRelease) { r.Assets[0].URL = "https://evil.example/x.exe" },
	} {
		r := windowsReleaseFixture()
		change(&r)
		if _, err := r.candidate("amd64"); err == nil {
			t.Fatal("accepted invalid metadata", r)
		}
	}
}
func TestUpdateTransfer(t *testing.T) {
	a := fixture(t)
	old := httpClient
	defer func() { httpClient = old }()
	u, err := windowsReleaseFixture().candidate("amd64")
	must(t, err)
	for _, data := range []string{"abc", "ab", "abcd", "bad"} {
		httpClient = &http.Client{Transport: fakeTransport(func(req *http.Request) (*http.Response, error) {
			if req.URL.String() != u.url {
				t.Fatal(req.URL)
			}
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(data))}, nil
		})}
		path := join(t.TempDir(), "next.exe")
		err := a.downloadUpdate(t.Context(), u, path)
		if (err == nil) != (data == "abc") {
			t.Fatal(data, err)
		}
		if verifyMachine(path, "amd64") == nil {
			t.Fatal("accepted non-PE")
		}
	}
	for _, raw := range []string{"https://release-assets.githubusercontent.com/x", "https://example.org/", "http://release-assets.githubusercontent.com/"} {
		u, _ := url.Parse(raw)
		if (releaseRedirect(&http.Request{URL: u}, nil) == nil) != (raw == "https://release-assets.githubusercontent.com/x") {
			t.Fatal(raw)
		}
	}
}
func TestReplaceLauncher(t *testing.T) {
	for _, scenario := range []string{"missing", "failed", "success"} {
		dir := t.TempDir()
		exe, next, backup := join(dir, "launcher.exe"), join(dir, "next.exe"), join(dir, "previous.exe")
		put(t, exe, "old")
		if scenario != "missing" {
			put(t, next, "new")
		}
		err := replaceLauncher(exe, next, backup, func() error {
			if read(t, exe) != "new" || read(t, backup) != "old" {
				t.Fatal("invalid swap")
			}
			if scenario == "failed" {
				return errors.New("restart failed")
			}
			return nil
		})
		if scenario == "success" {
			if err != nil || read(t, exe) != "new" {
				t.Fatal(err)
			}
		} else if err == nil || read(t, exe) != "old" || file(backup) {
			t.Fatal("rollback", scenario, err)
		}
	}
}
func releaseJSON(t *testing.T) string {
	b, err := json.Marshal(windowsReleaseFixture())
	must(t, err)
	return string(b)
}
