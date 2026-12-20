// Command pax-engine is the sole unified Go runtime for Pax Connect 2.0:
// embeds sing-box, controller, SQLite single-writer, 4KB live.shm, and 12B raw UDS frames.
// Runs either as the authorized root LaunchDaemon or in unprivileged pre-auth cold-start mode.
package main

import (
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"strings"

	"pax-connect/daemon/internal/singbox"
)

const engineProtocol = 2

var (
	version           = "0.1.0-dev"
	engineFingerprint = "dev"
)

type engineIdentityPayload struct {
	Fingerprint string `json:"fingerprint"`
	Protocol    int    `json:"protocol"`
}

func formatEngineIdentity() string {
	b, _ := json.Marshal(engineIdentityPayload{
		Fingerprint: engineFingerprint,
		Protocol:    engineProtocol,
	})
	return string(b)
}

func main() {
	for _, a := range os.Args[1:] {
		switch a {
		case "--version", "-version":
			fmt.Println(version)
			return
		case "--kernel-version", "-kernel-version":
			fmt.Println(singbox.PinnedModuleVersion)
			return
		case "--engine-fingerprint", "-engine-fingerprint":
			fmt.Println(engineFingerprint)
			return
		case "--engine-protocol", "-engine-protocol":
			fmt.Println(engineProtocol)
			return
		case "--engine-identity", "-engine-identity":
			fmt.Println(formatEngineIdentity())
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
