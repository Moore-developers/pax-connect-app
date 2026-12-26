package measurement

import (
	"context"
	"io"
	"net/http"
	"net/netip"
	"strconv"
	"time"
)

const networkReportLimit = 500 * 1024

var diagnosticOnlyProviders = []exitProvider{
	{id: "internetdb", endpoint: "https://internetdb.shodan.io/", slots: 2},
	{id: "db-ip", endpoint: "https://api.db-ip.com/v2/free/", slots: 1, daily: 500},
	{id: "ip2location.io", endpoint: "https://api.ip2location.io/", slots: 1, daily: 1000, utcDay: true},
	{id: "proxycheck.io", endpoint: "https://proxycheck.io/v3/", slots: 1, daily: 100},
	{id: "iplocate", endpoint: "https://www.iplocate.io/api/lookup/", slots: 1},
	{id: "ripestat", endpoint: "https://stat.ripe.net/data/network-info/data.json", slots: 1},
	{id: "ripestat-rir", endpoint: "https://stat.ripe.net/data/rir-stats-country/data.json", slots: 1},
}

func diagnosticProvider(id string) (exitProvider, bool) {
	for _, p := range exitProviders {
		if p.id == id {
			return p, true
		}
	}
	for _, p := range diagnosticOnlyProviders {
		if p.id == id {
			return p, true
		}
	}
	return exitProvider{}, false
}

type intelligenceResult struct {
	report  NetworkDiagnosticReport
	attempt NetworkDiagnosticProvider
}

func cloneIntelligenceResult(in intelligenceResult) intelligenceResult {
	out := in
	out.attempt.Capabilities = append([]string(nil), in.attempt.Capabilities...)
	out.attempt.FallbackFor = append([]string(nil), in.attempt.FallbackFor...)
	out.report.Sources = append([]NetworkDiagnosticSource(nil), in.report.Sources...)
	out.report.Facts = append([]NetworkDiagnosticFact(nil), in.report.Facts...)
	return out
}

func isCacheableIntelligence(state string) bool {
	return state == "observed" || state == "not_indexed" || state == "unsupported"
}

// fetchIntelligenceCached deduplicates concurrent same-(provider, ip) lookups across
// environment and route diagnostics (singleflight) and serves verified results from a
// 5-minute in-process TTL cache without re-spending free-tier provider quotas.
func (q *ExitLookup) fetchIntelligenceCached(ctx context.Context, client Client, id, ip, scope string) intelligenceResult {
	key := id + "|" + ip
	now := q.now()
	q.mu.Lock()
	if q.intelCache != nil {
		if entry, ok := q.intelCache[key]; ok && now.Sub(entry.at) < intelCacheTTL {
			q.mu.Unlock()
			cached := cloneIntelligenceResult(entry.result)
			cached.attempt.Duration = 0
			return cached
		}
	}
	if q.intelFlights != nil {
		if flight := q.intelFlights[key]; flight != nil {
			q.mu.Unlock()
			select {
			case <-ctx.Done():
				code := "provider_timeout"
				if ctx.Err() == context.Canceled {
					code = "operation_cancelled"
				}
				return intelligenceResult{
					report:  NetworkDiagnosticReport{ProviderError: code},
					attempt: NetworkDiagnosticProvider{ID: id, QueryIP: ip, State: "failed", ErrorCode: code, At: q.now()},
				}
			case <-flight.done:
				return cloneIntelligenceResult(flight.result)
			}
		}
	}
	flight := &intelFlight{done: make(chan struct{})}
	if q.intelFlights == nil {
		q.intelFlights = map[string]*intelFlight{}
	}
	q.intelFlights[key] = flight
	q.mu.Unlock()

	res := q.fetchIntelligence(ctx, client, id, ip, scope)
	flight.result = res

	q.mu.Lock()
	delete(q.intelFlights, key)
	if isCacheableIntelligence(res.attempt.State) && ctx.Err() == nil {
		if q.intelCache == nil {
			q.intelCache = map[string]intelCacheEntry{}
		}
		if len(q.intelCache) >= 256 {
			cutoff := q.now()
			for k, v := range q.intelCache {
				if cutoff.Sub(v.at) >= intelCacheTTL {
					delete(q.intelCache, k)
				}
			}
			if len(q.intelCache) >= 256 {
				var oldestKey string
				var oldestAt time.Time
				for k, v := range q.intelCache {
					if oldestKey == "" || v.at.Before(oldestAt) {
						oldestKey, oldestAt = k, v.at
					}
				}
				if oldestKey != "" {
					delete(q.intelCache, oldestKey)
				}
			}
		}
		q.intelCache[key] = intelCacheEntry{result: cloneIntelligenceResult(res), at: q.now()}
	}
	q.mu.Unlock()
	close(flight.done)
	return res
}

// fetchIntelligence shares admission, quotas and cooldowns with exit observation.
// Exact-IP lookups never teach the quota owner that the queried IP is the caller.
func (q *ExitLookup) fetchIntelligence(ctx context.Context, client Client, id, ip, scope string) intelligenceResult {
	bounded, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	addr := netip.MustParseAddr(ip) // validated by DiagnoseIP
	family := "ipv4"
	if addr.Is6() {
		family = "ipv6"
	}
	result := intelligenceResult{attempt: NetworkDiagnosticProvider{ID: id, QueryIP: ip, Family: family, At: time.Now(), State: "failed"}}
	started := time.Now()
	w := &exitWaiter{provider: id, scope: scope, tried: map[string]bool{}}
	lease, code := q.acquire(bounded, w, false)
	if code != "" {
		result.attempt.ErrorCode = code
		result.report.ProviderError = code
		result.attempt.Duration = time.Since(started)
		return result
	}
	p := lease.provider
	target := providerTarget(p, ip)
	if isRouteComparison(id) || id == "ripestat-rir" {
		target = comparisonTarget(p, ip)
	}
	if id == "internetdb" {
		target = p.endpoint + ip
	}
	req, _ := http.NewRequestWithContext(bounded, http.MethodGet, target, nil)
	req.Header.Set("User-Agent", "PaxConnect/1.0")
	req.Header.Set("Accept", "application/json")
	response, err := client.Do(req)
	status := 0
	var retry time.Duration
	var body []byte
	if err != nil {
		code = Classify(err, false).Code
	} else {
		status = response.StatusCode
		retry = retryDuration(response.Header.Get("Retry-After"), q.now())
		body, err = io.ReadAll(io.LimitReader(response.Body, networkReportLimit+1))
		_ = response.Body.Close()
		switch {
		case err != nil:
			code = Classify(err, false).Code
		case len(body) > networkReportLimit:
			code = "provider_response_invalid"
		case status == http.StatusNotFound && id == "internetdb":
			result.attempt.State = "not_indexed"
			result.attempt.Capabilities = []string{"exposure"}
		case id == "ip2location.io" && status == http.StatusUnauthorized && ip2LocationQuotaExceeded(body):
			retry = nextUTCDay(q.now())
			code = "exit_rate_limited"
		case status != http.StatusOK:
			code = "provider_http_" + strconv.Itoa(status)
		default:
			if businessStatus, wait, businessCode := providerBusinessError(id, body, q.now()); businessCode != "" {
				status, retry, code = businessStatus, wait, businessCode
			} else {
				result.report = parseIntelligence(id, body, addr)
				code = result.report.ProviderError
				if code == "" {
					result.attempt.State = "observed"
				}
			}
		}
	}
	if bounded.Err() != nil {
		code = "provider_timeout"
		if ctx.Err() == context.Canceled {
			code = "operation_cancelled"
		}
		result.attempt.State = "failed"
	}
	// Provider authentication is global, while 403 remains path-specific.
	finishCode, finishStatus := code, status
	if code == "exit_rate_limited" {
		finishStatus = http.StatusTooManyRequests
	}
	if code == "provider_response_invalid" || code == "provider_ip_mismatch" {
		finishCode = "exit_response_invalid"
	}
	q.finish(lease, scope, ExitResult{}, finishCode, finishStatus, retry, ctx.Err() != nil)
	result.attempt.ErrorCode = code
	if result.attempt.State == "observed" && isRouteComparison(id) {
		setComparisonCapabilities(&result)
	}
	result.report.ProviderError = code
	result.attempt.HTTPStatus = status
	result.attempt.Duration = time.Since(started)
	return result
}
