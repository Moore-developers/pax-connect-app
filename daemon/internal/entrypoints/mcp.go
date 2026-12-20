package entrypoints

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"pax-connect/daemon/internal/mcpserver"
)

// RunMCP runs the pax-mcp stdio adapter.
func RunMCP() {
	fs := flag.NewFlagSet("pax-mcp", flag.ExitOnError)
	socket := fs.String("socket", "", "explicit development socket (same-UID peer required)")
	bundle := fs.String("app-bundle", "", "verified App bundle; defaults to /Applications/PaxConnect.app")
	expectedHash := fs.String("expected-bundle-code-hash", "", "launcher-pinned bundle identity; reconnect after an App upgrade")
	client := fs.String("client-id", "pax-local", "stable local client identity")
	allow := fs.String("allow", "read", "comma-separated permissions; default read")
	dataDir := fs.String("data-dir", "", "optional data directory for direct read-only SQLite WAL queries")
	_ = fs.Parse(os.Args[1:])
	if fs.NArg() != 0 {
		fmt.Fprintln(os.Stderr, "pax-mcp: invalid_arguments")
		os.Exit(2)
	}
	server, err := mcpserver.New(mcpserver.Options{SocketPath: *socket, AppBundle: *bundle, BundleCodeHash: *expectedHash, ClientID: *client, Allow: *allow, DataDir: *dataDir})
	if err != nil {
		fmt.Fprintln(os.Stderr, "pax-mcp: invalid_configuration")
		os.Exit(2)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err = server.Run(ctx, &mcp.StdioTransport{}); err != nil && ctx.Err() == nil {
		fmt.Fprintln(os.Stderr, "pax-mcp: transport_closed")
		os.Exit(1)
	}
}
