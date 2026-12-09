package entrypoints

import (
	"context"
	"os"
	"runtime"
	"runtime/debug"
	"time"
)

const (
	defaultCoreGCPercent       = 40
	defaultCoreMemoryLimit     = 64 << 20 // 64 MiB soft ceiling; preserves throughput headroom for sing-box data plane
	coreStartupScavengeDelay   = 15 * time.Second
	corePeriodicScavengeEvery  = 5 * time.Minute
	corePeriodicScavengeMinGap = 16 << 20 // 16 MiB of unreleased idle heap
)

// configureCoreMemory applies conservative Go runtime memory limits to pax-core
// and returns post-startup rule-set parsing pages to macOS without touching the
// forwarding hot path.
func configureCoreMemory(ctx context.Context) {
	if os.Getenv("GOGC") == "" {
		debug.SetGCPercent(defaultCoreGCPercent)
	}
	if os.Getenv("GOMEMLIMIT") == "" {
		debug.SetMemoryLimit(defaultCoreMemoryLimit)
	}
	go func() {
		timer := time.NewTimer(coreStartupScavengeDelay)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			return
		case <-timer.C:
			debug.FreeOSMemory()
		}
		ticker := time.NewTicker(corePeriodicScavengeEvery)
		defer ticker.Stop()
		var ms runtime.MemStats
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				runtime.ReadMemStats(&ms)
				if ms.HeapIdle > ms.HeapReleased && (ms.HeapIdle-ms.HeapReleased) >= corePeriodicScavengeMinGap {
					debug.FreeOSMemory()
				}
			}
		}
	}()
}
