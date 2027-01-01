package main

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"slices"
	"strings"
)

const serverPackLimit = 250 << 20

type hostPack struct {
	Title, URL, SHA1 string
	Size             int64
	Icon             string `json:"icon_url"`
}

func (a *App) chooseHostPack(ctx context.Context, id string) (hostPack, error) {
	i := slices.IndexFunc(a.hostCatalog.Hits, func(hit packHit) bool { return hit.ID == id })
	if i < 0 {
		return hostPack{}, errors.New("Refresh the search and select a pack")
	}
	hit := a.hostCatalog.Hits[i]
	f, err := compatiblePack(ctx, id)
	if err != nil {
		return hostPack{}, err
	}
	hash := strings.ToLower(f.Hashes.SHA1)
	if !validHash(hash) || f.Size > serverPackLimit {
		return hostPack{}, errors.New("Choose a pack with a SHA-1 and a ZIP no larger than 250 MiB")
	}
	return hostPack{hit.Title, f.URL, hash, f.Size, hit.Icon}, nil
}

func (a *App) packChecksum() (string, error) {
	paths, err := a.choose("resource", false)
	if err != nil || len(paths) == 0 {
		return "", err
	}
	if len(paths) != 1 {
		return "", errors.New("Choose one ZIP")
	}
	if _, err = inspect(paths[0], "resource"); err != nil {
		return "", err
	}
	f, err := os.Open(paths[0])
	if err != nil {
		return "", err
	}
	defer f.Close()
	// Minecraft's resource-pack-sha1 property uses this exact format.
	h := sha1.New()
	n, err := io.Copy(h, io.LimitReader(f, serverPackLimit+1))
	if err != nil {
		return "", err
	}
	if n > serverPackLimit {
		return "", errors.New("Server packs cannot exceed 250 MiB")
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}
