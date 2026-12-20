package main

import (
	"context"
	"log/slog"
	"os"
	"runtime/debug"
	"runtime/metrics"
	"sync"
	"time"
)

const (
	// Stage 4 pax-engine dual-tier elastic memory budgets.
	// Steady GOMEMLIMIT must stay safely above live heap with sing-box + MemoryJournal +
	// SQLite single-writers (~50-65 MiB physical) to prevent multi-core GC thrashing.
	engineSteadyGCPercent      = 50
	engineSteadyMemoryLimit    = 128 << 20 // 128 MiB steady OOM/GC ceiling for resident pax-engine
	engineBurstGCPercent       = 100
	engineBurstMemoryLimit     = 256 << 20 // 256 MiB burst ceiling for 128-way speedtest / rule compile
	engineStartupScavengeDelay = 6 * time.Second
	engineMinReclaimBytes      = 16 << 20
)

// EngineMemoryBudget manages pax-engine's dual-tier elastic GOMEMLIMIT/GOGC policy
// (Stage 4): 128 MiB steady ceiling while idle/forwarding (safely above live heap so
// GC never thrashes), automatically raised to 256 MiB during concurrent speedtests or
// subscription refreshes, then scavenged back to macOS via debug.FreeOSMemory().
type EngineMemoryBudget struct {
	mu          sync.Mutex
	burstRefs   int
	steadyLimit int64
	burstLimit  int64
	steadyGC    int
	burstGC     int
	lockedEnvGC bool
	lockedEnvML bool
	setGC       func(int) int
	setLimit    func(int64) int64
	freeOS      func()
}

// NewEngineMemoryBudget initializes and applies the 128 MiB steady ceiling unless
// overridden explicitly via GOGC / GOMEMLIMIT environment variables.
func NewEngineMemoryBudget() *EngineMemoryBudget {
	b := &EngineMemoryBudget{
		steadyLimit: engineSteadyMemoryLimit,
		burstLimit:  engineBurstMemoryLimit,
		steadyGC:    engineSteadyGCPercent,
		burstGC:     engineBurstGCPercent,
		lockedEnvGC: os.Getenv("GOGC") != "",
		lockedEnvML: os.Getenv("GOMEMLIMIT") != "",
		setGC:       debug.SetGCPercent,
		setLimit:    debug.SetMemoryLimit,
		freeOS:      debug.FreeOSMemory,
	}
	b.applyLocked(false)
	return b
}

// EnterBurst temporarily raises GOMEMLIMIT to 256 MiB (reference-counted) so
// 128-way route speedtests or large subscription refreshes avoid GC thrashing.
func (b *EngineMemoryBudget) EnterBurst() {
	if b == nil {
		return
	}
	b.mu.Lock()
	b.burstRefs++
	if b.burstRefs == 1 {
		b.applyLocked(true)
	}
	b.mu.Unlock()
}

// LeaveBurst decrements the burst refcount and, when all burst work ends, restores
// the 128 MiB steady ceiling and returns freed heap pages to macOS.
func (b *EngineMemoryBudget) LeaveBurst() {
	if b == nil {
		return
	}
	b.mu.Lock()
	if b.burstRefs <= 0 {
		b.mu.Unlock()
		return
	}
	b.burstRefs--
	shouldRelease := b.burstRefs == 0
	if shouldRelease {
		b.applyLocked(false)
	}
	b.mu.Unlock()
	if shouldRelease && b.freeOS != nil {
		b.freeOS()
	}
}

func (b *EngineMemoryBudget) applyLocked(burst bool) {
	if !b.lockedEnvGC && b.setGC != nil {
		if burst {
			b.setGC(b.burstGC)
		} else {
			b.setGC(b.steadyGC)
		}
	}
	if !b.lockedEnvML && b.setLimit != nil {
		if burst {
			b.setLimit(b.burstLimit)
		} else {
			b.setLimit(b.steadyLimit)
		}
	}
}

// StartScavenger performs a single post-startup page release and then listens exclusively
// to Darwin DISPATCH_SOURCE_TYPE_MEMORYPRESSURE (WARN/CRITICAL) with zero periodic timers.
// Routine idle page return is handled asynchronously by Go's built-in background scavenger.
func (b *EngineMemoryBudget) StartScavenger(ctx context.Context, logger *slog.Logger, onIdle func(context.Context)) {
	pressureCh, stopPressure := watchMemoryPressure(ctx)
	go func() {
		defer stopPressure()
		timer := time.NewTimer(engineStartupScavengeDelay)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
			b.scavengeIfIdle(ctx, logger, onIdle, true)
		}
		for {
			select {
			case <-ctx.Done():
				return
			case <-pressureCh:
				b.scavengeIfIdle(ctx, logger, onIdle, true)
			}
		}
	}()
}

func (b *EngineMemoryBudget) scavengeIfIdle(ctx context.Context, logger *slog.Logger, onIdle func(context.Context), force bool) {
	b.mu.Lock()
	inBurst := b.burstRefs > 0
	b.mu.Unlock()
	if inBurst {
		return
	}
	if onIdle != nil {
		onIdle(ctx)
	}
	reclaimable := readReclaimableHeapBytes()
	if force || reclaimable >= engineMinReclaimBytes {
		if b.freeOS != nil {
			b.freeOS()
		}
		if logger != nil && reclaimable > 0 {
			logger.Debug("engine released idle heap pages", "reclaimable_bytes", reclaimable)
		}
	}
}

// readReclaimableHeapBytes queries lock-free runtime/metrics instead of STW runtime.ReadMemStats.
func readReclaimableHeapBytes() uint64 {
	samples := [1]metrics.Sample{{Name: "/memory/classes/heap/free:bytes"}}
	metrics.Read(samples[:])
	if samples[0].Value.Kind() == metrics.KindUint64 {
		return samples[0].Value.Uint64()
	}
	return 0
}
