package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/url"
	"slices"
	"strings"

	"github.com/yuin/goldmark"
	"github.com/yuin/goldmark/extension"
	renderer "github.com/yuin/goldmark/renderer/html"
	"golang.org/x/net/html"
)

func packImage(raw string) bool {
	u, err := url.Parse(raw)
	return err == nil && u.Scheme == "https" && u.Host == packCDN && u.User == nil && strings.HasPrefix(u.Path, "/data/") && !strings.ContainsAny(raw, "\\\r\n")
}

func (a *App) packDetails(ctx context.Context, id string) (string, error) {
	if !slices.ContainsFunc(a.catalog.Hits, func(hit packHit) bool { return hit.ID == id && hit.Type == "resourcepack" }) {
		return "", errors.New("Choose a resource pack from the current results")
	}
	var project struct {
		ID, Body, Description string
		Type                  string `json:"project_type"`
	}
	if err := modrinth(ctx, "project/"+id, nil, &project); err != nil {
		return "", err
	}
	if project.ID != id || project.Type != "resourcepack" {
		return "", errors.New("Unexpected Modrinth project")
	}
	if strings.TrimSpace(project.Body) == "" {
		project.Body = project.Description
	}
	return formatDescription(project.Body)
}

// Project pages combine Markdown with hand-authored HTML. Parse both here,
// then rebuild only a small set of formatting elements. Never pass through
// author markup, links, event handlers, styles, forms or arbitrary image URLs.
func formatDescription(source string) (string, error) {
	var raw bytes.Buffer
	md := goldmark.New(goldmark.WithExtensions(extension.GFM), goldmark.WithRendererOptions(renderer.WithUnsafe()))
	if err := md.Convert([]byte(source), &raw); err != nil {
		return "", err
	}
	doc, err := html.Parse(&raw)
	if err != nil {
		return "", err
	}
	var out strings.Builder
	var visit func(*html.Node)
	visit = func(n *html.Node) {
		if n.Type == html.TextNode {
			out.WriteString(html.EscapeString(n.Data))
			return
		}
		if n.Type == html.ElementNode {
			switch n.Data {
			case "style", "script", "svg", "math", "iframe", "object", "template", "head":
				return
			case "br", "hr":
				fmt.Fprintf(&out, "<%s>", n.Data)
				return
			case "img":
				var src, alt string
				for _, attr := range n.Attr {
					switch attr.Key {
					case "src":
						src = attr.Val
					case "alt":
						alt = html.EscapeString(attr.Val)
					}
				}
				if packImage(src) {
					fmt.Fprintf(&out, `<img loading="lazy" referrerpolicy="no-referrer" alt="%s" src="%s">`, alt, html.EscapeString(src))
				} else {
					out.WriteString(alt)
				}
				return
			case "h1", "h2", "h3", "h4", "h5", "h6", "p", "div", "strong", "b", "em", "i", "s", "del", "code", "pre", "ol", "ul", "li", "blockquote", "table", "thead", "tbody", "tr", "th", "td", "details", "summary":
				fmt.Fprintf(&out, "<%s>", n.Data)
				defer fmt.Fprintf(&out, "</%s>", n.Data)
			}
		}
		for child := n.FirstChild; child != nil; child = child.NextSibling {
			visit(child)
		}
	}
	visit(doc)
	return out.String(), nil
}
