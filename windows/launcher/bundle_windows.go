//go:build bundled

package main

import _ "embed"

// Generated in the build's isolated Go source directory.
//
//go:embed runtime.zip
var runtimeZip string
