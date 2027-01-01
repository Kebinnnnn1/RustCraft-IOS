package main

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const modrinthAPI = "api.modrinth.com"
const packCDN = "cdn.modrinth.com"
const pageSize = 12

var projectID = regexp.MustCompile("^[a-zA-Z0-9]{1,32}$")

type packHit struct {
	Icon                       string `json:"icon_url"`
	ID                         string `json:"project_id"`
	Type                       string `json:"project_type"`
	Title, Author, Description string
	Downloads                  int64
}

type packPage struct {
	Hits   []packHit
	Query  string
	Offset int
	More   bool
}

func modrinth(ctx context.Context, path string, params url.Values, out any) error {
	ctx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	body, err := fetch(ctx, "https://"+modrinthAPI+"/v2/"+path+"?"+params.Encode(), modrinthAPI)
	if err != nil {
		return err
	}
	defer body.Close()
	return json.NewDecoder(io.LimitReader(body, 8<<20)).Decode(out)
}

func (a *App) searchPacks(ctx context.Context, query string, offset int) (packPage, error) {
	page, err := searchPackPage(ctx, query, offset)
	if err == nil {
		a.catalog = page
	}
	return page, err
}
func searchPackPage(ctx context.Context, query string, offset int) (packPage, error) {
	query = strings.TrimSpace(query)
	if len(query) > 512 || offset < 0 || offset > 10000 {
		return packPage{}, errors.New("Invalid search or page")
	}
	params := url.Values{
		"facets": {`[["project_type:resourcepack"],["versions:` + version + `"]]`},
		"query":  {query}, "offset": {strconv.Itoa(offset)}, "limit": {strconv.Itoa(pageSize)},
	}
	if query == "" {
		params.Set("index", "downloads")
	}
	var result struct {
		Hits  []packHit
		Total int `json:"total_hits"`
	}
	if err := modrinth(ctx, "search", params, &result); err != nil {
		return packPage{}, err
	}
	page := packPage{Query: query, Offset: offset, Hits: []packHit{}, More: offset+pageSize < result.Total}
	for _, p := range result.Hits {
		if p.Type == "resourcepack" && projectID.MatchString(p.ID) {
			if !packImage(p.Icon) {
				p.Icon = ""
			}
			page.Hits = append(page.Hits, p)
		}
	}
	return page, nil
}

type packFile struct {
	Filename, URL string
	Primary       bool
	Size          int64
	Hashes        struct{ SHA512, SHA1 string }
}

func compatiblePack(ctx context.Context, id string) (packFile, error) {
	var releases []struct {
		ID    string   `json:"project_id"`
		Type  string   `json:"version_type"`
		Games []string `json:"game_versions"`
		Files []packFile
	}
	if err := modrinth(ctx, "project/"+id+"/version", url.Values{"game_versions": {`["` + version + `"]`}}, &releases); err != nil {
		return packFile{}, err
	}
	for _, release := range releases {
		if release.ID != id || release.Type != "release" || !slices.Contains(release.Games, version) {
			continue
		}
		for _, f := range release.Files {
			if !f.Primary || !strings.EqualFold(filepath.Ext(f.Filename), ".zip") {
				continue
			}
			hash, err := hex.DecodeString(f.Hashes.SHA512)
			if err != nil || len(hash) != 64 || f.Size <= 0 || f.Size > 512<<20 || !simple(f.Filename) || strings.HasPrefix(f.Filename, ".") ||
				!strings.HasPrefix(f.URL, "https://"+packCDN+"/data/"+id+"/versions/") {
				return packFile{}, errors.New("Invalid resource pack download details")
			}
			return f, nil
		}
	}
	return packFile{}, errors.New("No stable 26.4 resource pack ZIP is available for this project")
}

func (a *App) installPack(ctx context.Context, id string) (string, error) {
	// Accept a project from the last search, never a URL or path from the UI.
	if !slices.ContainsFunc(a.catalog.Hits, func(p packHit) bool { return p.ID == id }) {
		return "", errors.New("Refresh the search and choose a resource pack")
	}
	a.progress("Finding a compatible release", 0)
	f, err := compatiblePack(ctx, id)
	if err != nil {
		return "", err
	}
	req := Request{Kind: "resource"}
	base, err := a.location(req)
	if err != nil {
		return "", err
	}
	if file(join(base, f.Filename)) {
		return "", errors.New("Already installed. Manage this pack in Library")
	}
	tmp, err := os.MkdirTemp(a.private(), "pack-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(tmp)
	a.progress(fmt.Sprintf("Downloading %s · %.1f MB", f.Filename, float64(f.Size)/1e6), -1)
	src, err := a.downloadFile(ctx, join(filepath.Base(tmp), f.Filename), f.URL, packCDN, strings.ToLower(f.Hashes.SHA512), f.Size, true)
	if err != nil {
		return "", err
	}
	if err = ctx.Err(); err != nil {
		return "", err
	}
	a.progress("Checking the resource pack", .95)
	if err = a.importOne(base, src, req); err != nil {
		return "", err
	}
	return f.Filename, nil
}
