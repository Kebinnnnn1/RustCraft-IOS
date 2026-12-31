package main

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

// Microsoft Build of OpenJDK. Update the direct URLs, sizes and published
// SHA-256 values together from https://learn.microsoft.com/java/openjdk/download.
const jdkVersion = "25.0.5.1"
const jdkHost = "download.visualstudio.microsoft.com"
const jdkBase = "https://" + jdkHost + "/download/pr/b06e42d9-c16f-439b-b399-bd37144ef051/"

type jdkPackage struct {
	url, sha, arch string
	size           int64
}

var jdks = map[string]jdkPackage{
	"amd64": {
		jdkBase + "cea72822a5cf5535da447377d52f9da7/microsoft-jdk-25.0.5.1-windows-x64.zip",
		"0c5f4cbd780990d48727d7b65a7be042936548938b286587748f1c71415cf8ee", "x86_64", 221478876,
	},
	"arm64": {
		jdkBase + "26dca4ea7402509840edf0f7b4233963/microsoft-jdk-25.0.5.1-windows-aarch64.zip",
		"7d1489ade6ba540211efe5a288c73e8315584d5023da1d2a341428ad15640c9c", "aarch64", 216477474,
	},
}

func (a *App) jdkDir() string {
	return a.private("jdk-" + jdkVersion + "-" + runtime.GOARCH)
}

// Inspect metadata without executing programs from PATH on launcher startup.
// Horizon does its own Java version probes at preparation time.
func hasJDK(home, arch string) bool {
	if !filepath.IsAbs(home) || !file(join(home, "bin", "javac.exe")) || !file(join(home, "bin", "java.exe")) {
		return false
	}
	data, err := os.ReadFile(join(home, "release"))
	if err != nil {
		return false
	}
	var version, cpu string
	for line := range strings.Lines(string(data)) {
		k, v, _ := strings.Cut(strings.TrimSpace(line), "=")
		switch k {
		case "JAVA_VERSION":
			version = strings.Trim(v, "\"")
		case "OS_ARCH":
			cpu = strings.Trim(v, "\"")
		}
	}
	if arch != "" {
		return cpu == arch && version == jdkVersion
	}
	return version == "25" || strings.HasPrefix(version, "25.")
}

func (a *App) privateJDK() bool {
	return hasJDK(a.jdkDir(), jdks[runtime.GOARCH].arch)
}

// Horizon probes JAVA_HOME before PATH. Limit the override to this child.
func (a *App) prepareCommand(ctx context.Context, program string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, program, args...)
	cmd.Dir = a.root
	if a.privateJDK() {
		cmd.Env = append(cmd.Environ(), "JAVA_HOME="+a.jdkDir())
	}
	a.setupCmd(cmd)
	return cmd
}

func systemJDK() bool {
	if hasJDK(os.Getenv("JAVA_HOME"), "") {
		return true
	}
	for _, bin := range filepath.SplitList(os.Getenv("PATH")) {
		if strings.EqualFold(filepath.Base(bin), "bin") && hasJDK(filepath.Dir(bin), "") {
			return true
		}
	}
	return false
}

func (a *App) installJDK(ctx context.Context, pkg jdkPackage) error {
	if pkg.size == 0 {
		return errors.New("No JDK 25 download for this architecture")
	}
	work, err := os.MkdirTemp(a.private(), "java-setup-")
	if err != nil {
		return err
	}
	cleanup := true
	defer func() {
		if cleanup {
			os.RemoveAll(work)
		}
	}()
	a.progress("Connecting to Microsoft for OpenJDK 25", 0)
	client := *httpClient
	client.Timeout = 30 * time.Minute
	body, err := fetchWithClient(ctx, &client, pkg.url, jdkHost)
	if err != nil {
		return err
	}
	defer body.Close()
	f, err := os.Create(join(work, "jdk.zip"))
	if err != nil {
		return err
	}
	defer f.Close()
	h := sha256.New()
	w := &jdkProgress{app: a, total: pkg.size}
	n, err := io.Copy(io.MultiWriter(f, h, w), io.LimitReader(body, pkg.size+1))
	if err != nil {
		return err
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if n != pkg.size || fmt.Sprintf("%x", h.Sum(nil)) != pkg.sha {
		return errors.New("JDK 25 download failed verification. Retry the download")
	}
	a.progress("Installing verified OpenJDK 25", .90)
	z, err := zip.NewReader(f, n)
	if err != nil {
		return err
	}
	stage := join(work, "new")
	if err := unpackJDK(ctx, z, stage); err != nil {
		return err
	}
	if !hasJDK(stage, pkg.arch) {
		return errors.New("The downloaded JDK is incomplete or incompatible")
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	dest := a.jdkDir()
	old := join(work, "old")
	if dir(dest) {
		if err := os.Rename(dest, old); err != nil {
			return err
		}
	}
	if err := os.Rename(stage, dest); err != nil {
		if dir(old) {
			if restore := os.Rename(old, dest); restore != nil {
				cleanup = false
				return fmt.Errorf("JDK installation failed (%w). Previous JDK retained at %s", errors.Join(err, restore), old)
			}
		}
		return err
	}
	a.progress("JDK 25 is ready", 1)
	return nil
}

type jdkProgress struct {
	app         *App
	done, total int64
	last        time.Time
}

func (w *jdkProgress) Write(p []byte) (int, error) {
	w.done += int64(len(p))
	if time.Since(w.last) >= 150*time.Millisecond || w.done == w.total {
		w.last = time.Now()
		w.app.progress(fmt.Sprintf("Downloading OpenJDK 25 · %.1f / %.1f MB", float64(w.done)/1e6, float64(w.total)/1e6), .90*float64(w.done)/float64(w.total))
	}
	return len(p), nil
}

func unpackJDK(ctx context.Context, z *zip.Reader, stage string) error {
	// Only the verified ZIP is opened. Strip its single top-level directory.
	var root string
	remaining := uint64(512 << 20)
	for _, item := range z.File {
		if err := ctx.Err(); err != nil {
			return err
		}
		name := strings.TrimSuffix(item.Name, "/")
		top, rel, _ := strings.Cut(name, "/")
		if root == "" {
			root = top
		}
		if !relative(name) || top != root {
			return errors.New("Invalid JDK archive path")
		}
		if item.FileInfo().IsDir() {
			continue
		}
		if !relative(rel) || !item.Mode().IsRegular() || item.UncompressedSize64 > remaining {
			return errors.New("Invalid JDK archive entry")
		}
		remaining -= item.UncompressedSize64
		path := join(stage, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			return err
		}
		in, err := item.Open()
		if err != nil {
			return err
		}
		out, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			in.Close()
			return err
		}
		_, err = io.Copy(out, in)
		if err = errors.Join(err, out.Close(), in.Close()); err != nil {
			return err
		}
	}
	return nil
}
