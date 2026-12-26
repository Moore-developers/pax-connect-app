package measurement

import (
	"context"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// NetworkDiagnosticSource is one provider's own geolocation evidence.
type NetworkDiagnosticSource struct{ Name, Country, City, ASN, Org, ProviderDate, ProviderID string }

// NetworkDiagnosticFact is an attributed, bounded third-party observation.
type NetworkDiagnosticFact struct{ Group, Label, Value, Source, State, ProviderID string }

// NetworkDiagnosticProvider preserves an exact-IP attempt and its acquisition channel.
type NetworkDiagnosticProvider struct {
	ID, QueryIP, Family, State, ErrorCode, FallbackReason string
	Capabilities, FallbackFor                             []string
	HTTPStatus                                            int
	Duration                                              time.Duration
	At                                                    time.Time
}

// NetworkDiagnosticProbe records one actual request, including non-success HTTP responses.
type NetworkDiagnosticProbe struct {
	Target                     string
	Attempt, HTTPStatus        int
	Duration                   time.Duration
	ErrorCode                  string
	ExpectedResponse           bool
	At                         time.Time
	State, Stage, RedirectHost string
	EdgeCode                   string
}

// NetworkDiagnosticReport contains no credentials, headers or upstream JSON.
type NetworkDiagnosticReport struct {
	Score                                    *int
	ScoreModel                               string
	ScoreCeiling                             int
	IPType, Timezone, Country, ProviderError string
	IntelAnswered, IntelTotal                int
	Sources                                  []NetworkDiagnosticSource
	Facts                                    []NetworkDiagnosticFact
	Probes                                   []NetworkDiagnosticProbe
	Providers                                []NetworkDiagnosticProvider
}

type diagnosticTarget struct {
	url    string
	count  int
	method string
}

func diagnosticTargets(mode string) []diagnosticTarget {
	services := []diagnosticTarget{
		{url: "https://api.openai.com/v1/models", count: 1},
		{url: "https://api.anthropic.com/v1/models", count: 1},
		{url: "https://generativelanguage.googleapis.com/v1beta/models", count: 1},
	}
	if mode == "services" {
		return services
	}
	if mode == "full" {
		return append([]diagnosticTarget{
			{url: "https://www.google.com/generate_204", count: 5},
			{url: "https://github.com/robots.txt", count: 5},
			{url: "https://www.cloudflare.com/cdn-cgi/trace", count: 5},
			{url: "https://claude.ai/cdn-cgi/trace", count: 5},
			{url: "https://chatgpt.com/cdn-cgi/trace", count: 5},
			{url: "https://gemini.google.com/", count: 5, method: http.MethodHead},
		}, services...)
	}
	targets := []diagnosticTarget{{url: "https://www.google.com/generate_204", count: 5}, {url: "https://www.cloudflare.com/cdn-cgi/trace", count: 5}}
	return append(targets, services[1])
}

// DiagnoseNetwork probes only fixed public endpoints through the injected route client.
// Workers write separate result slots; cancellation is joined before returning.
func DiagnoseNetwork(ctx context.Context, client Client, mode string) NetworkDiagnosticReport {
	targets := diagnosticTargets(mode)
	total := 0
	for _, target := range targets {
		total += target.count
	}
	var completed atomic.Int32
	ObserveDiagnostic(ctx, DiagnosticProgress{ProbesTotal: total})
	results := make([][]NetworkDiagnosticProbe, len(targets))
	var workers sync.WaitGroup
	// Each target owns a distinct host; run all targets concurrently in one wave.
	slots := make(chan struct{}, max(3, len(targets)))
	for i, target := range targets {
		workers.Add(1)
		go func(i int, target diagnosticTarget) {
			defer workers.Done()
			acquired := false
			select {
			case slots <- struct{}{}:
				acquired = true
			case <-ctx.Done():
			}
			// Even a cancelled queue slot produces evidence for every intended request.
			if acquired {
				defer func() { <-slots }()
			}
			for attempt := 1; attempt <= target.count; attempt++ {
				if ctx.Err() != nil {
					state, code := "cancelled", "diagnostic_cancelled"
					if ctx.Err() == context.DeadlineExceeded {
						state, code = "not_started", "diagnostic_budget_exhausted"
					}
					results[i] = append(results[i], NetworkDiagnosticProbe{Target: target.url, Attempt: attempt, At: time.Now(), State: state, Stage: "budget", ErrorCode: code})
					ObserveDiagnostic(ctx, DiagnosticProgress{ProbesCompleted: int(completed.Add(1)), ProbesTotal: total})
					continue
				}
				results[i] = append(results[i], diagnosticRequest(ctx, client, target, attempt))
				ObserveDiagnostic(ctx, DiagnosticProgress{ProbesCompleted: int(completed.Add(1)), ProbesTotal: total})
			}
		}(i, target)
	}
	workers.Wait()
	var report NetworkDiagnosticReport
	for _, samples := range results {
		report.Probes = append(report.Probes, samples...)
	}
	return report
}

func diagnosticRequest(ctx context.Context, client Client, target diagnosticTarget, attempt int) NetworkDiagnosticProbe {
	bounded, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	method := target.method
	if method == "" {
		method = http.MethodGet
	}
	sample := NetworkDiagnosticProbe{Target: target.url, Attempt: attempt, At: time.Now(), State: "failed", Stage: "connection"}
	request, err := http.NewRequestWithContext(bounded, method, target.url, nil)
	if err != nil {
		sample.ErrorCode = "test_target_invalid"
		return sample
	}
	request.Header.Set("User-Agent", "PaxConnect/1.0")
	started := time.Now()
	response, err := client.Do(request)
	sample.Duration = time.Since(started)
	if err != nil {
		failure := Classify(err, false)
		sample.ErrorCode = failure.Code
		if strings.Contains(failure.Code, "dns_") {
			sample.Stage = "dns"
		}
		if strings.Contains(failure.Code, "tls_") {
			sample.Stage = "tls"
		}
		if ctx.Err() == context.Canceled {
			sample.State = "cancelled"
			sample.ErrorCode = "diagnostic_cancelled"
		}
		return sample
	}
	sample.HTTPStatus = response.StatusCode
	sample.State = "responded"
	sample.Stage = "response"
	redirectLocation := ""
	if response.StatusCode >= 300 && response.StatusCode < 400 {
		redirectLocation = response.Header.Get("Location")
		if location, err := url.Parse(redirectLocation); err == nil {
			sample.RedirectHost = diagnosticText(location.Hostname())
		}
	}
	var body []byte
	if method != http.MethodHead {
		body, _ = io.ReadAll(io.LimitReader(response.Body, 4096))
		// Drain up to 64 KiB so small/medium HTTP/1.1 bodies still reuse connections.
		_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 64*1024))
	}
	_ = response.Body.Close()
	if strings.HasSuffix(target.url, "/cdn-cgi/trace") {
		sample.EdgeCode = parseTraceColo(body)
	}
	sample.ExpectedResponse = response.StatusCode >= 200 && response.StatusCode < 400
	if response.StatusCode >= 400 {
		sample.ErrorCode = "target_http_" + strconv.Itoa(response.StatusCode)
	}
	if strings.Contains(target.url, "gemini.google.com") && response.StatusCode >= 300 && response.StatusCode < 400 {
		lower := strings.ToLower(redirectLocation)
		if strings.Contains(lower, "unsupported") || strings.Contains(lower, "unavailable") || strings.Contains(lower, "/faq") {
			sample.ExpectedResponse = false
			sample.ErrorCode = "target_region_blocked"
		}
	}
	if strings.Contains(target.url, "generativelanguage.googleapis.com") && response.StatusCode == http.StatusForbidden {
		lower := strings.ToLower(string(body))
		if strings.Contains(lower, "location is not supported") || strings.Contains(lower, "failed_precondition") {
			sample.ErrorCode = "target_region_blocked"
		} else if strings.Contains(lower, "permission_denied") || strings.Contains(lower, "access_denied") || strings.Contains(lower, "api_key") || strings.Contains(lower, "unregistered") {
			sample.ErrorCode = "target_api_auth_required"
		}
	}
	return sample
}

func parseTraceColo(body []byte) string {
	for _, line := range strings.Split(string(body), "\n") {
		if after, ok := strings.CutPrefix(strings.TrimSpace(line), "colo="); ok {
			if len(after) == 3 && after[0] >= 'A' && after[0] <= 'Z' && after[1] >= 'A' && after[1] <= 'Z' && after[2] >= 'A' && after[2] <= 'Z' {
				return after
			}
		}
	}
	return ""
}
