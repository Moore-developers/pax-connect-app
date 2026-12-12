package singbox

import (
	"context"
	"crypto/tls"
	"pax-connect/daemon/internal/config"
)

// raceCurrentPath probes multiple 204 endpoints concurrently and returns as soon
// as the first endpoint passes, cancelling slower probes immediately.
func (r *CoreRuntime) raceCurrentPath(ctx context.Context, base *currentPathLease, targets []string, tlsOptions *tls.Config) config.CurrentPathResult {
	if len(targets) == 0 {
		return r.runCurrentPath(ctx, base, currentPathTarget, tlsOptions)
	}
	if len(targets) == 1 {
		return r.runCurrentPath(ctx, base, targets[0], tlsOptions)
	}
	raceCtx, cancel := context.WithCancel(ctx)
	defer cancel()

	results := make(chan config.CurrentPathResult, len(targets))
	for _, target := range targets {
		sub := &currentPathLease{
			ctx:      raceCtx,
			cancel:   cancel,
			request:  base.request,
			version:  base.version,
			session:  base.session,
			mixed:    base.mixed,
			expected: base.expected,
		}
		go func(url string, lease *currentPathLease) {
			results <- r.runCurrentPath(raceCtx, lease, url, tlsOptions)
		}(target, sub)
	}

	var best config.CurrentPathResult
	hasBest := false
	for i := 0; i < len(targets); i++ {
		res := <-results
		if res.State == "passed" {
			cancel()
			return res
		}
		// Fail-fast short-circuit on deterministic route/runtime errors so dead chain hops
		// or broken listeners fail in <400ms instead of waiting for slower sibling probes.
		if res.State == "failed" && isDeterministicRaceFailure(res.Cause) {
			cancel()
			return res
		}
		if !hasBest || (best.State != "failed" && res.State == "failed") || (best.State == "inconclusive" && res.State == "stale") {
			best = res
			hasBest = true
		}
	}
	return best
}

func isDeterministicRaceFailure(cause string) bool {
	switch cause {
	case "chain_front_unreachable", "mixed_listener_unreachable", "runtime_selection_mismatch":
		return true
	default:
		return false
	}
}
