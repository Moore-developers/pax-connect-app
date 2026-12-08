// pax-mcp-launcher installs or execs the verified registered App's MCP adapter.
package main

import "pax-connect/daemon/internal/entrypoints"

func main() {
	entrypoints.RunMCPLauncher()
}
