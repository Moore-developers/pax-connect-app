package controller

import (
	"context"
	"testing"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/measurement"
)

func TestTimeoutBudgetsFollowOnionNesting(t *testing.T) {
	t.Parallel()
	if testTimeout <= measurement.LatencyTimeout {
		t.Fatalf("outer testTimeout (%v) must exceed inner LatencyTimeout (%v)", testTimeout, measurement.LatencyTimeout)
	}
	if measurement.LatencyTimeout < 10*time.Second {
		t.Fatalf("LatencyTimeout (%v) too tight for slow CDN/chain cold starts", measurement.LatencyTimeout)
	}
	if measurement.ExitTimeout <= 10*time.Second {
		t.Fatalf("ExitTimeout (%v) must exceed inner 10s exit HTTP client timeout", measurement.ExitTimeout)
	}
	if pathExecution < 9*time.Second {
		t.Fatalf("pathExecution (%v) must exceed inner 8s current-path lease", pathExecution)
	}
}

type warmDeadlineMeasurer struct {
	fakeTester
	cold time.Duration
}

func (m *warmDeadlineMeasurer) MeasureRoute(ctx context.Context, _ config.RouteConfig, report func(config.RouteMeasurement)) (config.RouteMeasurement, error) {
	// Simulate warm sampling hitting the deadline after a valid cold response.
	<-ctx.Done()
	value := config.RouteMeasurement{
		Cold:          m.cold,
		Duration:      m.cold,
		Method:        measurement.SessionLatencyMethod,
		StableSamples: 2,
		StableError:   "latency_samples_incomplete",
		TestTarget:    "gstatic",
	}
	if report != nil {
		report(value)
	}
	return value, nil
}

func TestRunRouteTestPreservesColdSuccessOnWarmDeadline(t *testing.T) {
	t.Parallel()
	c := newTestController(t, &warmDeadlineMeasurer{cold: 4926 * time.Millisecond})
	node := seedLocalRoute(t, c)

	record, ok := c.routes.catalog.Find(node.Id)
	if !ok {
		t.Fatal("seeded route missing")
	}
	c.routes.testing[node.Id] = "op-warm-deadline"

	// Expire parent context with DeadlineExceeded to emulate outer testTimeout firing
	// right as MeasureRoute finishes returning a preserved cold sample.
	parent, cancel := context.WithDeadline(context.Background(), time.Now().Add(15*time.Millisecond))
	defer cancel()

	c.tests.probes.Add(1)
	code := c.runRouteTest(parent, cancel, record, config.TLSPolicyView{}, "op-warm-deadline", c.tests, c.tester, false)
	if code != "" {
		t.Fatalf("expected preserved cold success (empty error code), got %q", code)
	}
}

func TestRunRouteTestStillFailsWhenExplicitlyCanceledWithCold(t *testing.T) {
	t.Parallel()
	c := newTestController(t, &warmDeadlineMeasurer{cold: 1200 * time.Millisecond})
	node := seedLocalRoute(t, c)

	record, ok := c.routes.catalog.Find(node.Id)
	if !ok {
		t.Fatal("seeded route missing")
	}
	c.routes.testing[node.Id] = "op-explicit-cancel"

	parent, cancel := context.WithCancel(context.Background())
	go func() {
		time.Sleep(15 * time.Millisecond)
		cancel()
	}()

	c.tests.probes.Add(1)
	code := c.runRouteTest(parent, cancel, record, config.TLSPolicyView{}, "op-explicit-cancel", c.tests, c.tester, false)
	if code != "operation_cancelled" {
		t.Fatalf("expected operation_cancelled on explicit cancel, got %q", code)
	}
}
