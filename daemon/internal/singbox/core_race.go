package singbox

import (
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/http"
	"sync"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/measurement"
)

const (
	candidateRaceTimeout  = 2500 * time.Millisecond
	candidateRaceMaxBatch = 4
)

func (r *CoreRuntime) registerRaceCancel(cancel context.CancelFunc) uint64 {
	r.raceMu.Lock()
	defer r.raceMu.Unlock()
	r.raceSeq++
	id := r.raceSeq
	if r.raceCancels == nil {
		r.raceCancels = map[uint64]context.CancelFunc{}
	}
	r.raceCancels[id] = cancel
	return id
}

func (r *CoreRuntime) unregisterRaceCancel(id uint64) {
	r.raceMu.Lock()
	delete(r.raceCancels, id)
	r.raceMu.Unlock()
}

func (r *CoreRuntime) cancelRaces() {
	r.raceMu.Lock()
	cancels := r.raceCancels
	r.raceCancels = nil
	r.raceMu.Unlock()
	for _, cancel := range cancels {
		cancel()
	}
}

// RaceCandidates concurrently probes up to candidateRaceMaxBatch frozen outbounds
// directly inside the running sing-box instance (zero extra Box/Registry allocations,
// zero loopback mixed proxy hops). Returns immediately when the first candidate
// answers HTTP 204 and cancels all slower sibling probes.
func (r *CoreRuntime) RaceCandidates(ctx context.Context, tags []string) (config.CandidateRaceResult, error) {
	out := config.CandidateRaceResult{
		PerTagLatency: map[string]time.Duration{},
		PerTagError:   map[string]string{},
	}
	if r == nil {
		return out, errors.New("core_not_started")
	}
	instance := r.current().Instance()
	if instance == nil || r.Status() != "STARTED" {
		return out, errors.New("core_not_started")
	}
	if len(tags) == 0 {
		return out, nil
	}
	if len(tags) > candidateRaceMaxBatch {
		tags = tags[:candidateRaceMaxBatch]
	}

	type targetOutbound struct {
		tag string
		out adapter.Outbound
	}
	targets := make([]targetOutbound, 0, len(tags))
	seen := make(map[string]bool, len(tags))
	outMgr := instance.Box().Outbound()
	for _, tag := range tags {
		if tag == "" || seen[tag] {
			continue
		}
		seen[tag] = true
		ob, ok := outMgr.Outbound(tag)
		if !ok || ob == nil {
			out.FailedTags = append(out.FailedTags, tag)
			out.PerTagError[tag] = "outbound_missing"
			continue
		}
		targets = append(targets, targetOutbound{tag: tag, out: ob})
	}
	if len(targets) == 0 {
		return out, nil
	}
	out.Probed = len(targets)

	probeURL := currentPathRaceTargets[0]
	if r.pathTarget != "" {
		probeURL = r.pathTarget
	}
	tlsOptions := r.pathTLS

	raceCtx, cancel := context.WithTimeout(ctx, candidateRaceTimeout)
	raceID := r.registerRaceCancel(cancel)

	type probeOutcome struct {
		tag     string
		ok      bool
		latency time.Duration
		errCode string
	}
	results := make(chan probeOutcome, len(targets))
	var wg sync.WaitGroup
	for _, item := range targets {
		wg.Add(1)
		go func(tag string, ob adapter.Outbound) {
			defer wg.Done()
			started := time.Now()
			ok, code := probeCandidateOutbound(raceCtx, ob, probeURL, tlsOptions)
			results <- probeOutcome{
				tag:     tag,
				ok:      ok,
				latency: time.Since(started),
				errCode: code,
			}
		}(item.tag, item.out)
	}

	go func() {
		wg.Wait()
		r.unregisterRaceCancel(raceID)
		cancel()
	}()

	for i := 0; i < len(targets); i++ {
		select {
		case res := <-results:
			if res.ok {
				out.WinningTag = res.tag
				out.Latency = res.latency
				out.PerTagLatency[res.tag] = res.latency
				cancel()
				return out, nil
			}
			out.FailedTags = append(out.FailedTags, res.tag)
			out.PerTagError[res.tag] = res.errCode
		case <-raceCtx.Done():
			cancel()
			return out, raceCtx.Err()
		}
	}
	cancel()
	return out, nil
}

func probeCandidateOutbound(ctx context.Context, out adapter.Outbound, target string, tlsOptions *tls.Config) (bool, string) {
	transport := measurementHTTPTransport(out)
	dial := transport.DialContext
	var dialMu sync.Mutex
	var dials sync.WaitGroup
	closing := false
	transport.DialContext = func(httpContext context.Context, network, address string) (net.Conn, error) {
		dialMu.Lock()
		if closing {
			dialMu.Unlock()
			return nil, context.Canceled
		}
		dials.Add(1)
		dialMu.Unlock()
		defer dials.Done()
		dialCtx, cancel := context.WithCancel(ctx)
		defer cancel()
		stop := context.AfterFunc(httpContext, cancel)
		defer stop()
		return dial(dialCtx, network, address)
	}
	transport.TLSClientConfig = tlsOptions
	transport.TLSHandshakeTimeout = 2 * time.Second
	transport.DisableKeepAlives = true
	transport.ForceAttemptHTTP2 = false
	transport.MaxConnsPerHost = 1
	defer func() {
		dialMu.Lock()
		closing = true
		dialMu.Unlock()
		transport.CloseIdleConnections()
		dials.Wait()
	}()

	client := &http.Client{
		Transport:     transport,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return false, "probe_invalid"
	}
	req.Header.Set("User-Agent", "PaxConnect-CandidateRace/1")
	resp, err := client.Do(req)
	if resp != nil {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 512))
		_ = resp.Body.Close()
	}
	if err == nil {
		if resp.StatusCode == http.StatusNoContent {
			return true, ""
		}
		return false, "target_http_unexpected"
	}
	if errors.Is(ctx.Err(), context.Canceled) {
		return false, "cancelled"
	}
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return false, "timeout"
	}
	failure := measurement.Classify(err, false)
	if failure.Code != "" {
		return false, failure.Code
	}
	return false, "probe_failed"
}
