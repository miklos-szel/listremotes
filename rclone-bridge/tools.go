//go:build tools
// +build tools

// This file exists solely to keep the golang.org/x/mobile/bind packages in
// the module's dependency graph. `gomobile bind` invokes `gobind`, which
// generates code that imports these packages — but `go mod tidy` would
// otherwise strip them since no buildable source references them.
//
// The `tools` build tag prevents this file from being compiled into the
// framework itself.

package bridge

import (
	_ "golang.org/x/mobile/bind"
	_ "golang.org/x/mobile/bind/objc"
)
