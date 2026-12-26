package controller

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/measurement"
)

type pipelineFixture struct {
	fakeTester
	mu             sync.Mutex
	failRoutes     map[string]bool
	stage2Calls    map[string]int
	stage2Gate     chan struct{}
	stage2Entered  chan string
	enrichCalls    atomic.Int32
	enrichByIP     map[string]int
	enrichErr      error
	exitIPByRoute  map[string]string
	ipv6ByRoute    map[string]string
	countryByRoute map[string]string
}

func newPipelineFixture() *pipelineFixture {
	return &pipelineFixture{
		failRoutes:     map[string]bool{},
		stage2Calls:    map[string]int{},
		enrichByIP:     map[string]int{},
		exitIPByRoute:  map[string]string{},
		ipv6ByRoute:    map[string]string{},
		countryByRoute: map[string]string{},
	}
}

func (f *pipelineFixture) CheckRoute(ctx context.Context, p config.RouteConfig, runExitTrace bool, report func(config.RouteMeasurement)) (config.RouteMeasurement, error) {
	f.mu.Lock()
	shouldFail := f.failRoutes[p.ID]
	ip := f.exitIPByRoute[p.ID]
	if ip == "" {
		ip = "203.0.113.10"
	}
	v6 := f.ipv6ByRoute[p.ID]
	if v6 == "" {
		v6 = "supported"
	}
	country := f.countryByRoute[p.ID]
	if country == "" {
		country = "US"
	}
	f.mu.Unlock()

	if shouldFail {
		return config.RouteMeasurement{Method: measurement.SessionLatencyMethod}, errors.New("proxy probe failed")
	}
	value := config.RouteMeasurement{
		Duration:      45 * time.Millisecond,
		Cold:          90 * time.Millisecond,
		Stable:        45 * time.Millisecond,
		StableSamples: 3,
		Method:        measurement.SessionLatencyMethod,
		TestTarget:    "gstatic",
	}
	if report != nil {
		report(value)
	}
	if !runExitTrace {
		return value, nil
	}
	f.mu.Lock()
	f.stage2Calls[p.ID]++
	entered := f.stage2Entered
	gate := f.stage2Gate
	f.mu.Unlock()
	if entered != nil {
		select {
		case entered <- p.ID:
		default:
		}
	}
	if gate != nil {
		select {
		case <-gate:
		case <-ctx.Done():
			return value, ctx.Err()
		}
	}
	value.IPv4Support = "supported"
	value.IPv6Support = v6
	value.ExitIP = ip
	value.ExitLocation = &config.ExitLocation{IP: ip, CountryCode: country, Source: "cloudflare", At: time.Now()}
	return value, nil
}

func (f *pipelineFixture) EnrichExitIP(_ context.Context, _ config.RouteConfig, ip string) (*config.ExitLocation, error) {
	f.enrichCalls.Add(1)
	f.mu.Lock()
	f.enrichByIP[ip]++
	err := f.enrichErr
	f.mu.Unlock()
	if err != nil {
		return nil, err
	}
	return &config.ExitLocation{
		IP:          ip,
		CountryCode: "US",
		Country:     "United States",
		Region:      "California",
		City:        "San Jose",
		ISP:         "Example ISP",
		ASN:         "AS64512",
		GeoSource:   "ipwho.is",
		GeoAt:       time.Now(),
	}, nil
}

func TestRouteCheckPipelineShortCircuitsOnStage1Failure(t *testing.T) {
	t.Parallel()
	fix := newPipelineFixture()
	c := newTestController(t, fix)
	node := seedLocalRoute(t, c)
	fix.failRoutes[node.Id] = true

	results, stop := operationSink(c)
	defer stop()
	ack, err := c.TestRoute(context.Background(), &pb.TestRouteRequest{RouteId: node.Id, ExpectedRouteRevision: node.Revision})
	if err != nil {
		t.Fatal(err)
	}
	if res := awaitResult(t, results, ack.OperationId); res.Ok {
		t.Fatal("expected failure on Stage 1")
	}
	snap := waitComplete(t, c)
	if snap.Routes[0].ExitSummary != nil {
		t.Fatalf("Stage 1 failure must not create ExitSummary, got %v", snap.Routes[0].ExitSummary)
	}
	fix.mu.Lock()
	calls := fix.stage2Calls[node.Id]
	fix.mu.Unlock()
	if calls != 0 || fix.enrichCalls.Load() != 0 {
		t.Fatalf("Stage 1 failure must skip Stage 2/3, stage2=%d stage3=%d", calls, fix.enrichCalls.Load())
	}
}

func TestRouteCheckPipelineStreamsLatencyThenCommitsStage2AndCaches(t *testing.T) {
	t.Parallel()
	fix := newPipelineFixture()
	fix.stage2Entered = make(chan string, 2)
	fix.stage2Gate = make(chan struct{})
	c := newTestController(t, fix)
	node := seedLocalRoute(t, c)

	results, stop := operationSink(c)
	defer stop()
	ack, err := c.TestRoute(context.Background(), &pb.TestRouteRequest{RouteId: node.Id, ExpectedRouteRevision: node.Revision})
	if err != nil {
		t.Fatal(err)
	}
	select {
	case <-fix.stage2Entered:
	case <-time.After(2 * time.Second):
		t.Fatal("Stage 2 did not start")
	}
	// Latency must already be published in progress with EXIT_RUNNING while Stage 2 waits.
	waitPoolCondition(t, func() bool {
		s, _ := c.GetSnapshot(context.Background(), nil)
		return len(s.RouteMeasurementProgress) == 1 &&
			s.RouteMeasurementProgress[0].Phase == pb.RouteMeasurementPhase_ROUTE_MEASUREMENT_PHASE_EXIT_RUNNING &&
			s.RouteMeasurementProgress[0].LatencyResult.GetStableMs() == 45
	})
	close(fix.stage2Gate)
	fix.mu.Lock()
	fix.stage2Gate = nil
	fix.mu.Unlock()

	if res := awaitResult(t, results, ack.OperationId); !res.Ok {
		t.Fatalf("expected ok, got %v", res)
	}
	waitPoolCondition(t, func() bool {
		s, _ := c.GetSnapshot(context.Background(), nil)
		return s.Routes[0].ExitSummary.GetLocation().GetCity() == "San Jose"
	})
	snap := waitComplete(t, c)
	if snap.Routes[0].TestSummary.GetExitIp() != "" {
		t.Fatalf("TestSummary must keep ExitIp empty, got %q", snap.Routes[0].TestSummary.GetExitIp())
	}
	ex := snap.Routes[0].ExitSummary
	if ex == nil || ex.Ip != "203.0.113.10" || ex.Ipv4Support != "supported" || ex.Ipv6Support != "supported" {
		t.Fatalf("unexpected ExitSummary: %v", ex)
	}

	// Second check without force_refresh skips Stage 2 (cached dual-stack).
	ack2, err := c.TestRoute(context.Background(), &pb.TestRouteRequest{RouteId: node.Id, ExpectedRouteRevision: node.Revision})
	if err != nil {
		t.Fatal(err)
	}
	if res := awaitResult(t, results, ack2.OperationId); !res.Ok {
		t.Fatal(res)
	}
	fix.mu.Lock()
	callsAfterCache := fix.stage2Calls[node.Id]
	fix.mu.Unlock()
	if callsAfterCache != 1 {
		t.Fatalf("expected Stage 2 skipped on fresh cache, calls=%d", callsAfterCache)
	}

	// Third check with force_refresh=true re-runs Stage 2.
	ack3, err := c.TestRoute(context.Background(), &pb.TestRouteRequest{RouteId: node.Id, ExpectedRouteRevision: node.Revision, ForceRefresh: true})
	if err != nil {
		t.Fatal(err)
	}
	if res := awaitResult(t, results, ack3.OperationId); !res.Ok {
		t.Fatal(res)
	}
	fix.mu.Lock()
	callsAfterForce := fix.stage2Calls[node.Id]
	fix.mu.Unlock()
	if callsAfterForce != 2 {
		t.Fatalf("expected Stage 2 re-run on force_refresh, calls=%d", callsAfterForce)
	}
}

func TestRouteCheckPipelineDeduplicatesStage3AndIgnoresGeoErrors(t *testing.T) {
	t.Parallel()
	fix := newPipelineFixture()
	fix.enrichErr = errors.New("exit_rate_limited")
	c := newTestController(t, fix)
	targets := seedMeasurementScope(t, c, 3)
	for _, tgt := range targets {
		fix.exitIPByRoute[tgt.RouteId] = "198.51.100.77"
		fix.countryByRoute[tgt.RouteId] = "JP"
	}
	results, stop := operationSink(c)
	defer stop()
	ack, err := c.TestRoute(context.Background(), &pb.TestRouteRequest{Targets: targets})
	if err != nil {
		t.Fatal(err)
	}
	if res := awaitResult(t, results, ack.OperationId); !res.Ok {
		t.Fatalf("GeoIP failure must not fail check operation, got %v", res)
	}
	waitPoolCondition(t, func() bool {
		return fix.enrichCalls.Load() >= 1
	})
	time.Sleep(50 * time.Millisecond)
	snap := waitComplete(t, c)
	for _, r := range snap.Routes {
		if r.ExitSummary == nil || r.ExitSummary.Ip != "198.51.100.77" || r.ExitSummary.Location.GetCountryCode() != "JP" || r.ExitSummary.ErrorCode != "" {
			t.Fatalf("expected IP+Country preserved without error on geo rate limit, got %v", r.ExitSummary)
		}
	}
	fix.mu.Lock()
	ipCalls := fix.enrichByIP["198.51.100.77"]
	fix.mu.Unlock()
	if ipCalls != 1 {
		t.Fatalf("expected deduplicated single Stage 3 lookup for shared IP, got %d", ipCalls)
	}
}

func TestEnablingFixedRouteTriggersAutoCheckAndSuppressesIPv6DNS(t *testing.T) {
	t.Parallel()
	fix := newPipelineFixture()
	c, repo := routingController(t)
	c.ConfigureRouteTester(fix, maxParallelTests)
	mainRoute := config.RouteConfig{NodeProfile: config.NodeProfile{ID: "main", Name: "Main", ProtocolName: "socks", Server: "198.51.100.2", Port: 1080}}
	fixedRoute := config.RouteConfig{NodeProfile: config.NodeProfile{ID: "fixed", Name: "Fixed", ProtocolName: "socks", Server: "198.51.100.3", Port: 1080}}
	cat := config.NewCatalog()
	cat.Routes = []config.RouteRecord{{Config: mainRoute, Revision: 1}, {Config: fixedRoute, Revision: 1}}
	c.routes.catalog = cat
	fix.ipv6ByRoute[fixedRoute.ID] = "unsupported"

	var mu sync.Mutex
	var sawIPv4Only bool
	core := &reloadableRoutingCore{
		catalog: map[string]bool{config.RuntimeTag(mainRoute): true, config.RuntimeTag(fixedRoute): true},
		loaded:  map[string]bool{config.RuntimeTag(mainRoute): true, config.RuntimeTag(fixedRoute): true},
		updateFn: func(l config.RoutingLibrary) error {
			mu.Lock()
			if l.IPv4OnlyRoutes["route:"+fixedRoute.ID] {
				sawIPv4Only = true
			}
			mu.Unlock()
			return nil
		},
	}
	c.ConfigureCoreSession(core)
	c.proxyState(pb.ProtectionStatus_PROTECTION_STATUS_PROTECTED, "", nil)
	c.proxy.running = runningBinding{route: mainRoute.ID, tag: config.RuntimeTag(mainRoute), revision: 1}
	repo.value = c.routing.library.Clone()

	if _, err := c.MutateRoutingLibrary(context.Background(), &pb.RoutingMutationRequest{
		ExpectedRevision: 1, Action: "save_rule", PackageId: "priority",
		Rule: &pb.RoutingEntry{Id: "r1", Method: "domain", Target: "example.com", Destination: "route:" + fixedRoute.ID, Enabled: true},
	}); err != nil {
		t.Fatal(err)
	}
	waitPoolCondition(t, func() bool {
		mu.Lock()
		defer mu.Unlock()
		return sawIPv4Only
	})
}

func TestImportThresholdSkipsAutoCheckForLargeBatches(t *testing.T) {
	t.Parallel()
	fix := newPipelineFixture()
	c := newTestController(t, fix)
	ctx := context.Background()
	results, stop := operationSink(c)
	defer stop()

	var lines string
	for i := 0; i < 6; i++ {
		lines += fmt.Sprintf("socks://198.51.100.%d:1080#Node%d\n", i+1, i)
	}
	preview, err := c.PreviewRoutes(ctx, &pb.PreviewRoutesRequest{Source: lines})
	if err != nil {
		t.Fatal(err)
	}
	ids := make([]string, 0, len(preview.Items))
	for _, item := range preview.Items {
		ids = append(ids, item.ItemId)
	}
	ack, err := c.ConfirmImportRoutes(ctx, &pb.ConfirmImportRoutesRequest{
		Token: preview.Token, ExpectedCatalogRevision: preview.CatalogRevision, ItemIds: ids,
	})
	if err != nil {
		t.Fatal(err)
	}
	if res := awaitResult(t, results, ack.OperationId); !res.Ok {
		t.Fatal(res)
	}
	time.Sleep(100 * time.Millisecond)
	fix.mu.Lock()
	totalStage2 := len(fix.stage2Calls)
	fix.mu.Unlock()
	if totalStage2 != 0 {
		t.Fatalf("expected >5 import batch to skip auto-check, got %d Stage 2 calls", totalStage2)
	}
}
