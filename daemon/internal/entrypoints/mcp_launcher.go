package entrypoints

import (
	"context"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"syscall"
	"time"

	"pax-connect/daemon/internal/mcpinstall"
)

// RunMCPLauncher runs the pax-mcp-launcher installer/exec wrapper.
func RunMCPLauncher() {
	if len(os.Args) > 1 && os.Args[1] == "--clients" {
		clientActions(os.Args[2:])
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if len(os.Args) > 1 && (os.Args[1] == "--install" || os.Args[1] == "--refresh") {
		flags := flag.NewFlagSet("install", flag.ContinueOnError)
		flags.SetOutput(os.Stderr)
		bundle := flags.String("app-bundle", "", "current App bundle")
		if flags.Parse(os.Args[2:]) != nil || flags.NArg() != 0 || *bundle == "" {
			failLauncher("invalid_arguments")
		}
		target, err := mcpinstall.Install(ctx, *bundle, os.Args[1] == "--refresh")
		if err != nil {
			failLauncher("installation_invalid: open Pax Connect and install/repair the MCP entry")
		}
		if target != "" {
			_, _ = fmt.Fprintln(os.Stdout, target)
		}
		return
	}
	// Production clients can only choose identity and permissions.
	flags := flag.NewFlagSet("pax-mcp", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	client := flags.String("client-id", "pax-local", "client identity")
	allow := flags.String("allow", "read", "permissions")
	if flags.Parse(os.Args[1:]) != nil || flags.NArg() != 0 {
		failLauncher("invalid_arguments")
	}
	bundle, err := mcpinstall.Resolve(ctx)
	if err != nil {
		failLauncher("app_unavailable: open Pax Connect and install/repair the MCP entry")
	}
	own, err := os.Executable()
	if err != nil || bundle.CheckLauncher(own) != nil {
		failLauncher("app_mismatch: open Pax Connect and install/repair the MCP entry")
	}
	binary := filepath.Join(bundle.Path, "Contents/MacOS/pax-mcp")
	args := []string{binary, "--app-bundle", bundle.Path, "--expected-bundle-code-hash", bundle.CodeHash, "--client-id", *client, "--allow", *allow}
	if syscall.Exec(binary, args, os.Environ()) != nil {
		failLauncher("app_unavailable: open Pax Connect and install/repair the MCP entry")
	}
}

func failLauncher(message string) {
	fmt.Fprintln(os.Stderr, "pax-mcp:", message)
	os.Exit(1)
}
