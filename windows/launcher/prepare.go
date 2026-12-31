package main

import (
	"bufio"
	"context"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

const manifestHash = "75b80faa89ef27c85ce7516cfadfd6d5b2c66c0bf06f5194307ec390090ebb0c"
const manifestURL = "https://piston-meta.mojang.com/v1/packages/f28593f100192e4ff35c66734d29aad86fc7afd8/26.4.json"
const indexHash = "9bdf82a289ca963817d7391d7f5cfb55500f542a3eb839670313c86815c8ab1a"
const serverHash = "61082a6d523bb729ae1e775a0c3c74bdee576c27"
const clientHash = "4c2bf9e253762186ec9d85a4583ace96caa2a82e"

var httpClient = &http.Client{Timeout: 4 * time.Minute, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

func fetch(ctx context.Context, address, host string) (io.ReadCloser, error) {
	return fetchWithClient(ctx, httpClient, address, host)
}
func fetchWithClient(ctx context.Context, client *http.Client, address, host string) (io.ReadCloser, error) {
	u, err := url.Parse(address)
	if err != nil || u.Scheme != "https" || u.Host != host || u.User != nil {
		return nil, errors.New("Unexpected download origin")
	}
	req, err := http.NewRequestWithContext(ctx, "GET", address, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", repo+"/desktop (https://github.com/"+repo+")")
	res, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	if res.StatusCode != 200 {
		res.Body.Close()
		return nil, fmt.Errorf("%s returned %s", host, res.Status)
	}
	return res.Body, nil
}
func digest(expected string) hash.Hash {
	if len(expected) == 40 {
		return sha1.New()
	} // Mojang's artifact identifier
	if len(expected) == 128 {
		return sha512.New()
	}
	return sha256.New()
}
func verified(p, expected string) bool {
	f, e := os.Open(p)
	if e != nil {
		return false
	}
	defer f.Close()
	h := digest(expected)
	_, e = io.Copy(h, f)
	return e == nil && hex.EncodeToString(h.Sum(nil)) == expected
}
func (a *App) download(ctx context.Context, name, address, host, expected string, limit int64) (string, error) {
	return a.downloadFile(ctx, name, address, host, expected, limit, false)
}
func (a *App) downloadFile(ctx context.Context, name, address, host, expected string, limit int64, exact bool) (string, error) {
	if err := ctx.Err(); err != nil {
		return "", err
	}
	p := a.private(name)
	if err := os.MkdirAll(filepath.Dir(p), 0755); err != nil {
		return "", err
	}
	if info, err := os.Stat(p); err == nil && info.Mode().IsRegular() && info.Size() <= limit && (!exact || info.Size() == limit) && verified(p, expected) {
		return p, nil
	}
	in, err := fetch(ctx, address, host)
	if err != nil {
		return "", err
	}
	defer in.Close()
	tmp, err := os.CreateTemp(a.private(), "download-*")
	if err != nil {
		return "", err
	}
	defer os.Remove(tmp.Name())
	h := digest(expected)
	n, err := io.Copy(io.MultiWriter(tmp, h), io.LimitReader(in, limit+1))
	closeErr := tmp.Close()
	if err != nil {
		return "", err
	}
	if closeErr != nil {
		return "", closeErr
	}
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	if n > limit || exact && n != limit || hex.EncodeToString(h.Sum(nil)) != expected {
		return "", fmt.Errorf("Verification failed for %s", name)
	}
	return p, os.Rename(tmp.Name(), p)
}
func clientJar(m string) string { return join(m, "versions", version, version+".jar") }
func (a *App) prepare(ctx context.Context, managed, effects bool) error {
	root := a.program("SetupFiles")
	program := a.program("horizon-prepare.exe")
	if !file(program) || !file(join(root, "research-lock.json")) || !file(a.program(oraclePath)) {
		return errors.New("Setup files are missing. Close RustCraft and reopen the full Windows executable to repair them")
	}
	m := a.config.Minecraft
	if managed {
		m = a.private("minecraft")
	} else {
		a.progress("Checking your Java Edition installation", .02)
		if !verified(clientJar(m), clientHash) {
			return errors.New("Play unmodified Java Edition 26.4 once in the official launcher, then choose its .minecraft folder")
		}
	}
	a.progress("Verifying the Piston release", .06)
	manifest, e := a.download(ctx, "26.4.json", manifestURL, "piston-meta.mojang.com", manifestHash, 4<<20)
	if e != nil {
		manifest = join(m, "versions", version, version+".json")
		if !verified(manifest, manifestHash) {
			return fmt.Errorf("Piston version: %w", e)
		}
	}
	b, e := os.ReadFile(manifest)
	if e != nil {
		return e
	}
	var v release
	if json.Unmarshal(b, &v) != nil || v.ID != version || !simple(v.AssetIndex.ID) || v.Downloads.Server.SHA1 != serverHash {
		return errors.New("Unexpected Piston release")
	}
	a.progress("Checking the asset index", .10)
	index := join(m, "assets", "indexes", v.AssetIndex.ID+".json")
	if managed || !file(index) {
		index, e = a.download(ctx, "asset-index.json", v.AssetIndex.URL, "piston-meta.mojang.com", indexHash, 8<<20)
		if e != nil {
			return fmt.Errorf("Piston asset index: %w", e)
		}
	} else if !verified(index, indexHash) {
		return errors.New("The installed asset index differs from Horizon 26.4. Launch that version once and let the official launcher finish downloading")
	}
	a.progress("Getting the verified server file from Piston", .14)
	server := a.path("server.jar")
	if !verified(server, serverHash) {
		server, e = a.download(ctx, "server.jar", v.Downloads.Server.URL, "piston-data.mojang.com", serverHash, 256<<20)
		if e != nil {
			return fmt.Errorf("Piston server: %w", e)
		}
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	stage, e := os.MkdirTemp(a.private(), "prepare-")
	if e != nil {
		return e
	}
	defer os.RemoveAll(stage)
	// Horizon uses this verified cached index when the installation has only
	// the objects. Leave the official launcher's own assets folder untouched.
	indexData, e := os.ReadFile(index)
	if e != nil {
		return e
	}
	if e = write(join(stage, "asset-index.json"), indexData); e != nil {
		return e
	}
	start, end := .20, .98
	var downloads plan
	args := []string{"--root", root, "--output", stage, "--prepare", "--minecraft-dir", m, "--version-json", manifest, "--server-jar", server, "--progress", "json"}
	if managed {
		downloads, e = a.installGame(ctx, v, indexData, effects)
		if e != nil {
			return e
		}
		for path, data := range map[string][]byte{
			join(m, "versions", version, version+".json"):         b,
			join(m, "assets", "indexes", v.AssetIndex.ID+".json"): indexData,
		} {
			if e = os.MkdirAll(filepath.Dir(path), 0755); e != nil {
				return e
			}
			if e = write(path, data); e != nil {
				return e
			}
		}
		args = append(args, "--client-jar", clientJar(m), "--assets-dir", join(m, "assets"), "--libraries-dir", join(m, "libraries"))
		start, end = .63, .94
	} else {
		args = append(args, "--complete")
	}
	a.progress("Preparing resources with JDK 25", start)
	cmd := a.prepareCommand(ctx, program, args...)
	log, e := os.Create(a.private("prepare.log"))
	if e != nil {
		return e
	}
	defer log.Close()
	cmd.Stderr = log
	stdout, e := cmd.StdoutPipe()
	if e != nil {
		return e
	}
	if e = cmd.Start(); e != nil {
		return e
	}
	scan := bufio.NewScanner(io.TeeReader(stdout, log))
	scan.Buffer(nil, 2<<20)
	message := "Building resources"
	fraction := 0.0
	reason := "Check JDK 25 and .rustcraft/prepare.log"
	for scan.Scan() {
		var line struct {
			Message, Error string
			Fraction       *float64
		}
		if json.Unmarshal(scan.Bytes(), &line) != nil {
			continue
		}
		if line.Message != "" {
			message = line.Message
		}
		if line.Error != "" {
			reason = line.Error
		}
		if line.Fraction != nil {
			fraction = *line.Fraction
		}
		a.progress(message, start+(end-start)*fraction)
	}
	if scan.Err() != nil {
		stdout.Close()
	}
	err := cmd.Wait()
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		return fmt.Errorf("Preparation failed. %s", reason)
	}
	if scan.Err() != nil {
		return scan.Err()
	}
	if managed {
		if effects {
			e = a.installEffects(ctx, stage, downloads)
		} else {
			e = write(join(stage, ".no-effects"), nil)
		}
		if e != nil {
			return e
		}
		a.progress("Checking Horizon resources", .98)
		check := exec.CommandContext(ctx, program, "--check", "--root", root, "--output", stage)
		check.Dir = a.root
		a.setupCmd(check)
		if out, err := check.CombinedOutput(); err != nil {
			log.Write(out)
			return fmt.Errorf("Horizon verification failed (%w). See .rustcraft/prepare.log", err)
		}
		if e = write(join(stage, ".piston"), []byte(version)); e != nil {
			return e
		}
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if !prepared(stage) {
		return errors.New("Prepared files are incomplete. Your previous resources are unchanged")
	}
	dest := a.private("prepared")
	previous := a.private("previous")
	if dir(dest) {
		if e = os.RemoveAll(previous); e != nil {
			return e
		}
		if e = os.Rename(dest, previous); e != nil {
			return e
		}
	}
	if e = os.Rename(stage, dest); e != nil {
		if dir(previous) {
			return errors.Join(e, os.Rename(previous, dest))
		}
		return e
	}
	a.progress("Ready to play", 1)
	return nil
}

type Update struct {
	SHA, Date, Title string
	Current          bool
}

func updates(ctx context.Context) (Update, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	body, e := fetch(ctx, "https://api.github.com/repos/"+repo+"/releases/latest", "api.github.com")
	if e != nil {
		return Update{}, e
	}
	defer body.Close()
	var release struct {
		SHA    string `json:"target_commitish"`
		Title  string `json:"name"`
		Date   string `json:"published_at"`
		Assets []struct{ Name string }
	}
	if err := json.NewDecoder(io.LimitReader(body, 2<<20)).Decode(&release); err != nil {
		return Update{}, err
	}
	name := "RustCraft-x64.exe"
	if runtime.GOARCH == "arm64" {
		name = "RustCraft-arm64.exe"
	}
	for _, asset := range release.Assets {
		if asset.Name == name && validHash(release.SHA) {
			return Update{release.SHA, strings.Split(release.Date, "T")[0], release.Title, revision == release.SHA}, nil
		}
	}
	return Update{}, errors.New("No compatible Windows release found")
}
