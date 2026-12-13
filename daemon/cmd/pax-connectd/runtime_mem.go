package main

import (
	"context"
	"log/slog"
	"os"
	"runtime"
	"runtime/debug"
	"time"
)

const (
	defaultDaemonGCPercent     = 60
	defaultDaemonMemoryLimit   = 256 << 20 // 256 MiB OOM safety ceiling; safely above steady live heap to avoid GC thrashing
	startupScavengeDelay       = 15 * time.Second
	periodicScavengeInterval   = 60 * time.Second
	periodicScavengeMinReclaim = 8 << 20 // 8 MiB of unreleased idle heap
)

// configureDaemonMemory applies conservative, behavior-preserving Go runtime
// memory limits and periodic OS page return so startup allocation bursts do
// not remain pinned in macOS phys_footprint indefinitely.
func configureDaemonMemory(ctx context.Context, logger *slog.Logger) {
	if os.Getenv("GOGC") == "" {
		debug.SetGCPercent(defaultDaemonGCPercent)
	}
	if os.Getenv("GOMEMLIMIT") == "" {
		debug.SetMemoryLimit(defaultDaemonMemoryLimit)
	}
	go func() {
		timer := time.NewTimer(startupScavengeDelay)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			return
		case <-timer.C:
			debug.FreeOSMemory()
		}
		ticker := time.NewTicker(periodicScavengeInterval)
		defer ticker.Stop()
		var ms runtime.MemStats
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				runtime.ReadMemStats(&ms)
				if ms.HeapIdle > ms.HeapReleased && (ms.HeapIdle-ms.HeapReleased) >= periodicScavengeMinReclaim {
					debug.FreeOSMemory()
					logger.Debug("released idle heap pages to OS", "reclaimable_bytes", ms.HeapIdle-ms.HeapReleased)
				}
			}
		}
	}()
}
