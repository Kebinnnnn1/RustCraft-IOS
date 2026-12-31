package main

import (
	"context"
	"crypto/sha256"
	"debug/pe"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// Set by the Windows build. Workflow run numbers are monotonically increasing.
var buildNumber = "0"

type Update struct {
	SHA, Date, Title, Tag string
	Current, Available    bool
	Size                  int64
	url, digest           string
}

type releaseAsset struct {
	Name, Digest string
	URL          string `json:"browser_download_url"`
	Size         int64
}
type githubRelease struct {
	SHA               string `json:"target_commitish"`
	Title             string `json:"name"`
	Date              string `json:"published_at"`
	Tag               string `json:"tag_name"`
	Draft, Prerelease bool
	Assets            []releaseAsset
}

func (r githubRelease) candidate(arch string) (Update, error) {
	name := map[string]string{"amd64": "RustCraft-x64.exe", "arm64": "RustCraft-arm64.exe"}[arch]
	n, err := strconv.ParseUint(strings.TrimPrefix(r.Tag, "windows-"), 10, 64)
	local, localErr := strconv.ParseUint(buildNumber, 10, 64)
	if name == "" || err != nil || localErr != nil || n == 0 || r.Tag != fmt.Sprintf("windows-%d", n) || r.Draft || r.Prerelease || !validHash(r.SHA) {
		return Update{}, errors.New("Invalid Windows release metadata")
	}
	expected := "https://github.com/" + repo + "/releases/download/" + r.Tag + "/" + name
	for _, asset := range r.Assets {
		if asset.Name != name {
			continue
		}
		digest, ok := strings.CutPrefix(asset.Digest, "sha256:")
		sum, err := hex.DecodeString(digest)
		if !ok || err != nil || len(sum) != sha256.Size || asset.URL != expected || asset.Size <= 0 || asset.Size > 512<<20 {
			return Update{}, errors.New("Missing or invalid Windows download verification details")
		}
		return Update{SHA: r.SHA, Date: strings.Split(r.Date, "T")[0], Title: r.Title, Tag: r.Tag,
			Current: revision == r.SHA, Available: revision != r.SHA && n > local, Size: asset.Size, url: expected, digest: strings.ToLower(digest)}, nil
	}
	return Update{}, errors.New("No compatible Windows release found")
}

func updates(ctx context.Context) (Update, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	body, err := fetch(ctx, "https://api.github.com/repos/"+repo+"/releases/latest", "api.github.com")
	if err != nil {
		return Update{}, err
	}
	defer body.Close()
	var release githubRelease
	if err := json.NewDecoder(io.LimitReader(body, 2<<20)).Decode(&release); err != nil {
		return Update{}, err
	}
	return release.candidate(runtime.GOARCH)
}

func releaseRedirect(req *http.Request, via []*http.Request) error {
	u := req.URL
	if len(via) > 2 || u.Scheme != "https" || u.Host != "release-assets.githubusercontent.com" || u.User != nil {
		return errors.New("Unexpected redirect from GitHub Releases")
	}
	return nil
}

func (a *App) downloadUpdate(ctx context.Context, u Update, path string) error {
	client := *httpClient
	client.Timeout = 15 * time.Minute
	client.CheckRedirect = releaseRedirect
	body, err := fetchWithClient(ctx, &client, u.url, "github.com")
	if err != nil {
		return err
	}
	defer body.Close()
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0700)
	if err != nil {
		return err
	}
	defer f.Close()
	h := sha256.New()
	dst := io.MultiWriter(f, h)
	src := io.LimitReader(body, u.Size+1)
	var total int64
	buf := make([]byte, 256<<10)
	for {
		n, readErr := src.Read(buf)
		if n > 0 {
			if _, err = dst.Write(buf[:n]); err != nil {
				return err
			}
			total += int64(n)
			a.progress(fmt.Sprintf("Downloading %s · %.1f / %.1f MB", u.Tag, float64(total)/1e6, float64(u.Size)/1e6), float64(total)/float64(u.Size))
		}
		if readErr == io.EOF {
			break
		}
		if readErr != nil {
			return readErr
		}
	}
	if total != u.Size || hex.EncodeToString(h.Sum(nil)) != u.digest {
		return errors.New("Release size or SHA-256 mismatch. Your launcher was left in place")
	}
	if err = f.Sync(); err != nil {
		return err
	}
	return f.Close()
}

func verifyMachine(path, arch string) error {
	binary, err := pe.Open(path)
	if err != nil {
		return err
	}
	defer binary.Close()
	machine := map[string]uint16{"amd64": pe.IMAGE_FILE_MACHINE_AMD64, "arm64": pe.IMAGE_FILE_MACHINE_ARM64}[arch]
	if machine == 0 || binary.Machine != machine || binary.Characteristics&pe.IMAGE_FILE_DLL != 0 {
		return errors.New("Incorrect Windows executable architecture")
	}
	return nil
}

// Keep both files on the same volume. Windows permits renaming an EXE
// in use, but won't allow its deletion until the old process has exited.
func replaceLauncher(current, next, previous string, restart func() error) error {
	if err := os.Rename(current, previous); err != nil {
		return err
	}
	err := os.Rename(next, current)
	if err == nil {
		err = restart()
		if err == nil {
			return nil
		}
	}
	if restore := os.Rename(previous, current); restore != nil {
		return fmt.Errorf("Update failed (%v). Restore the previous launcher from %s: %w", err, previous, restore)
	}
	return fmt.Errorf("Update failed. Restored the previous launcher: %w", err)
}

func (a *App) installUpdate(ctx context.Context, tag string) error {
	if a.restart == nil {
		return errors.New("Updates require a bundled Windows launcher")
	}
	// Resolve the asset again at confirmation. The WebView supplies no URL, hash or path.
	u, err := updates(ctx)
	if err != nil {
		return err
	}
	if !u.Available || u.Tag != tag {
		return errors.New("The release changed. Check for updates again")
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	dir, err := os.MkdirTemp(filepath.Dir(exe), ".rustcraft-update-")
	if err != nil {
		return fmt.Errorf("The launcher needs a writable folder: %w", err)
	}
	next := join(dir, "update.exe")
	previous := join(dir, "previous.exe")
	// Never recursively remove this directory: it may hold the only backup.
	defer os.Remove(dir)
	defer os.Remove(next)
	if err = a.downloadUpdate(ctx, u, next); err != nil {
		return err
	}
	a.progress("Verifying Windows build and bundled game files", -1)
	if err = verifyMachine(next, runtime.GOARCH); err != nil {
		return err
	}
	check, stop := context.WithTimeout(ctx, 3*time.Minute)
	defer stop()
	cmd := exec.CommandContext(check, next, "--verify-bundle")
	cmd.Dir = dir
	if err = cmd.Run(); err != nil {
		return fmt.Errorf("The downloaded bundle failed verification: %w", err)
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	a.progress("Restarting RustCraft", 1)
	return replaceLauncher(exe, next, previous, func() error { return a.restart(exe, filepath.Base(dir)) })
}
