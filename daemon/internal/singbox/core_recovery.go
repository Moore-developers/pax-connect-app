package singbox

import (
	"context"
	"sync"
	"sync/atomic"
	"time"
)

const (
	recoveryFlapWindow   = 10 * time.Second
	recoveryFlapLimit    = 4
	recoveryFlapCooldown = 1 * time.Second
)

// recoveryGuard tracks monotonic epochs and flap dampening for sub-second
// data-plane resets without thrashing macOS routing tables.
type recoveryGuard struct {
	epoch      atomic.Uint64
	mu         sync.Mutex
	recent     []time.Time
	lastReset  time.Time
	resetCount atomic.Uint64
}

func (g *recoveryGuard) nextEpoch() uint64 {
	return g.epoch.Add(1)
}

func (g *recoveryGuard) currentEpoch() uint64 {
	return g.epoch.Load()
}

// allowReset returns true if a reset should proceed immediately. Under rapid
// network flapping (>4 resets in 10s), it enforces a 1s dampening cooldown.
func (g *recoveryGuard) allowReset(now time.Time, force bool) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	cutoff := now.Add(-recoveryFlapWindow)
	kept := g.recent[:0]
	for _, t := range g.recent {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	g.recent = kept
	if !force && len(g.recent) >= recoveryFlapLimit && now.Sub(g.lastReset) < recoveryFlapCooldown {
		return false
	}
	g.recent = append(g.recent, now)
	g.lastReset = now
	g.resetCount.Add(1)
	return true
}

// ResetNetworkState executes Level-0 atomic data-plane recovery inside the
// running sing-box instance: closes stale connections, notifies all inbounds,
// outbounds, endpoints and TUN auto_route of the interface change, resets DoH
// transports, clears sing-box DNS cache, and flushes macOS system DNS cache.
func (r *CoreRuntime) ResetNetworkState(ctx context.Context, reason string, force bool) error {
	r.cancelCurrentPath(true)
	if r.recovery != nil {
		r.recovery.nextEpoch()
	}
	instance := r.current().Instance()
	if instance == nil || r.Status() != "STARTED" {
		return nil
	}
	if r.recovery != nil && !r.recovery.allowReset(time.Now(), force) {
		return nil
	}
	if ctx == nil {
		ctx = context.Background()
	}
	resetCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()

	// NetworkManager.ResetNetwork closes all connections, triggers InterfaceUpdated
	// on TUN/inbounds/outbounds/endpoints, and resets HTTP/DoH transports.
	if box := instance.Box(); box != nil {
		if netMgr := box.Network(); netMgr != nil {
			_ = netMgr.UpdateInterfaces()
			netMgr.ResetNetwork(resetCtx)
			netMgr.FlushSystemDNSCache()
		} else if router := box.Router(); router != nil {
			router.ResetNetwork()
		}
		if dnsRouter := box.DNSRouter(); dnsRouter != nil {
			dnsRouter.ClearCache()
		}
	}
	// Explicitly reset all product-owned encrypted DNS pools (domestic + overseas)
	// so offline-induced 30s primaryRetry cooldowns clear immediately on reconnect.
	if r.proxyDNS != nil {
		r.proxyDNS.resetAll()
	}
	// Ensure any connection tracked by the daemon wrapper is also closed.
	_, err := r.current().CloseAllConnections(resetCtx, nil)
	return err
}

// HasDefaultInterface reports whether sing-box's internal DefaultInterfaceMonitor
// currently holds an active non-nil physical default interface. On macOS Wi-Fi
// reconnect, sing-tun's 1s debounce timer can be starved by consecutive route/SLAAC
// events, leaving DefaultInterface nil even after IP_BOUND_IF physical probes pass.
func (r *CoreRuntime) HasDefaultInterface() bool {
	instance := r.current().Instance()
	if instance == nil || r.Status() != "STARTED" {
		return true
	}
	box := instance.Box()
	if box == nil {
		return true
	}
	netMgr := box.Network()
	if netMgr == nil {
		return true
	}
	monitor := netMgr.InterfaceMonitor()
	if monitor == nil {
		return true
	}
	return monitor.DefaultInterface() != nil
}

// RecoveryEpoch returns the current monotonic network recovery generation.
func (r *CoreRuntime) RecoveryEpoch() uint64 {
	if r.recovery == nil {
		return 0
	}
	return r.recovery.currentEpoch()
}

// RecoveryResetCount returns how many Level-0 resets have executed (for tests/diagnostics).
func (r *CoreRuntime) RecoveryResetCount() uint64 {
	if r.recovery == nil {
		return 0
	}
	return r.recovery.resetCount.Load()
}
