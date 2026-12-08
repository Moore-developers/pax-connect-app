// Package entrypoints implements the multi-call binary dispatcher for
// pax-connectd, pax-core, pax-mcp, and pax-mcp-launcher so all four processes
// share a single compiled Mach-O binary inside the App bundle while keeping
// distinct process identities and privilege boundaries.
package entrypoints

import (
	"os"
	"path/filepath"
	"strings"
)

// DispatchByArgv0 routes execution based on argv[0] when the binary is invoked
// via a symlink or installed copy for pax-core, pax-mcp, or pax-mcp-launcher.
// Returns true if another entrypoint handled execution.
func DispatchByArgv0(args []string, version string) bool {
	if len(args) == 0 {
		return false
	}
	switch filepath.Base(args[0]) {
	case "pax-core":
		RunCore(version)
		return true
	case "pax-mcp-launcher":
		RunMCPLauncher()
		return true
	case "pax-mcp":
		// Installed user launcher is also named "pax-mcp" and execs the bundle's
		// adapter with --expected-bundle-code-hash (or --socket in dev).
		if hasMCPAdapterFlag(args[1:]) {
			RunMCP()
		} else {
			RunMCPLauncher()
		}
		return true
	default:
		return false
	}
}

func hasMCPAdapterFlag(args []string) bool {
	for _, a := range args {
		if a == "--expected-bundle-code-hash" || strings.HasPrefix(a, "--expected-bundle-code-hash=") ||
			a == "--socket" || strings.HasPrefix(a, "--socket=") {
			return true
		}
	}
	return false
}

// RunDefaultExit is a helper used by standalone cmd wrappers.
func ExitCode(code int) { os.Exit(code) }
