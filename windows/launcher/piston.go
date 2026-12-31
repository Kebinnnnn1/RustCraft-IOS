package main

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	dataHost    = "piston-data.mojang.com"
	libraryHost = "libraries.minecraft.net"
	objectHost  = "resources.download.minecraft.net"
)

type artifact struct {
	Path, URL, SHA1 string
	Size            int64
}
type library struct {
	Name      string
	Downloads struct{ Artifact artifact }
	Rules     []struct {
		Action string
		OS     struct{ Name string }
	}
}
type release struct {
	ID         string
	AssetIndex struct{ ID, URL string }
	Downloads  struct{ Client, Server artifact }
	Libraries  []library
}
type asset struct {
	Hash string
	Size int64
}
type job struct {
	name, host, url, hash string
	size                  int64
}
type plan struct {
	files  []job
	sounds map[string]asset
}

func validHash(h string) bool {
	_, err := hex.DecodeString(h)
	return err == nil && len(h) == 40 && strings.ToLower(h) == h
}
func relative(s string) bool {
	return fs.ValidPath(s) && s != "." && !strings.ContainsAny(s, ":\\") && filepath.IsLocal(s)
}
func objectPath(hash string) string {
	return "assets/objects/" + hash[:2] + "/" + hash
}

// Pinned 26.4 has OS-only rules. When it offers both Windows classifiers,
// match the architecture selection used by horizon-prepare.
func (l library) windows(arch string, names map[string]bool) bool {
	allowed := len(l.Rules) == 0
	for _, rule := range l.Rules {
		if rule.OS.Name == "" || rule.OS.Name == "windows" {
			allowed = rule.Action == "allow"
		}
	}
	if !allowed {
		return false
	}
	if strings.HasSuffix(l.Name, ":natives-windows-arm64") {
		return arch == "arm64"
	}
	return !(arch == "arm64" && strings.HasSuffix(l.Name, ":natives-windows") && names[l.Name+"-arm64"])
}

// Only called with the verified release and index. The network never supplies
// destination roots. Use Mojang's content addresses and deduplicate objects.
func makePlan(v release, index []byte, arch string, effects bool) (plan, error) {
	var p plan
	client := v.Downloads.Client
	if v.ID != version || client.SHA1 != clientHash || len(v.Libraries) == 0 {
		return p, errors.New("Unsupported client release")
	}
	p.files = []job{{"versions/" + version + "/" + version + ".jar", dataHost, client.URL, clientHash, client.Size}}
	names := map[string]bool{}
	for _, lib := range v.Libraries {
		names[lib.Name] = true
	}
	for _, lib := range v.Libraries {
		if !lib.windows(arch, names) {
			continue
		}
		f := lib.Downloads.Artifact
		if !relative(f.Path) || f.URL != "https://"+libraryHost+"/"+f.Path {
			return p, fmt.Errorf("Unexpected library path for %s", lib.Name)
		}
		p.files = append(p.files, job{"libraries/" + f.Path, libraryHost, f.URL, f.SHA1, f.Size})
	}
	var doc struct{ Objects map[string]asset }
	if err := json.Unmarshal(index, &doc); err != nil {
		return p, err
	}
	if _, ok := doc.Objects["minecraft/sounds.json"]; !ok {
		return p, errors.New("Missing sound index")
	}
	p.sounds = map[string]asset{}
	seen := map[string]bool{}
	for name, o := range doc.Objects {
		if !relative(name) || !validHash(o.Hash) {
			return p, errors.New("Invalid asset metadata")
		}
		// Music is available only from the player's own local installation.
		if strings.HasPrefix(name, "minecraft/sounds/music/") || strings.HasPrefix(name, "minecraft/sounds/records/") {
			continue
		}
		if name == "minecraft/sounds.json" || strings.HasPrefix(name, "minecraft/sounds/") {
			if !effects {
				continue
			}
			p.sounds[name] = o
		} else if name != "pack.mcmeta" && !strings.HasPrefix(name, "minecraft/") {
			continue
		}
		if seen[o.Hash] {
			continue
		}
		seen[o.Hash] = true
		url := "https://" + objectHost + "/" + o.Hash[:2] + "/" + o.Hash
		p.files = append(p.files, job{objectPath(o.Hash), objectHost, url, o.Hash, o.Size})
	}
	paths := map[string]bool{}
	for _, j := range p.files {
		key := strings.ToLower(j.name)
		if paths[key] || !validHash(j.hash) || j.size <= 0 || j.size > 256<<20 {
			return p, fmt.Errorf("Invalid download metadata for %s", j.name)
		}
		paths[key] = true
	}
	sort.Slice(p.files, func(i, j int) bool { return p.files[i].size > p.files[j].size })
	return p, nil
}

func (a *App) getFile(ctx context.Context, j job) error {
	name := join("minecraft", j.name)
	for attempt := 0; attempt < 3; attempt++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		_, err := a.downloadFile(ctx, name, j.url, j.host, j.hash, j.size, true)
		if err == nil {
			return nil
		}
		if attempt == 2 {
			return fmt.Errorf("Downloading %s: %w. Retry to reuse verified files", j.name, err)
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(time.Duration(attempt+1) * 400 * time.Millisecond):
		}
	}
	return nil
}
func (a *App) transfer(ctx context.Context, files []job) error {
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	var wg sync.WaitGroup
	var mu sync.Mutex
	var total, done int64
	var count int
	var last time.Time
	for _, f := range files {
		total += f.size
	}
	if total == 0 {
		return errors.New("Empty download plan")
	}
	queue := make(chan job)
	for range 6 {
		wg.Go(func() {
			for j := range queue {
				if err := a.getFile(ctx, j); err != nil {
					cancel(err)
					return
				}
				mu.Lock()
				count++
				done += j.size
				if count == len(files) || time.Since(last) >= 120*time.Millisecond {
					last = time.Now()
					a.progress(fmt.Sprintf("Verified %d of %d files · %.1f / %.1f MB", count, len(files), float64(done)/1e6, float64(total)/1e6), .15+.48*float64(done)/float64(total))
				}
				mu.Unlock()
			}
		})
	}
send:
	for _, j := range files {
		select {
		case <-ctx.Done():
			break send
		case queue <- j:
		}
	}
	close(queue)
	wg.Wait()
	return context.Cause(ctx)
}
func (a *App) installGame(ctx context.Context, v release, index []byte, effects bool) (plan, error) {
	p, err := makePlan(v, index, runtime.GOARCH, effects)
	if err != nil {
		return p, err
	}
	a.progress("Checking the download cache", .15)
	if err = a.transfer(ctx, p.files); err != nil {
		return p, err
	}
	return p, nil
}

// Horizon's --complete option requires even the separately installed music.
// For managed downloads copy the verified effects into the staging area
// and use horizon-prepare --check before promoting the new resource tree.
func (a *App) installEffects(ctx context.Context, stage string, p plan) error {
	n := 0
	for name, obj := range p.sounds {
		if err := ctx.Err(); err != nil {
			return err
		}
		if n%200 == 0 {
			a.progress("Installing sound effects", .94+.04*float64(n)/float64(len(p.sounds)))
		}
		src := a.private("minecraft", objectPath(obj.Hash))
		dst := join(stage, "assets", name)
		if err := os.MkdirAll(filepath.Dir(dst), 0755); err != nil {
			return err
		}
		b, err := os.ReadFile(src)
		if err != nil {
			return err
		}
		if int64(len(b)) != obj.Size || fmt.Sprintf("%x", sha1.Sum(b)) != obj.Hash {
			return fmt.Errorf("Asset changed during preparation: %s", name)
		}
		if err = os.WriteFile(dst, b, 0644); err != nil {
			return err
		}
		n++
	}
	return nil
}
