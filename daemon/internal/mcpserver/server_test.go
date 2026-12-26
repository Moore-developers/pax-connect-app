package mcpserver

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/ipc"
)

type fakePaxClient struct {
	paxClient
	snapshotCalls atomic.Int32
	failNext      atomic.Bool
	slowDelay     time.Duration
}

func (f *fakePaxClient) GetSnapshot(ctx context.Context, _ *pb.GetSnapshotRequest) (*pb.Snapshot, error) {
	if f.slowDelay > 0 {
		select {
		case <-time.After(f.slowDelay):
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	f.snapshotCalls.Add(1)
	if f.failNext.Swap(false) {
		return nil, &ipc.FrameError{Code: ipc.EncodeFrameError("unavailable", "daemon restarted")}
	}
	return &pb.Snapshot{
		Status:          pb.ProtectionStatus(3),
		SelectedRouteId: "route-tokyo",
		Routes: []*pb.NodeProfile{
			{Id: "route-tokyo", Name: "Tokyo Fast", Revision: 3, ConfigRevision: 5},
			{Id: "route-hidden", Name: "Hidden Node", Hidden: true, Revision: 1, ConfigRevision: 1},
		},
		CurrentRoute: &pb.NodeProfile{Id: "route-tokyo", Name: "Tokyo Fast"},
	}, nil
}

func (f *fakePaxClient) GetTrafficPathDiagnostics(_ context.Context, _ *emptypb.Empty) (*pb.TrafficPathDiagnostics, error) {
	return &pb.TrafficPathDiagnostics{}, nil
}

func (f *fakePaxClient) QueryTraffic(_ context.Context, _ *pb.TrafficQuery) (*pb.TrafficPage, error) {
	return &pb.TrafficPage{ReadToken: "tok-1"}, nil
}

func (f *fakePaxClient) QueryLogObjects(_ context.Context, _ *pb.LogQuery) (*pb.LogObjectPage, error) {
	return &pb.LogObjectPage{}, nil
}

func (f *fakePaxClient) QueryLogs(_ context.Context, _ *pb.LogQuery) (*pb.LogPage, error) {
	return &pb.LogPage{}, nil
}

func (f *fakePaxClient) QueryRouteHistory(_ context.Context, _ *pb.RouteHistoryRequest) (*pb.RouteHistoryResponse, error) {
	return &pb.RouteHistoryResponse{}, nil
}

func (f *fakePaxClient) QueryRouteUsage(_ context.Context, _ *pb.RouteHistoryRequest) (*pb.RouteUsageResponse, error) {
	return &pb.RouteUsageResponse{}, nil
}

func (f *fakePaxClient) SetProxyEnabled(_ context.Context, _ *pb.SetProxyEnabledRequest) (*pb.OperationAck, error) {
	return &pb.OperationAck{OperationId: "op-proxy"}, nil
}

func (f *fakePaxClient) SelectRoute(_ context.Context, _ *pb.SelectRouteRequest) (*pb.OperationAck, error) {
	return &pb.OperationAck{OperationId: "op-select"}, nil
}

func (f *fakePaxClient) TestRoute(_ context.Context, _ *pb.TestRouteRequest) (*pb.OperationAck, error) {
	return &pb.OperationAck{OperationId: "op-test"}, nil
}

func (f *fakePaxClient) GetOperation(_ context.Context, req *pb.GetOperationRequest) (*pb.OperationState, error) {
	return &pb.OperationState{
		OperationId: req.GetOperationId(),
		Kind:        "proxy",
		State:       "succeeded",
		Result: &pb.OperationState_Proxy{
			Proxy: &pb.ProxyOperationResult{
				Status:          pb.ProtectionStatus(3),
				SelectedRouteId: "route-tokyo",
			},
		},
	}, nil
}

func connectTestSession(t *testing.T, allow string, fake *fakePaxClient, openCounter *atomic.Int32) (*Server, *mcp.ClientSession) {
	t.Helper()
	srv, err := New(Options{Allow: allow, ClientID: "test-client"})
	if err != nil {
		t.Fatal(err)
	}
	srv.open = func(context.Context) (*backend, error) {
		if openCounter != nil {
			openCounter.Add(1)
		}
		return &backend{
			rpc: fake,
			hello: &pb.HelloResponse{
				DaemonVersion:  "2.0.0",
				DaemonInstance: "inst-1",
				Timezone:       "UTC",
				Capabilities:   []string{"paxd.user", "ai.usage.v1", "network.operations.v1"},
			},
		}, nil
	}
	t1, t2 := mcp.NewInMemoryTransports()
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	go func() { _ = srv.Run(ctx, t1) }()
	client := mcp.NewClient(&mcp.Implementation{Name: "test", Version: "1"}, nil)
	session, err := client.Connect(ctx, t2, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = session.Close() })
	return srv, session
}

func TestPermissionsToolCountAndLegacyAliases(t *testing.T) {
	cases := []struct {
		allow string
		want  int
	}{
		{"", 7},
		{"read", 7},
		{"read,diagnose", 7},
		{"read,control", 10},
		{"read,network", 10},
	}
	for _, tc := range cases {
		_, session := connectTestSession(t, tc.allow, &fakePaxClient{}, nil)
		list, err := session.ListTools(context.Background(), nil)
		if err != nil {
			t.Fatalf("allow=%q: %v", tc.allow, err)
		}
		if len(list.Tools) != tc.want {
			t.Fatalf("allow=%q: got %d tools, want %d", tc.allow, len(list.Tools), tc.want)
		}
		for _, tool := range list.Tools {
			raw, _ := json.Marshal(tool.InputSchema)
			var schema map[string]any
			if err := json.Unmarshal(raw, &schema); err != nil {
				t.Fatalf("tool %s schema json: %v", tool.Name, err)
			}
			if _, hasOneOf := schema["oneOf"]; hasOneOf {
				t.Fatalf("tool %s has root oneOf (incompatible with Claude Code)", tool.Name)
			}
		}
	}
	if _, err := New(Options{Allow: "invalid_scope"}); err == nil {
		t.Fatal("expected error for unknown permission")
	}
}

func TestPersistentPoolReuseAndReconnect(t *testing.T) {
	fake := &fakePaxClient{}
	var opens atomic.Int32
	srv, session := connectTestSession(t, "read,control", fake, &opens)
	srv.cache = newMicroCache(0) // disable micro-cache to test pool directly

	for i := 0; i < 5; i++ {
		res, err := session.CallTool(context.Background(), &mcp.CallToolParams{Name: "pax_status"})
		if err != nil || res.IsError {
			t.Fatalf("call %d failed: err=%v res=%+v", i, err, res)
		}
	}
	if opens.Load() != 1 {
		t.Fatalf("expected 1 persistent open across 5 calls, got %d", opens.Load())
	}

	// Simulate transient daemon restart -> automatic reconnect + retry.
	fake.failNext.Store(true)
	res, err := session.CallTool(context.Background(), &mcp.CallToolParams{Name: "pax_status"})
	if err != nil || res.IsError {
		t.Fatalf("expected automatic reconnect retry, got err=%v res=%+v", err, res)
	}
	if opens.Load() != 2 {
		t.Fatalf("expected 2nd open after Unavailable, got %d", opens.Load())
	}
}

func TestConcurrentCallsDoNotSerialize(t *testing.T) {
	fake := &fakePaxClient{slowDelay: 60 * time.Millisecond}
	srv, session := connectTestSession(t, "read", fake, nil)
	srv.cache = newMicroCache(0)

	start := time.Now()
	var wg sync.WaitGroup
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			res, err := session.CallTool(context.Background(), &mcp.CallToolParams{Name: "pax_status"})
			if err != nil || res.IsError {
				t.Errorf("parallel call failed: %v", err)
			}
		}()
	}
	wg.Wait()
	elapsed := time.Since(start)
	// 6 x 60ms serialized would take >=360ms; parallel should finish well under 220ms.
	if elapsed > 250*time.Millisecond {
		t.Fatalf("parallel calls appear serialized: elapsed=%v", elapsed)
	}
}

func TestMicroCacheAndControlInvalidation(t *testing.T) {
	fake := &fakePaxClient{}
	_, session := connectTestSession(t, "read,control", fake, nil)

	for i := 0; i < 5; i++ {
		if _, err := session.CallTool(context.Background(), &mcp.CallToolParams{Name: "pax_status"}); err != nil {
			t.Fatal(err)
		}
	}
	if fake.snapshotCalls.Load() != 1 {
		t.Fatalf("expected micro-cache to serve 5 burst calls with 1 RPC, got %d", fake.snapshotCalls.Load())
	}

	// Control write must invalidate cache immediately.
	res, err := session.CallTool(context.Background(), &mcp.CallToolParams{
		Name:      "pax_proxy_set",
		Arguments: map[string]any{"enabled": true},
	})
	if err != nil || res.IsError {
		t.Fatalf("pax_proxy_set failed: err=%v res=%+v", err, res)
	}
	if _, err := session.CallTool(context.Background(), &mcp.CallToolParams{Name: "pax_status"}); err != nil {
		t.Fatal(err)
	}
	if fake.snapshotCalls.Load() != 2 {
		t.Fatalf("expected cache invalidation after pax_proxy_set, snapshotCalls=%d", fake.snapshotCalls.Load())
	}
}

func TestTrimSliceToBudgetLinear(t *testing.T) {
	items := make([]any, 200)
	for i := range items {
		items[i] = map[string]any{"id": i, "payload": "0123456789abcdef0123456789abcdef"}
	}
	trimmed, truncated := trimSliceToBudget(items, 100, 1024)
	if !truncated || len(trimmed) == 0 || len(trimmed) >= 100 {
		t.Fatalf("unexpected trim result: len=%d truncated=%v", len(trimmed), truncated)
	}
}

func TestRedactionStripsSecrets(t *testing.T) {
	m := map[string]any{
		"raw":      "secret raw body",
		"apiKey":   "sk-1234567890abcdef",
		"message":  "Bearer abcdef123456 https://user:pass@example.com/secret?token=1",
		"routeId":  "11111111-2222-3333-4444-555555555555",
		"password": "hidden",
	}
	redact(m)
	if _, ok := m["raw"]; ok {
		t.Fatal("raw field not stripped")
	}
	if _, ok := m["apiKey"]; ok {
		t.Fatal("apiKey not stripped")
	}
	if m["routeId"] != "11111111-2222-3333-4444-555555555555" {
		t.Fatalf("identity UUID unexpectedly scrubbed: %v", m["routeId"])
	}
	if msg, _ := m["message"].(string); msg == "" || msg == "Bearer abcdef123456 https://user:pass@example.com/secret?token=1" {
		t.Fatalf("message not scrubbed: %q", msg)
	}
}

func TestErrorCodeMapping(t *testing.T) {
	if got := errorCode(errors.New("route_not_found")); got != "route_not_found" {
		t.Fatalf("got %q", got)
	}
	if got := errorCode(&ipc.FrameError{Code: ipc.EncodeFrameError("unavailable", "down")}); got != "daemon_unavailable" {
		t.Fatalf("got %q", got)
	}
}

func TestFrameSocketPathMatchesEngineSockets(t *testing.T) {
	cases := map[string]string{
		"/private/var/run/pax-engine.sock": "/private/var/run/pax-engine.sock",
		"/tmp/demo/run/engine.sock":        "/tmp/demo/run/engine.sock",
		"/tmp/demo/run/engine-unpriv.sock": "/tmp/demo/run/engine-unpriv.sock",
		"/tmp/demo/run/pax-frame.sock":     "/tmp/demo/run/pax-frame.sock",
		"/tmp/demo/run/paxd.sock":          "/tmp/demo/run/paxd-frame.sock",
	}
	for in, want := range cases {
		if got := ipc.FrameSocketPath(in); got != want {
			t.Fatalf("FrameSocketPath(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestDirectSQLiteAllowedWithAppBundle(t *testing.T) {
	prod, err := New(Options{AppBundle: "/Applications/PaxConnect.app"})
	if err != nil {
		t.Fatal(err)
	}
	if !prod.directSQLiteAllowed() {
		t.Fatal("production --app-bundle launch must allow direct read-only SQLite")
	}
	isolatedSock, err := New(Options{SocketPath: "/tmp/test.sock"})
	if err != nil {
		t.Fatal(err)
	}
	if isolatedSock.directSQLiteAllowed() {
		t.Fatal("explicit --socket without data dir must not read host SQLite")
	}
}

func TestExtractMCPDiagPurity(t *testing.T) {
	got := extractMCPDiagPurity(map[string]any{
		"networkDiagnostic": map[string]any{
			"score":        float64(72),
			"scoreModel":   "pax.purity.v1",
			"scoreCeiling": float64(78),
			"facts": []any{
				map[string]any{"group": "score_bill", "label": "datacenter_range|机房段", "value": "-15", "source": "ipquery", "state": "hit"},
				map[string]any{"group": "risk", "label": "VPN", "value": "匿名", "source": "ipquery", "state": "clear"},
			},
		},
	})
	if got["score"] != 72 || got["tier"] != "中性" {
		t.Fatalf("unexpected purity summary: %+v", got)
	}
	bill, _ := got["bill"].([]map[string]any)
	if len(bill) != 1 || bill[0]["value"] != "-15" {
		t.Fatalf("unexpected bill items: %+v", bill)
	}
	unscored := extractMCPDiagPurity(map[string]any{
		"networkDiagnostic": map[string]any{"scoreModel": "pax.purity.v1"},
	})
	if unscored["score"] != nil || unscored["tier"] != "资料不足" {
		t.Fatalf("expected unscored tier, got %+v", unscored)
	}
}
