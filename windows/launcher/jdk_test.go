package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"runtime"
	"slices"
	"strings"
	"testing"
)

func jdkFixture(t *testing.T, arch, extra string) (jdkPackage, []byte) {
	t.Helper()
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	entries := map[string]string{
		"release":      fmt.Sprintf("JAVA_VERSION=%q\r\nOS_ARCH=%q\r\n", jdkVersion, arch),
		"bin/java.exe": "runtime", "bin/javac.exe": "compiler",
	}
	if extra != "" {
		entries[extra] = "extra"
	}
	for path, data := range entries {
		w, err := z.Create("jdk-test/" + path)
		must(t, err)
		_, err = io.WriteString(w, data)
		must(t, err)
	}
	must(t, z.Close())
	pkg := jdks[runtime.GOARCH]
	pkg.size = int64(buf.Len())
	pkg.sha = fmt.Sprintf("%x", sha256.Sum256(buf.Bytes()))
	return pkg, buf.Bytes()
}

func serveJDK(t *testing.T, b []byte) {
	t.Helper()
	old := httpClient
	t.Cleanup(func() { httpClient = old })
	httpClient = &http.Client{Transport: fakeTransport(func(req *http.Request) (*http.Response, error) {
		if req.URL.String() != jdks[runtime.GOARCH].url {
			t.Fatal(req.URL)
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(b))}, nil
	})}
}

func TestPrivateJDK(t *testing.T) {
	a := fixture(t)
	t.Setenv("JAVA_HOME", join(a.root, "other"))
	pkg, archive := jdkFixture(t, jdks[runtime.GOARCH].arch, "")
	serveJDK(t, archive)
	var last float64
	a.progress = func(_ string, f float64) { last = f }
	must(t, a.installJDK(t.Context(), pkg))
	if !a.state(Request{}).PrivateJDK || last != 1 || os.Getenv("JAVA_HOME") != join(a.root, "other") {
		t.Fatal("JDK missing, progress incomplete or JAVA_HOME changed")
	}
	cmd := a.prepareCommand(t.Context(), a.program("horizon-prepare.exe"), "--prepare")
	if !slices.Contains(cmd.Environ(), "JAVA_HOME="+a.jdkDir()) || slices.Contains(cmd.Environ(), "JAVA_HOME="+os.Getenv("JAVA_HOME")) {
		t.Fatal("preparer did not get the private JDK")
	}
	put(t, join(a.jdkDir(), "bin", "java.exe"), "damaged")
	must(t, a.installJDK(t.Context(), pkg))
	if read(t, join(a.jdkDir(), "bin", "java.exe")) != "runtime" {
		t.Fatal("reinstall did not repair Java")
	}
}

func TestJDKFailuresPreservePreviousInstall(t *testing.T) {
	for _, name := range []string{"checksum", "short", "arch", "path", "cancel"} {
		t.Run(name, func(t *testing.T) {
			a := fixture(t)
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			put(t, join(a.jdkDir(), "marker"), "previous")
			pkg, b := jdkFixture(t, jdks[runtime.GOARCH].arch, "")
			switch name {
			case "checksum":
				pkg.sha = strings.Repeat("0", 64)
			case "short":
				b = b[:len(b)-1]
			case "arch":
				pkg.arch = "wrong"
			case "path":
				pkg, b = jdkFixture(t, pkg.arch, "../../escape")
			case "cancel":
				a.progress = func(_ string, f float64) {
					if f > 0 {
						cancel()
					}
				}
			}
			serveJDK(t, b)
			err := a.installJDK(ctx, pkg)
			if err == nil || (name == "cancel" && !errors.Is(err, context.Canceled)) {
				t.Fatal(err)
			}
			files, err := os.ReadDir(a.private())
			must(t, err)
			if len(files) != 1 || read(t, join(a.jdkDir(), "marker")) != "previous" {
				t.Fatal("stale temporary files or previous JDK lost")
			}
		})
	}
}

func TestSystemJDK(t *testing.T) {
	home := t.TempDir()
	t.Setenv("JAVA_HOME", home)
	t.Setenv("PATH", "")
	put(t, join(home, "bin", "java.exe"), "")
	put(t, join(home, "release"), `JAVA_VERSION="25.0.1"`)
	if systemJDK() {
		t.Fatal("accepted JRE without compiler")
	}
	put(t, join(home, "bin", "javac.exe"), "")
	if !systemJDK() {
		t.Fatal("missed JAVA_HOME")
	}
	t.Setenv("JAVA_HOME", "")
	t.Setenv("PATH", join(home, "bin"))
	if !systemJDK() {
		t.Fatal("missed PATH")
	}
	put(t, join(home, "release"), `JAVA_VERSION="21.0.1"`)
	if systemJDK() {
		t.Fatal("accepted older JDK")
	}
}
