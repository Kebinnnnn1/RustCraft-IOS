package main

import (
	"strings"
	"testing"
)

func TestOfflineLauncherPage(t *testing.T) {
	page := launcherPage("test-key")
	if strings.Count(page, "data:font/ttf;base64,") != 4 || !strings.Contains(page, "data:image/svg+xml;base64,") {
		t.Fatal("missing embedded logo or fonts")
	}
	if strings.Contains(page, "__SESSION_KEY__") || !strings.Contains(page, "test-key") {
		t.Fatal("missing session key")
	}
	if strings.Contains(page, "__HOSTING_SCRIPT__") || !strings.Contains(page, "function hostedServers()") || !strings.Contains(page, "Enable whitelist") {
		t.Fatal("missing hosting controls")
	}
	// Leave margin for UTF-16 conversion under WebView2's 2 MiB limit.
	if len(page) > 1<<20 {
		t.Fatal("launcher HTML exceeds the offline page budget")
	}
}
