// pax-mcp is a stdio adapter. It never launches the App, daemon or root core.
package main

import "pax-connect/daemon/internal/entrypoints"

func main() {
	entrypoints.RunMCP()
}
