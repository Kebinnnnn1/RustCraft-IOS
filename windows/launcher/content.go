package main

import (
	"archive/zip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/pelletier/go-toml/v2"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

type Item struct {
	Name, Title, ID, Problem, Side string
	Enabled                        bool
}

var ids = regexp.MustCompile("^[a-z0-9_]{1,64}$")

const mods = "horizon-mods.txt"

func (a *App) location(r Request) (string, error) {
	var sub string
	switch r.Kind {
	case "mod":
		sub = "horizon-mods"
	case "resource":
		sub = "resourcepacks"
	case "shader":
		sub = "shaderpacks"
	case "data":
		if !simple(r.World) || !file(a.path("saves", r.World, "level.dat")) {
			return "", errors.New("Choose a world first")
		}
		sub = join("saves", r.World, "datapacks")
	case "world":
		sub = "saves"
	default:
		return "", errors.New("Unknown category")
	}
	p := a.root
	for _, part := range strings.Split(sub, string(os.PathSeparator)) {
		p = join(p, part)
		if err := regular(p); err != nil && !os.IsNotExist(err) {
			return "", err
		}
	}
	return p, nil
}
func regular(p string) error {
	info, e := os.Lstat(p)
	if e != nil {
		return e
	}
	if info.Mode()&os.ModeSymlink != 0 || (!info.Mode().IsRegular() && !info.IsDir()) {
		return errors.New("Links and special files are unsupported")
	}
	return nil
}
func inspect(p, kind string) (Item, error) {
	name := filepath.Base(p)
	it := Item{Name: name, Title: name, ID: name}
	if !simple(name) || strings.HasPrefix(name, ".") {
		return it, errors.New("Invalid name")
	}
	if err := regular(p); err != nil {
		return it, err
	}
	if kind == "world" {
		if !file(join(p, "level.dat")) {
			return it, errors.New("Select the folder containing level.dat")
		}
		return it, nil
	}
	var src fs.FS
	folder := dir(p)
	if folder {
		src = os.DirFS(p)
	} else {
		ext := strings.ToLower(filepath.Ext(name))
		if ext != ".zip" && !(ext == ".hmod" && kind == "mod") && !(ext == ".hshader" && kind == "shader") {
			return it, errors.New("Unsupported file type")
		}
		z, e := zip.OpenReader(p)
		if e != nil {
			return it, e
		}
		defer z.Close()
		for _, f := range z.File {
			if !fs.ValidPath(strings.TrimSuffix(f.Name, "/")) || strings.ContainsAny(f.Name, "\\:") || f.Mode()&os.ModeSymlink != 0 {
				return it, errors.New("Unsafe archive path")
			}
		}
		src = &z.Reader
	}
	exists := func(s string) bool { _, e := fs.Stat(src, s); return e == nil }
	switch kind {
	case "mod", "shader":
		manifest := "horizon-mod.toml"
		if kind == "shader" {
			manifest = "horizon-shaders.toml"
			if !exists(manifest) && exists("shaders") && (folder || strings.EqualFold(filepath.Ext(name), ".zip")) {
				return it, nil
			}
		}
		f, e := src.Open(manifest)
		if e != nil {
			return it, fmt.Errorf("Expected %s at the root", manifest)
		}
		defer f.Close()
		var meta struct {
			ID      string
			Name    string
			Version string
			Side    string
		}
		if toml.NewDecoder(io.LimitReader(f, 32<<20)).Decode(&meta) != nil || !ids.MatchString(meta.ID) {
			return it, errors.New("Invalid Horizon manifest")
		}
		it.ID = meta.ID
		it.Side = meta.Side
		it.Title = strings.TrimSpace(meta.Name + " " + meta.Version)
		if kind == "shader" {
			it.ID = "horizon:" + meta.ID
		}
	case "resource", "data":
		if !exists("pack.mcmeta") {
			return it, errors.New("Expected pack.mcmeta at the root")
		}
		it.ID = "file/" + name
	}
	return it, nil
}
func (a *App) items(r Request) ([]Item, error) {
	base, e := a.location(r)
	if e != nil {
		return nil, e
	}
	entries, e := os.ReadDir(base)
	if os.IsNotExist(e) {
		return nil, nil
	}
	if e != nil {
		return nil, e
	}
	var list []Item
	settings := map[string]string{"mod": mods, "resource": opts, "shader": graphics}
	var b []byte
	if s := settings[r.Kind]; s != "" {
		b, e = lines(a.path(s))
		if e != nil {
			return nil, e
		}
	}
	var packs []string
	if v := value(b, "resourcePacks"); v != nil {
		if e = json.Unmarshal([]byte(*v), &packs); e != nil {
			return nil, e
		}
	}
	for _, d := range entries {
		name := d.Name()
		if strings.HasPrefix(name, ".") || !simple(name) {
			continue
		}
		ext := strings.ToLower(filepath.Ext(name))
		if !d.IsDir() && ext != ".zip" && ext != ".hmod" && ext != ".hshader" {
			continue
		}
		item, err := inspect(join(base, name), r.Kind)
		if err != nil {
			item.Problem = err.Error()
		} else {
			switch r.Kind {
			case "mod":
				v := value(b, "mod."+item.ID)
				item.Enabled = v != nil && *v == "true"
			case "resource":
				item.Enabled = slices.Contains(packs, item.ID)
			case "shader":
				v := value(b, "pickedShaderPack")
				item.Enabled = v != nil && (*v == item.ID || *v == name)
			}
		}
		list = append(list, item)
	}
	return list, nil
}
func (a *App) toggle(it Item, r Request) error {
	switch r.Kind {
	case "mod":
		return patch(a.path(mods), changes{"mod." + it.ID: str(fmt.Sprint(r.Enabled))})
	case "resource":
		b, e := lines(a.path(opts))
		if e != nil {
			return e
		}
		packs := []string{"vanilla"}
		if v := value(b, "resourcePacks"); v != nil {
			if e = json.Unmarshal([]byte(*v), &packs); e != nil {
				return e
			}
		}
		packs = slices.DeleteFunc(packs, func(s string) bool { return s == it.ID })
		if r.Enabled {
			packs = append(packs, it.ID)
		}
		encoded, _ := json.Marshal(packs)
		return patch(a.path(opts), changes{"resourcePacks": str(string(encoded))})
	case "shader":
		id := ""
		if r.Enabled {
			id = it.ID
		}
		return patch(a.path(graphics), changes{"pickedShaderPack": str(id)})
	}
	return errors.New("Unsupported selection")
}

// Stage outside Horizon's scan directories. Reject links even in nested world
// folders, and never merge a failed import into an existing save.
func (a *App) copyInto(src, dest string) error {
	return a.copyWithContext(context.Background(), src, dest)
}

func (a *App) copyWithContext(ctx context.Context, src, dest string) error {
	if _, e := os.Lstat(dest); !os.IsNotExist(e) {
		return errors.New("Already exists. Archive the old copy first")
	}
	if err := os.MkdirAll(filepath.Dir(dest), 0755); err != nil {
		return err
	}
	tmp, err := os.MkdirTemp(a.private(), "import-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	path := join(tmp, "new")
	err = filepath.WalkDir(src, func(p string, d fs.DirEntry, e error) error {
		if e != nil {
			return e
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		if strings.EqualFold(p, a.root) || strings.EqualFold(p, a.private()) || strings.EqualFold(p, tmp) {
			return errors.New("Cannot import a containing folder")
		}
		if err := regular(p); err != nil {
			return err
		}
		rel, e := filepath.Rel(src, p)
		if e != nil {
			return e
		}
		out := join(path, rel)
		if d.IsDir() {
			return os.Mkdir(out, 0755)
		}
		in, e := os.Open(p)
		if e != nil {
			return e
		}
		defer in.Close()
		f, e := os.OpenFile(out, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0644)
		if e != nil {
			return e
		}
		_, e = io.Copy(f, in)
		closeErr := f.Close()
		if e != nil {
			return e
		}
		return closeErr
	})
	if err != nil {
		return err
	}
	return os.Rename(path, dest)
}
func (a *App) importOne(base, src string, r Request) error {
	return a.importWithContext(context.Background(), base, src, r)
}

func (a *App) importWithContext(ctx context.Context, base, src string, r Request) error {
	it, err := inspect(src, r.Kind)
	if err != nil {
		return err
	}
	name := it.Name
	if r.Kind == "mod" || r.Kind == "shader" {
		list, e := a.items(r)
		if e != nil {
			return e
		}
		for _, old := range list {
			if old.ID == it.ID {
				return errors.New("Already installed. Archive the old copy first")
			}
		}
		if !dir(src) {
			if r.Kind == "mod" {
				name = it.ID + ".hmod"
			} else if id, ok := strings.CutPrefix(it.ID, "horizon:"); ok {
				name = id + ".hshader"
			}
		}
	}
	if !simple(name) {
		return errors.New("Invalid package file name")
	}
	return a.copyWithContext(ctx, src, join(base, name))
}
func (a *App) manage(r Request) error {
	base, e := a.location(r)
	if e != nil {
		return e
	}
	if r.Action == "import" {
		paths, e := a.choose(r.Kind, r.Folder || r.Kind == "world")
		if e != nil {
			return e
		}
		var issues []error
		for i, src := range paths {
			a.progress("Importing "+filepath.Base(src), float64(i)/float64(len(paths)))
			if err := a.importOne(base, src, r); err != nil {
				issues = append(issues, fmt.Errorf("%s: %w", filepath.Base(src), err))
			}
		}
		return errors.Join(issues...)
	}
	if !simple(r.Name) || strings.HasPrefix(r.Name, ".") {
		return errors.New("Invalid selection")
	}
	p := join(base, r.Name)
	var item Item
	if r.Kind == "world" {
		if _, err := inspect(p, "world"); err != nil {
			return err
		}
	} else {
		// Switching a pack only needs its own manifest. Scanning every ZIP
		// here turned a burst of toggles into repeated full library scans.
		if r.Action == "toggle" {
			it, err := inspect(p, r.Kind)
			if err != nil {
				return err
			}
			return a.toggle(it, r)
		}
		list, e := a.items(r)
		if e != nil {
			return e
		}
		i := slices.IndexFunc(list, func(it Item) bool { return it.Name == r.Name })
		if i < 0 {
			return errors.New("Refresh the library and try again")
		}
		item = list[i]
	}
	if r.Action != "archive" && r.Action != "backup" {
		return errors.New("Invalid action")
	}
	bucket := a.private("archive", archiveName(), r.Kind)
	if r.Kind == "data" {
		bucket = join(bucket, r.World)
	}
	dest := join(bucket, r.Name)
	if r.Action == "backup" {
		return a.copyInto(p, dest)
	}
	if item.Enabled {
		r.Enabled = false
		if e = a.toggle(item, r); e != nil {
			return e
		}
	}
	if e = os.MkdirAll(bucket, 0755); e != nil {
		return e
	}
	return os.Rename(p, dest)
}
