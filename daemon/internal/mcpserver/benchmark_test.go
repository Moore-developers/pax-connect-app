package mcpserver

import (
	"context"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	pb "pax-connect/daemon/gen/proto/paxv1"
)

func BenchmarkMCPWarmUncached(b *testing.B) {
	fake := &fakePaxClient{}
	srv, err := New(Options{Allow: "read", ClientID: "bench"})
	if err != nil {
		b.Fatal(err)
	}
	srv.cache = newMicroCache(0)
	srv.open = func(context.Context) (*backend, error) {
		return &backend{
			rpc: fake,
			ai:  &fakeAIClient{},
			hello: &pb.HelloResponse{
				DaemonVersion:  "2.0.0",
				DaemonInstance: "inst-bench",
				Timezone:       "UTC",
				Capabilities:   []string{"paxd.user", "ai.usage.v1"},
			},
		}, nil
	}
	t1, t2 := mcp.NewInMemoryTransports()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _ = srv.Run(ctx, t1) }()
	session, err := mcp.NewClient(&mcp.Implementation{Name: "bench", Version: "1"}, nil).Connect(ctx, t2, nil)
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = session.Close() }()

	// Warm persistent pool once.
	if _, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "pax_status"}); err != nil {
		b.Fatal(err)
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "pax_status"}); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkMCPWarmCached(b *testing.B) {
	fake := &fakePaxClient{}
	srv, err := New(Options{Allow: "read", ClientID: "bench"})
	if err != nil {
		b.Fatal(err)
	}
	srv.open = func(context.Context) (*backend, error) {
		return &backend{
			rpc: fake,
			ai:  &fakeAIClient{},
			hello: &pb.HelloResponse{
				DaemonVersion:  "2.0.0",
				DaemonInstance: "inst-bench",
				Timezone:       "UTC",
				Capabilities:   []string{"paxd.user", "ai.usage.v1"},
			},
		}, nil
	}
	t1, t2 := mcp.NewInMemoryTransports()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _ = srv.Run(ctx, t1) }()
	session, err := mcp.NewClient(&mcp.Implementation{Name: "bench", Version: "1"}, nil).Connect(ctx, t2, nil)
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = session.Close() }()

	if _, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "pax_status"}); err != nil {
		b.Fatal(err)
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "pax_status"}); err != nil {
			b.Fatal(err)
		}
	}
}
