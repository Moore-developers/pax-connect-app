package environment

import (
	"context"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"pax-connect/daemon/internal/measurement"
)

type steadyTarget struct {
	kind   string
	host   string
	url    string
	method string
	trace  bool
}

var steadyTargets = []steadyTarget{
	{kind: "steady_google", host: "www.google.com", url: "https://www.google.com/generate_204", method: http.MethodGet},
	{kind: "steady_github", host: "github.com", url: "https://github.com/robots.txt", method: http.MethodGet},
	{kind: "steady_cloudflare", host: "www.cloudflare.com", url: "https://www.cloudflare.com/cdn-cgi/trace", method: http.MethodGet, trace: true},
	{kind: "steady_claude", host: "claude.ai", url: "https://claude.ai/cdn-cgi/trace", method: http.MethodGet, trace: true},
	{kind: "steady_chatgpt", host: "chatgpt.com", url: "https://chatgpt.com/cdn-cgi/trace", method: http.MethodGet, trace: true},
	{kind: "steady_gemini", host: "gemini.google.com", url: "https://gemini.google.com/", method: http.MethodHead},
}

const steadySampleCount = 5

// steadyChecks runs 5 sequential keep-alive HTTP probes per target concurrently over
// the active system network path so the 6-site stability grid always has real
// handshake + reuse jitter samples even when single-route diagnostics are unavailable.
func steadyChecks(ctx context.Context, client measurement.Client) []Check {
	out := make([]Check, len(steadyTargets))
	var wg sync.WaitGroup
	wg.Add(len(steadyTargets))
	for i, target := range steadyTargets {
		go func(idx int, t steadyTarget) {
			defer wg.Done()
			out[idx] = probeSteadyTarget(ctx, client, t)
		}(i, target)
	}
	wg.Wait()
	return out
}

func probeSteadyTarget(ctx context.Context, client measurement.Client, target steadyTarget) Check {
	started := time.Now()
	check := Check{Kind: target.kind, Target: target.host, State: "failed", At: started}
	siteCtx, cancelSite := context.WithTimeout(ctx, 7*time.Second)
	defer cancelSite()

	samples := make([]int, 0, steadySampleCount)
	var edge string
	var lastStatus uint32
	var lastErr string
	validCount := 0

	for attempt := 0; attempt < steadySampleCount; attempt++ {
		if siteCtx.Err() != nil {
			break
		}
		perBudget := 2500 * time.Millisecond
		if attempt > 0 {
			perBudget = 1800 * time.Millisecond
		}
		reqCtx, cancelReq := context.WithTimeout(siteCtx, perBudget)
		req, err := http.NewRequestWithContext(reqCtx, target.method, target.url, nil)
		if err != nil {
			cancelReq()
			lastErr = probeError(err)
			samples = append(samples, 0)
			continue
		}
		req.Header.Set("User-Agent", "PaxConnect/1.0")
		t0 := time.Now()
		resp, err := client.Do(req)
		elapsedMS := int(max(1, time.Since(t0).Milliseconds()))
		if err != nil {
			cancelReq()
			lastErr = probeError(err)
			samples = append(samples, 0)
			continue
		}
		var body []byte
		if target.method != http.MethodHead {
			body, _ = io.ReadAll(io.LimitReader(resp.Body, 4096))
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 64*1024))
		}
		_ = resp.Body.Close()
		cancelReq()

		lastStatus = uint32(resp.StatusCode)
		if target.trace && edge == "" {
			edge = parseSteadyTraceColo(body)
		}
		blocked := resp.StatusCode == http.StatusForbidden
		if target.host == "gemini.google.com" && resp.StatusCode >= 300 && resp.StatusCode < 400 {
			loc := strings.ToLower(resp.Header.Get("Location"))
			if strings.Contains(loc, "unsupported") || strings.Contains(loc, "unavailable") || strings.Contains(loc, "/faq") {
				blocked = true
				lastErr = "target_region_blocked"
			}
		}
		if blocked {
			if lastErr == "" {
				lastErr = "target_http_403"
			}
			samples = append(samples, 0)
			// Don't burn remaining attempts on an explicit 403 / region block.
			break
		}
		if resp.StatusCode >= 200 && resp.StatusCode < 500 {
			samples = append(samples, elapsedMS)
			validCount++
		} else {
			lastErr = "probe_http_" + strconv.Itoa(resp.StatusCode)
			samples = append(samples, 0)
		}
	}

	check.HTTPStatus = lastStatus
	check.DurationMS = uint64(time.Since(started).Milliseconds())
	if len(samples) > 0 {
		parts := make([]string, len(samples))
		for i, v := range samples {
			parts[i] = strconv.Itoa(v)
		}
		val := "samples=" + strings.Join(parts, ",")
		if edge != "" {
			val = "edge=" + edge + ";" + val
		}
		check.Value = val
	}
	if validCount > 0 {
		check.State = "observed"
		return check
	}
	if lastErr == "" {
		lastErr = "probe_timeout"
	}
	check.ErrorCode = lastErr
	if lastErr == "probe_timeout" || lastErr == "target_connection_timeout" {
		check.State = "timeout"
	}
	return check
}

func parseSteadyTraceColo(body []byte) string {
	for _, line := range strings.Split(string(body), "\n") {
		if after, ok := strings.CutPrefix(strings.TrimSpace(line), "colo="); ok {
			if len(after) == 3 && after[0] >= 'A' && after[0] <= 'Z' && after[1] >= 'A' && after[1] <= 'Z' && after[2] >= 'A' && after[2] <= 'Z' {
				return after
			}
		}
	}
	return ""
}
