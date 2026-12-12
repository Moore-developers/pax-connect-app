package controller

import (
	"context"
	"encoding/json"
	"errors"
	"sort"
	"sync"
	"sync/atomic"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"
	paxv1 "pax-connect/daemon/gen/proto/paxv1"
	cf "pax-connect/daemon/internal/cfoptimizer"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
)

// validateAllCF runs a 128-way daemon-native batch validation over all given IPs
// (preserving caller's ascending Edge-RTT order), with dynamic P50 dead-IP cutoff,
// O(1) in-memory merging, 5-minute proof caching, and a single disk save at finish.
func (c *Controller) validateAllCF(ctx context.Context, physical network.Physical, ips []string, progress func(cf.Progress)) error {
	if c.tester == nil || len(ips) == 0 {
		return errors.New("cf_probe_unavailable")
	}
	c.cf.mu.Lock()
	var activeRoute *config.RouteConfig
	if c.cf.workspace != nil && c.cf.workspace.activeRoute != nil {
		cp := *c.cf.workspace.activeRoute
		activeRoute = &cp
	}
	c.cf.mu.Unlock()
	if activeRoute == nil {
		return errors.New("route_stale")
	}
	baseRoute := *activeRoute
	baseDoc, baseResolved, baseExtra, hasTemplate := cfProofPrefix(baseRoute)
	if !hasTemplate {
		return errors.New("route_invalid")
	}
	var baseFrontDoc map[string]any
	if baseRoute.Front != nil {
		if json.Unmarshal(baseRoute.Front.Document, &baseFrontDoc) == nil {
			baseFrontDoc["bind_interface"] = physical.Name
		}
	}

	fast, hasFast := c.tester.(fastRouteVerifier)
	workers := min(128, len(ips))
	jobs := make(chan string, min(256, len(ips)))
	go func() {
		defer close(jobs)
		for _, ip := range ips {
			select {
			case jobs <- ip:
			case <-ctx.Done():
				return
			}
		}
	}()

	var completed atomic.Int32
	var sampleMu sync.Mutex
	var rttSamples []time.Duration
	var curTimeout atomic.Int64
	curTimeout.Store(int64(2500 * time.Millisecond))

	updateTimeout := func(d time.Duration) {
		sampleMu.Lock()
		defer sampleMu.Unlock()
		if len(rttSamples) >= 64 {
			return
		}
		rttSamples = append(rttSamples, d)
		if len(rttSamples) == 16 || len(rttSamples) == 32 || len(rttSamples) == 64 {
			cp := append([]time.Duration(nil), rttSamples...)
			sort.Slice(cp, func(i, j int) bool { return cp[i] < cp[j] })
			p50 := cp[len(cp)/2]
			cut := time.Duration(float64(p50) * 3.0)
			if cut < 1200*time.Millisecond {
				cut = 1200 * time.Millisecond
			}
			if cut > 2200*time.Millisecond {
				cut = 2200 * time.Millisecond
			}
			curTimeout.Store(int64(cut))
		}
	}

	progress(cf.Progress{Phase: "validate_all", Completed: 0, Total: len(ips)})

	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for ip := range jobs {
				if ctx.Err() != nil {
					return
				}
				p := baseRoute
				doc := make(map[string]any, len(baseDoc)+2)
				for k, v := range baseDoc {
					doc[k] = v
				}
				doc["server"] = ip
				if p.Front == nil {
					doc["bind_interface"] = physical.Name
				}
				p.Server = ip
				p.Document, _ = json.Marshal(doc)
				if p.Front != nil && baseFrontDoc != nil {
					front := *p.Front
					front.Document, _ = json.Marshal(baseFrontDoc)
					p.Front = &front
				}
				p = bindRouteNetwork(p, physical)
				if err := config.ValidateAddressFamily(p); err != nil {
					continue
				}

				timeout := time.Duration(curTimeout.Load())
				bounded, cancel := context.WithTimeout(ctx, timeout)
				var duration time.Duration
				var probeErr error
				if hasFast {
					duration, probeErr = fast.FastVerifyRoute(bounded, p)
				} else {
					duration, probeErr = c.tester.TestRoute(bounded, p)
				}
				cancel()
				if ctx.Err() != nil {
					return
				}

				now := time.Now()
				key := cfProofKeyWithTemplate(baseRoute, baseDoc, baseResolved, baseExtra, ip, physical.Epoch)
				sample := cf.Sample{Attempt: now, Rounds: 1}
				val := &paxv1.CFCandidate{Ip: ip, Source: "validated", Network: physical.Epoch, At: timestamppb.New(now)}
				if probeErr != nil {
					code := testErrorCode(probeErr, bounded).Error()
					sample.Error = code
					val.Error = &paxv1.ProductError{Code: code}
				} else {
					ms := float64(duration) / float64(time.Millisecond)
					if ms <= 0 {
						ms = 1
					}
					sample.Value = ms
					sample.At = now
					val.LatencyMs = uint32(duration.Milliseconds())
					if val.LatencyMs == 0 {
						val.LatencyMs = 1
					}
					updateTimeout(duration)
				}

				c.cf.mu.Lock()
				if c.cf.workspace != nil {
					c.cf.workspace.document.Merge(cf.Record{
						IP:            ip,
						Prefix:        cf.Prefix(ip),
						Network:       physical.Epoch,
						Validation:    sample,
						ValidationKey: key,
					}, now)
					if sample.Error == "" && key != "" {
						if len(c.cf.workspace.proofs) >= 1200 {
							c.cf.workspace.proofs = map[string]time.Time{}
						}
						c.cf.workspace.proofs[key] = now
					}
				}
				if sample.Error == "" {
					if len(c.cf.cache) >= 1200 {
						c.cf.cache = map[string]*paxv1.CFCandidate{}
					}
					c.cf.cache[ip] = val
				}
				c.cf.mu.Unlock()

				done := int(completed.Add(1))
				if done == len(ips) || done%8 == 0 {
					progress(cf.Progress{Phase: "validate_all", Completed: done, Total: len(ips)})
				}
			}
		}()
	}
	wg.Wait()
	progress(cf.Progress{Phase: "validate_all", Completed: int(completed.Load()), Total: len(ips)})
	return ctx.Err()
}
