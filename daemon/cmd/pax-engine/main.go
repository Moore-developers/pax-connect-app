// Command pax-engine is the sole unified Go runtime for Pax Connect 2.0:
// embeds sing-box, controller, SQLite single-writer, 4KB live.shm, and 12B raw UDS frames.
// Runs either as the authorized root LaunchDaemon or in unprivileged pre-auth cold-start mode.
package main

import (
	"fmt"
	"log/slog"
	"os"
	"strings"

	"pax-connect/daemon/internal/singbox"
)

var version = "0.1.0-dev"

func main() {
	for _, a := range os.Args[1:] {
		switch a {
		case "--version", "-version":
			fmt.Println(version)
			return
		case "--kernel-version", "-kernel-version":
			fmt.Println(singbox.PinnedModuleVersion)
			return
		}
	}
	runEngineCommand(os.Args[1:])
}

func newLogger(level string) *slog.Logger {
	var min slog.Level
	switch strings.ToLower(level) {
	case "debug":
		min = slog.LevelDebug
	case "warn", "warning":
		min = slog.LevelWarn
	case "error":
		min = slog.LevelError
	default:
		min = slog.LevelInfo
	}
	return slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: min}))
}
