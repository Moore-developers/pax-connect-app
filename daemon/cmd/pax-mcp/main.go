// pax-mcp is a standalone multi-call CLI for stdio MCP adapter, launcher, and
// short-lived user-mode AI helper (pax-ai-helper symlink). It links only
// mcpserver + mcpinstall + aihelper + libsqlite3 (zero sing-box/core/controller/gRPC
// dependencies) so the entire auxiliary CLI footprint shares a single ~12 MB binary.
package main

import (
	"os"
	"path/filepath"

	"pax-connect/daemon/internal/aihelper"
	"pax-connect/daemon/internal/entrypoints"
)

func main() {
	if len(os.Args) > 0 && filepath.Base(os.Args[0]) == "pax-ai-helper" {
		os.Exit(aihelper.Run(os.Args[1:]))
	}
	if entrypoints.DispatchByArgv0(os.Args, "") {
		return
	}
	entrypoints.RunMCP()
}
