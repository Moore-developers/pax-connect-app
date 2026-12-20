package singbox

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/daemon"
	"google.golang.org/grpc"
)

type connectionSnapshot struct {
	grpc.ServerStream
	ctx    context.Context
	events *daemon.ConnectionEvents
}

func (s *connectionSnapshot) Context() context.Context { return s.ctx }
func (s *connectionSnapshot) Send(e *daemon.ConnectionEvents) error {
	s.events = e
	return errors.New("snapshot complete")
}

const retiredSweepGrace = 5 * time.Second

// SelectRoute changes the native selector and closes only the old node's flows.
// Lifecycle and this method are serialized by the root RPC server.
func (r *CoreRuntime) SelectRoute(ctx context.Context, expected, target string) (string, bool, error) {
	instance := r.current().Instance()
	if instance == nil || r.Status() != "STARTED" {
		return "", false, errors.New("core_not_started")
	}
	outbound, ok := instance.Box().Outbound().Outbound("proxy")
	selector, okGroup := outbound.(adapter.OutboundGroup)
	if !ok || !okGroup {
		return "", false, errors.New("core_selector_unavailable")
	}
	old := selectedOutboundTag(selector)
	if !slices.Contains(selector.All(), target) {
		return old, false, errors.New("core_route_missing")
	}
	if old != target && old != expected {
		return old, false, errors.New("core_selection_stale")
	}
	if err := ctx.Err(); err != nil {
		return old, false, err
	}
	if old == target {
		err := r.closeRetired(ctx)
		return target, err == nil, err
	}
	if old != target {
		r.cancelCurrentPath(true)
		if _, err := r.current().SelectOutbound(ctx, &daemon.SelectOutboundRequest{GroupTag: "proxy", OutboundTag: target}); err != nil {
			return old, false, errors.New("core_selection_failed")
		}
		if r.blackhole != nil {
			r.blackhole.reset()
		}
		if r.retired == nil {
			r.retired = map[string]time.Time{}
		}
		now := time.Now()
		r.retired[old] = now
		// Also retire the front hop of a chain route so no orphaned detour flows linger.
		if front := r.pathDetours[old]; front != "" && front != target && front != r.pathDetours[target] {
			r.retired[front] = now
		}
		r.signalMaintain()
	}
	delete(r.retired, target)
	if front := r.pathDetours[target]; front != "" {
		delete(r.retired, front)
	}
	// Reset overseas DoH pools riding the main "proxy" selector so the first DNS
	// query after switching opens fresh HTTP/2 streams over the new node instead of
	// stalling 4s on half-open sockets, while keeping warm domestic/fixed DoH pools intact.
	if old != target && r.proxyDNS != nil {
		r.proxyDNS.resetProxy()
	}
	// Clear cached DNS answers for the new egress while preserving warm direct/fixed
	// DoH transports and the kernel socket-to-process attribution cache.
	instance.Box().DNSRouter().ClearCache()
	err := r.closeRetired(ctx)
	return target, err == nil, err
}

func (r *CoreRuntime) closeRetired(ctx context.Context) error {
	return r.closeRetiredAt(ctx, time.Now())
}

func (r *CoreRuntime) closeRetiredAt(ctx context.Context, now time.Time) error {
	if len(r.retired) == 0 || r.Status() != "STARTED" {
		return nil
	}
	connections, err := r.activeNativeConnections(ctx)
	if err != nil {
		return err
	}
	closedAny := false
	for _, c := range connections {
		if !r.retiredSelectorConnection(c) {
			continue
		}
		closedAny = true
		if _, err := r.current().CloseConnection(ctx, &daemon.CloseConnectionRequest{Id: c.Id}); err != nil {
			return errors.New("core_connections_pending")
		}
	}
	if !closedAny {
		for tag, at := range r.retired {
			if now.Sub(at) >= retiredSweepGrace {
				delete(r.retired, tag)
			}
		}
		return nil
	}
	for attempt := 0; attempt < 2; attempt++ {
		if attempt > 0 {
			timer := time.NewTimer(5 * time.Millisecond)
			select {
			case <-timer.C:
			case <-ctx.Done():
				timer.Stop()
				return ctx.Err()
			}
		}
		remaining, err := r.activeNativeConnections(ctx)
		if err != nil {
			return err
		}
		pending := false
		for _, c := range remaining {
			if r.retiredSelectorConnection(c) {
				pending = true
				break
			}
		}
		if !pending {
			return nil
		}
	}
	r.signalMaintain()
	return errors.New("core_connections_pending")
}

func (r *CoreRuntime) retiredSelectorConnection(c *daemon.Connection) bool {
	if c == nil || c.ClosedAt != 0 || !slices.Contains(c.ChainList, "proxy") {
		return false
	}
	if _, ok := r.retired[c.Outbound]; ok {
		return true
	}
	for _, tag := range c.ChainList {
		if _, ok := r.retired[tag]; ok {
			return true
		}
	}
	return false
}

func (r *CoreRuntime) signalMaintain() {
	if r == nil || r.maintainWake == nil {
		return
	}
	select {
	case r.maintainWake <- struct{}{}:
	default:
	}
}

// MaintainWake returns an event channel signaled whenever dirty byte buckets, retired flows,
// or passive blackhole detection require maintenance without periodic 1 Hz polling.
func (r *CoreRuntime) MaintainWake() <-chan struct{} {
	if r == nil {
		return nil
	}
	return r.maintainWake
}

// NextMaintainDelay computes the exact duration until the next time-bounded maintenance
// step (1s retired-flow sweep, 5s dirty byte bucket flush, or 15s fixed-route health probe),
// returning 0 when completely idle so the owner goroutine parks with zero timers.
func (r *CoreRuntime) NextMaintainDelay() time.Duration {
	if r == nil || r.current().Instance() == nil {
		return 0
	}
	var next time.Duration
	pick := func(d time.Duration) {
		if d > 0 && (next == 0 || d < next) {
			next = d
		}
	}
	if len(r.retired) > 0 {
		pick(r.retiredSweepDelay(time.Now()))
	}
	if r.observations != nil && r.observations.dirtyCount.Load() > 0 {
		pick(byteBucket)
	}
	if r.fixedHealth != nil && r.fixedHealth.active != nil {
		pick(time.Second)
	} else if r.fixed != nil && (len(r.fixed.tags) > 0 || len(r.fixed.blocked) > 0) {
		pick(fixedHealthInterval)
	}
	return next
}

// Maintain retires late-arriving old-node flows as well as already tracked ones.
// Called by the same root owner as lifecycle RPCs; no parallel lifecycle writer.
func (r *CoreRuntime) Maintain(ctx context.Context) {
	r.FlushExpiredSamples(time.Now())
	if len(r.retired) == 0 && r.current().Instance() == nil && !r.observations.collecting.Load() {
		r.physical = ""
		return
	}
	_ = r.closeRetired(ctx)
	instance := r.current().Instance()
	if instance == nil || r.Status() != "STARTED" {
		r.physical = ""
		return
	}
	monitor := instance.Box().Network().InterfaceMonitor()
	if monitor != nil {
		current := monitor.DefaultInterface()
		if current == nil || strings.HasPrefix(current.Name, "utun") || current.Name == "lo0" {
			r.fixedHealth.invalidate(r.pathVersion.Load())
			return
		}
		r.DefaultInterfaceChanged(current.Name, current.Index)
	}
	// A gateway/Wi-Fi change can retain en0. Invalidate old verdicts and reset
	// stale connections/DoH transports even when the interface name did not change.
	network := instance.Box().Network().NetworkEnvironment()
	if network != r.fixedNetwork {
		previous := r.fixedNetwork
		r.fixedHealth.invalidate(r.pathVersion.Load())
		r.fixedNetwork = network
		if previous != 0 && !r.fixedPaused {
			_ = r.ResetNetworkState(ctx, "network_env_changed", false)
		}
	}
	if r.blackhole != nil && r.blackhole.consumeReset() && !r.fixedPaused {
		r.handlePassiveBlackhole(ctx)
	}
	r.maintainFixedRoutes(ctx)
}

func (r *CoreRuntime) retiredSweepDelay(now time.Time) time.Duration {
	var newest time.Time
	for _, at := range r.retired {
		if at.After(newest) {
			newest = at
		}
	}
	if newest.IsZero() {
		return time.Second
	}
	age := now.Sub(newest)
	switch {
	case age < 500*time.Millisecond:
		return 150 * time.Millisecond
	case age < 1500*time.Millisecond:
		return 400 * time.Millisecond
	default:
		return time.Second
	}
}

// SetBlackholeHandler registers a callback invoked when the passive blackhole
// guard detects rapid consecutive main-proxy failures, letting the controller
// distinguish proxy-node death from physical network blackholes without killing
// in-flight probes or healthy direct/fixed connections.
func (r *CoreRuntime) SetBlackholeHandler(fn func(routeTag string, directHealthy bool)) {
	if r == nil {
		return
	}
	if fn == nil {
		r.onBlackhole.Store(nil)
		return
	}
	r.onBlackhole.Store(&fn)
}

func (r *CoreRuntime) handlePassiveBlackhole(ctx context.Context) {
	now := time.Now()
	directOK := r.observations != nil && r.observations.directHealthy(now)
	handlerPtr := r.onBlackhole.Load()
	if handlerPtr != nil {
		tag := r.SelectedTag()
		handler := *handlerPtr
		if directOK {
			// Direct traffic is healthy: the proxy node itself is dead. Escalate
			// directly to controller failover without nuking direct/fixed flows
			// or cancelling in-flight currentPathCheck probes.
			go handler(tag, true)
			return
		}
		// Direct health is unconfirmed/failing too: only run Level-0 reset when
		// no currentPathCheck probe is actively diagnosing, avoiding probe churn.
		r.pathMu.Lock()
		probeRunning := r.pathLease != nil
		r.pathMu.Unlock()
		if !probeRunning {
			_ = r.ResetNetworkState(ctx, "passive_blackhole", false)
		}
		go handler(tag, false)
		return
	}
	_ = r.ResetNetworkState(ctx, "passive_blackhole", false)
}

// HandleKernelNetworkChange is called by pax-core's native SCDynamicStore watcher
// on IPv4/IPv6/DNS/Link changes for sub-second data-plane reset.
func (r *CoreRuntime) HandleKernelNetworkChange(ctx context.Context) {
	if r.fixedPaused || r.Status() != "STARTED" {
		return
	}
	_ = r.ResetNetworkState(ctx, "kernel_network_change", false)
}

// SetPaused forwards device state without constructing or reviving an instance.
func (r *CoreRuntime) SetPaused(paused bool) error {
	r.cancelCurrentPath(true)
	r.fixedPaused = paused
	instance := r.current().Instance()
	if instance == nil || r.Status() != "STARTED" {
		return nil
	}
	manager := instance.PauseManager()
	if manager == nil {
		return errors.New("core_pause_unavailable")
	}
	if paused {
		manager.DevicePause()
		// Proactively close active sockets before sleep so wake never inherits
		// half-open TCP/QUIC/DoH connections from the pre-sleep network.
		_, _ = r.current().CloseAllConnections(context.Background(), nil)
		return nil
	}
	manager.DeviceWake()
	return r.ResetNetworkState(context.Background(), "wake", true)
}

// NetworkChanged executes Level-0 network reset after a physical path change.
func (r *CoreRuntime) NetworkChanged() {
	_ = r.ResetNetworkState(context.Background(), "interface_changed", false)
}

// SelectedTag reads the actual upstream group, not persisted selector cache.
func (r *CoreRuntime) SelectedTag() string {
	instance := r.current().Instance()
	if instance == nil {
		return ""
	}
	out, ok := instance.Box().Outbound().Outbound("proxy")
	if !ok {
		return ""
	}
	if group, ok := out.(adapter.OutboundGroup); ok {
		return selectedOutboundTag(group)
	}
	return ""
}

func selectedOutboundTag(group adapter.OutboundGroup) string {
	if sel := group.Selected(""); sel != nil {
		return sel.Tag()
	}
	if sel := group.Selected("tcp"); sel != nil {
		return sel.Tag()
	}
	return ""
}

// DefaultInterfaceChanged accepts physical-interface facts from the native
// monitor. TUN/self events and unavailable samples do not replace its baseline.
func (r *CoreRuntime) DefaultInterfaceChanged(name string, index int) {
	if name == "" || index <= 0 || strings.HasPrefix(name, "utun") || name == "lo0" {
		return
	}
	path := fmt.Sprintf("%s:%d", name, index)
	if r.physical != "" && r.physical != path {
		r.NetworkChanged()
	}
	r.physical = path
}
