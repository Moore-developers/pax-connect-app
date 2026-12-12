package singbox

import (
	"sync"
	"sync/atomic"
	"time"
)

const (
	blackholeThreshold = 3
	blackholeWindow    = 2 * time.Second
	blackholeCooldown  = 5 * time.Second
)

// passiveBlackholeGuard observes real proxy flow outcomes on the hot path and
// signals a Level-0 data-plane reset when consecutive outbound dials fail in a
// short window (e.g. silent upstream PPPoE/NAT blackhole with no OS route event).
type passiveBlackholeGuard struct {
	mu           sync.Mutex
	failures     []time.Time
	lastTrigger  time.Time
	pendingReset atomic.Bool
	triggerCount atomic.Uint64
}

func (g *passiveBlackholeGuard) recordSuccess() {
	g.mu.Lock()
	g.failures = g.failures[:0]
	g.mu.Unlock()
}

func (g *passiveBlackholeGuard) recordFailure(now time.Time) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	if !g.lastTrigger.IsZero() && now.Sub(g.lastTrigger) < blackholeCooldown {
		return false
	}
	cutoff := now.Add(-blackholeWindow)
	kept := g.failures[:0]
	for _, t := range g.failures {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	kept = append(kept, now)
	g.failures = kept
	if len(g.failures) >= blackholeThreshold {
		g.failures = g.failures[:0]
		g.lastTrigger = now
		g.pendingReset.Store(true)
		g.triggerCount.Add(1)
		return true
	}
	return false
}

func (g *passiveBlackholeGuard) consumeReset() bool {
	return g.pendingReset.Swap(false)
}

func (g *passiveBlackholeGuard) reset() {
	g.mu.Lock()
	g.failures = g.failures[:0]
	g.lastTrigger = time.Time{}
	g.mu.Unlock()
	g.pendingReset.Store(false)
}
