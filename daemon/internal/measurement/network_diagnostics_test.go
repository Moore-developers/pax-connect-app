package measurement

import (
	"context"
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type diagnosticTestClient func(*http.Request) (*http.Response, error)

func (f diagnosticTestClient) Do(r *http.Request) (*http.Response, error) { return f(r) }

func TestNetworkProbeResponsesAndCancellation(t *testing.T) {
	t.Parallel()
	client := diagnosticTestClient(func(r *http.Request) (*http.Response, error) {
		code := 200
		if strings.Contains(r.URL.Host, "api.") {
			code = 401
		}
		return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(""))}, nil
	})
	r := DiagnoseNetwork(context.Background(), client, "services")
	if len(r.Probes) != 3 {
		t.Fatal(r)
	}
	for _, p := range r.Probes {
		if p.Target != "https://api.anthropic.com/v1/models" && p.Target != "https://api.openai.com/v1/models" && p.Target != "https://generativelanguage.googleapis.com/v1beta/models" {
			t.Fatalf("service recheck requested a non-API target: %s", p.Target)
		}
		if p.HTTPStatus == 401 && p.ExpectedResponse {
			t.Fatal("authentication response is not service permission", p)
		}
	}
	var calls atomic.Int32
	stopped := diagnosticTestClient(func(r *http.Request) (*http.Response, error) {
		calls.Add(1)
		<-r.Context().Done()
		return nil, r.Context().Err()
	})
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	v := DiagnoseNetwork(ctx, stopped, "quick")
	if len(v.Probes) != 11 || calls.Load() != 0 {
		t.Fatal("cancelled work must not become failures", v)
	}
}

func TestNetworkProbeProgressPrecedesFinalResult(t *testing.T) {
	t.Parallel()
	updates := make(chan DiagnosticProgress, 64)
	ctx, cancel := context.WithCancel(WithDiagnosticObserver(context.Background(), func(p DiagnosticProgress) { updates <- p }))
	defer cancel()
	permit := make(chan struct{}, 1)
	client := diagnosticTestClient(func(r *http.Request) (*http.Response, error) {
		select {
		case <-permit:
			return &http.Response{StatusCode: 503, Body: io.NopCloser(strings.NewReader(""))}, nil
		case <-r.Context().Done():
			return nil, r.Context().Err()
		}
	})
	done := make(chan NetworkDiagnosticReport, 1)
	go func() { done <- DiagnoseNetwork(ctx, client, "services") }()
	permit <- struct{}{}
	for {
		select {
		case update := <-updates:
			if update.ProbesTotal != 3 {
				t.Fatal(update)
			}
			if update.ProbesCompleted == 1 {
				goto observed
			}
		case <-time.After(time.Second):
			t.Fatal("no progress before final result")
		}
	}
observed:
	select {
	case <-done:
		t.Fatal("published only after final result")
	default:
	}
	cancel()
	var result NetworkDiagnosticReport
	select {
	case result = <-done:
	case <-time.After(time.Second):
		t.Fatal("cancel did not join")
	}
	if len(result.Probes) != 3 {
		t.Fatal(len(result.Probes))
	}
	maxCompleted := 0
	for len(updates) > 0 {
		maxCompleted = max(maxCompleted, (<-updates).ProbesCompleted)
	}
	if maxCompleted != 3 {
		t.Fatal("settled count excludes failed/cancelled requests", maxCompleted)
	}
}
func TestNetworkProviderBodyAndRouteBoundEndpoint(t *testing.T) {
	t.Parallel()
	var address string
	c := diagnosticTestClient(func(r *http.Request) (*http.Response, error) {
		address = r.URL.String()
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(strings.Repeat("x", networkReportLimit+1)))}, nil
	})
	v := NewExitLookup().fetchIntelligence(context.Background(), c, "ipwho.is", "203.0.113.24", "test").report
	if address != "https://ipwho.is/203.0.113.24" || v.ProviderError != "provider_response_invalid" {
		t.Fatal(address, v)
	}
}

func TestNetworkFullCoversServicesAndBudgetEvidence(t *testing.T) {
	t.Parallel()
	var geminiMethod atomic.Value
	client := diagnosticTestClient(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host == "gemini.google.com" {
			geminiMethod.Store(r.Method)
		}
		if strings.HasSuffix(r.URL.Path, "/cdn-cgi/trace") {
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader("ip=45.78.102.16\ncolo=LAX\n"))}, nil
		}
		return &http.Response{StatusCode: 302, Header: http.Header{"Location": {"https://user:password@login.example/path?secret=1"}}, Body: io.NopCloser(strings.NewReader(""))}, nil
	})
	full := DiagnoseNetwork(context.Background(), client, "full")
	hosts := map[string]bool{}
	edges := 0
	for _, p := range full.Probes {
		hosts[p.Target] = true
		if p.State != "responded" {
			t.Fatalf("missing response evidence: %+v", p)
		}
		if strings.HasSuffix(p.Target, "/cdn-cgi/trace") {
			if p.EdgeCode != "LAX" {
				t.Fatalf("expected LAX edge code for trace target: %+v", p)
			}
			edges++
		} else if p.RedirectHost != "login.example" {
			t.Fatalf("missing sanitized redirect host: %+v", p)
		}
	}
	if len(full.Probes) != 33 || len(hosts) != 9 || edges != 15 {
		t.Fatalf("incomplete full capture: %d probes/%d targets/%d edges", len(full.Probes), len(hosts), edges)
	}
	if geminiMethod.Load() != http.MethodHead {
		t.Fatalf("expected HEAD for gemini.google.com steady probe, got %v", geminiMethod.Load())
	}
	ctx, cancel := context.WithDeadline(context.Background(), time.Now().Add(-time.Second))
	defer cancel()
	result := DiagnoseNetwork(ctx, client, "services")
	if len(result.Probes) != 3 {
		t.Fatal("missing queued targets", len(result.Probes))
	}
	for _, p := range result.Probes {
		if p.State != "not_started" || p.ErrorCode != "diagnostic_budget_exhausted" {
			t.Fatalf("misreported budget as network failure: %+v", p)
		}
	}
}

func TestNetworkProbeClassifiesGeminiAPIAndRegionBlock(t *testing.T) {
	t.Parallel()
	authClient := diagnosticTestClient(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 403, Body: io.NopCloser(strings.NewReader(`{"error":{"status":"PERMISSION_DENIED","reason":"ACCESS_DENIED"}}`))}, nil
	})
	p := diagnosticRequest(context.Background(), authClient, diagnosticTarget{url: "https://generativelanguage.googleapis.com/v1beta/models", count: 1}, 1)
	if p.ErrorCode != "target_api_auth_required" {
		t.Fatalf("expected target_api_auth_required, got %+v", p)
	}
	geoClient := diagnosticTestClient(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 403, Body: io.NopCloser(strings.NewReader(`{"error":{"status":"FAILED_PRECONDITION","message":"User location is not supported for the API use."}}`))}, nil
	})
	p2 := diagnosticRequest(context.Background(), geoClient, diagnosticTarget{url: "https://generativelanguage.googleapis.com/v1beta/models", count: 1}, 1)
	if p2.ErrorCode != "target_region_blocked" {
		t.Fatalf("expected target_region_blocked, got %+v", p2)
	}
	redirClient := diagnosticTestClient(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 302, Header: http.Header{"Location": {"https://gemini.google.com/faq"}}, Body: io.NopCloser(strings.NewReader(""))}, nil
	})
	p3 := diagnosticRequest(context.Background(), redirClient, diagnosticTarget{url: "https://gemini.google.com/", count: 1, method: http.MethodHead}, 1)
	if p3.ErrorCode != "target_region_blocked" || p3.ExpectedResponse {
		t.Fatalf("expected geo-redirect region block, got %+v", p3)
	}
}
