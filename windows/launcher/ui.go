package main

import (
	"embed"
	"encoding/base64"
	"strings"
)

// NavigateToString has no filesystem origin. Inline the open fonts and mark
// so that the first paint works offline, including on a clean Windows PC.
//
//go:embed index.html hosting.js logo.svg fonts/*.ttf
var ui embed.FS

func launcherPage(key string) string {
	read := func(name string) []byte {
		data, err := ui.ReadFile(name)
		if err != nil {
			panic(err)
		}
		return data
	}
	replacements := []string{"__SESSION_KEY__", key, "__HOSTING_SCRIPT__", string(read("hosting.js"))}
	for _, name := range []string{"logo.svg", "fonts/Arvo-Bold.ttf", "fonts/Poppins-Regular.ttf", "fonts/Poppins-SemiBold.ttf", "fonts/Poppins-Bold.ttf"} {
		mime := "font/ttf"
		if name == "logo.svg" {
			mime = "image/svg+xml"
		}
		replacements = append(replacements, name, "data:"+mime+";base64,"+base64.StdEncoding.EncodeToString(read(name)))
	}
	return strings.NewReplacer(replacements...).Replace(string(read("index.html")))
}
