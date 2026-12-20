package controller

import (
	"context"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
)

const pathNetworkWait = 10 * time.Second
const pathExecution = 9 * time.Second
const pathStableInterval = 150 * time.Millisecond
const pathSampleFreshness = 3 * time.Second

// localNetworkSample is independent of the public-IP provider/cache result.
// The existing physical observer is its sole producer under physicalOwner.mu.
type localNetworkSample struct {
	at, previous, stableSince time.Time
	epoch                     string
	valid                     bool
	watchHealthy              bool
	ipv4Only                  bool
	physical                  network.Physical
	generation                uint64
}

func (s localNetworkSample) isFresh(now time.Time) bool {
	return s.watchHealthy || now.Sub(s.at) <= pathSampleFreshness
}

func (p *physicalOwner) publishLocalSample(value network.Physical, err error) {
	now := time.Now()
	valid := err == nil && value.Name != "" && value.Index > 0 && value.Epoch != ""
	watchHealthy := p.watchHealthy.Load()
	p.mu.Lock()
	old := p.local
	generation := old.generation
	since := old.stableSince
	if old.valid != valid || old.epoch != value.Epoch || generation == 0 || !old.isFresh(now) {
		generation++
		since = now
	}
	p.local = localNetworkSample{at: now, previous: old.at, stableSince: since, epoch: value.Epoch, valid: valid, watchHealthy: watchHealthy, ipv4Only: value.IPv4Only(), physical: value, generation: generation}
	if p.changed != nil {
		close(p.changed)
	}
	p.changed = make(chan struct{})
	p.mu.Unlock()
}

func (p *physicalOwner) localSnapshot() (localNetworkSample, <-chan struct{}) {
	p.mu.Lock()
	defer p.mu.Unlock()
	s := p.local
	s.watchHealthy = p.watchHealthy.Load()
	return s, p.changed
}

func (s localNetworkSample) ready(after, now time.Time) bool {
	if !s.valid || !s.isFresh(now) {
		return false
	}
	if s.watchHealthy {
		return !s.stableSince.IsZero() && now.Sub(s.stableSince) >= pathStableInterval &&
			(!s.at.Before(after) || now.Sub(after) >= pathStableInterval)
	}
	return !s.previous.Before(after) && !s.previous.Before(s.stableSince) &&
		s.at.Sub(s.previous) >= pathStableInterval
}

func waitLocalNetwork(ctx context.Context, p *physicalOwner, after time.Time) (localNetworkSample, error) {
	if p == nil {
		return localNetworkSample{}, context.DeadlineExceeded
	}
	var first time.Time
	var generation uint64
	for {
		now := time.Now()
		value, changed := p.localSnapshot()
		if value.generation != generation {
			first = time.Time{}
			generation = value.generation
		}
		if value.valid && !value.at.Before(after) && value.isFresh(now) && first.IsZero() {
			first = value.at
		}
		if value.ready(after, now) || value.valid && !first.IsZero() && value.at.Sub(first) >= pathStableInterval && value.isFresh(now) {
			return value, nil
		}
		var settle <-chan time.Time
		var stopSettle func()
		if value.watchHealthy && value.valid {
			wait := pathStableInterval
			if !value.stableSince.IsZero() {
				if rem := pathStableInterval - now.Sub(value.stableSince); rem > 0 && rem < wait {
					wait = rem
				}
			}
			if rem := pathStableInterval - now.Sub(after); rem > 0 {
				wait = max(wait, rem)
			}
			t := time.NewTimer(wait)
			settle = t.C
			stopSettle = func() { t.Stop() }
		}
		select {
		case <-ctx.Done():
			if stopSettle != nil {
				stopSettle()
			}
			return value, ctx.Err()
		case <-changed:
			if stopSettle != nil {
				stopSettle()
			}
		case <-settle:
		}
	}
}

type wakeFollowup struct {
	binding    runningBinding
	sequence   uint64
	at         time.Time
	first      time.Time
	generation uint64
}

func (c *Controller) offlineCause() string {
	if c.proxy != nil && c.proxy.lastPhysicalIface == "en0" {
		return "wifi_disconnected"
	}
	return "physical_network_wait"
}

func (c *Controller) localNetworkChanged() {
	p := c.proxy
	if c.physical == nil {
		return
	}
	sample, _ := c.physical.localSnapshot()
	wasValid := p.lastNetworkValid
	p.lastNetworkValid = sample.valid
	if sample.valid && sample.physical.Name != "" {
		p.lastPhysicalIface = sample.physical.Name
	}
	if sample.generation != p.networkGeneration {
		previous := p.networkGeneration
		p.networkGeneration = sample.generation
		if previous != 0 {
			now := time.Now()
			c.enqueueHistoryEvent(config.HistoryEvent{ID: "network:" + now.Format("20060102150405.000000000"), At: now, Kind: "network_changed", Source: "Pax", Level: "info", Title: "网络环境变化", System: &config.SystemEvent{Type: "runtime.network_changed", Name: "网络环境变化", Category: config.EventCategory{Key: "runtime", Name: "网络与后台", Symbol: "network"}, Result: "completed"}})
		}
		// A wake worker owns its bounded stable-sample wait; do not cancel it for
		// the very interface transition it is waiting for.
		if p.pathCheck == nil || !p.pathCheck.waitNetwork {
			if p.sleeping {
				c.cancelCurrentPath("device_sleeping")
			} else if p.desired.Load() && p.running.valid() {
				if sample.valid {
					// Suppress same-interface micro-jitter (e.g. IPv6 RA / temporary IPv6 / DNS
					// events right after Wi-Fi IPv4 connects) so an in-flight recovery check
					// completes in sub-second time without being cancelled and restarted.
					sameIfaceChecking := p.pathCheck != nil && !p.pathCheck.waitNetwork &&
						p.pathCheck.iface != "" && p.pathCheck.iface == sample.physical.Name &&
						(!wasValid || !c.needsAddressFamilyRebuild())
					if !sameIfaceChecking {
						c.resetReconcileBackoff()
						// On offline -> online Wi-Fi reconnect, IPv4 arrives 0.5-1.5s before IPv6 SLAAC.
						// Never tear down utun for a 1.5s hot_rebuild at T=0ms; only proactively rebuild
						// on mid-session address-family flips while already online (wasValid == true).
						if wasValid {
							_ = c.reconcileAddressFamilyOnNetworkChange()
						}
						trigger := "network_changed"
						if !wasValid {
							trigger = "network_return"
							c.ensureReconciler().networkReturnedAt = time.Now()
						}
						c.resetCoreNetwork(trigger, !wasValid)
						c.autoFailoverOnNetworkReturn()
						c.beginPathCheck("", trigger, false, time.Now())
					}
				} else {
					c.resetReconcileBackoff()
					cause := c.offlineCause()
					c.cancelCurrentPath(cause)
					p.wakeFollowup = &wakeFollowup{binding: p.running, sequence: p.powerSequence, at: time.Now()}
					c.mu.Lock()
					if check := c.current.CurrentPathCheck; check != nil {
						check.State = "waiting_network"
						check.Cause = cause
						c.publishCurrentPathLocked()
					}
					c.mu.Unlock()
				}
			} else {
				followup := p.wakeFollowup
				c.cancelCurrentPath("network_changed")
				p.wakeFollowup = followup
			}
		}
	}
	if p.externalTUNCleared.Swap(false) && !p.sleeping && p.desired.Load() && !c.hasExternalTUN() {
		c.resetReconcileBackoff()
		if !p.running.valid() {
			_ = c.hotRebuildCurrentRoute()
		}
		if p.running.valid() {
			c.beginPathCheck("", "external_tun_cleared", false, time.Now())
		}
	}
	c.resumeWakeFollowup()
}

func (c *Controller) resumeWakeFollowup() {
	p := c.proxy
	follow := p.wakeFollowup
	if follow == nil {
		return
	}
	// Continuous desired-state reconciliation: never expire while proxy is desired
	// and awake; only explicit OFF, sleep, or route/binding change clears it.
	if p.sleeping || !p.desired.Load() || p.running != follow.binding || p.powerSequence != follow.sequence {
		p.wakeFollowup = nil
		return
	}
	if p.pathCheck != nil || c.physical == nil {
		return
	}
	sample, _ := c.physical.localSnapshot()
	if sample.generation != follow.generation {
		follow.first = time.Time{}
		follow.generation = sample.generation
	}
	now := time.Now()
	if sample.valid && !sample.at.Before(follow.at) && sample.isFresh(now) && follow.first.IsZero() {
		follow.first = sample.at
	}
	ready := sample.ready(follow.at, now) || sample.valid && !follow.first.IsZero() && sample.at.Sub(follow.first) >= pathStableInterval && sample.isFresh(now)
	// Leading-edge fast path: if we already have a fresh valid sample after follow.at,
	// trigger immediately without waiting for another poll.
	if !ready && sample.valid && !sample.at.Before(follow.at) && sample.isFresh(now) {
		ready = true
	}
	if !ready {
		return
	}
	p.wakeFollowup = nil
	p.networkGeneration = sample.generation
	c.beginPathCheck("", "network_return", false, follow.at)
}
