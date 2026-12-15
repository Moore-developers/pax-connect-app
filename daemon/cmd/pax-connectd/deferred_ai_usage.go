package main

import (
	"context"
	"sync"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	pb "pax-connect/daemon/gen/proto/paxv1"
)

// deferredAIUsageServer is registered on the gRPC server before Serve() begins so
// Stage-0 control plane can accept connections immediately while ai_usage.db opens in
// Stage-1. Any early AI usage RPC transparently awaits readiness or degrades cleanly.
type deferredAIUsageServer struct {
	pb.UnimplementedAIUsageServiceServer
	ready  chan struct{}
	once   sync.Once
	mu     sync.RWMutex
	target pb.AIUsageServiceServer
}

func newDeferredAIUsageServer() *deferredAIUsageServer {
	return &deferredAIUsageServer{ready: make(chan struct{})}
}

func (d *deferredAIUsageServer) resolve(srv pb.AIUsageServiceServer) {
	d.mu.Lock()
	d.target = srv
	d.mu.Unlock()
	d.once.Do(func() { close(d.ready) })
}

func (d *deferredAIUsageServer) wait(ctx context.Context) (pb.AIUsageServiceServer, error) {
	select {
	case <-d.ready:
	case <-ctx.Done():
		return nil, status.FromContextError(ctx.Err()).Err()
	}
	d.mu.RLock()
	srv := d.target
	d.mu.RUnlock()
	if srv == nil {
		return nil, status.Error(codes.Unavailable, "ai_usage_unavailable")
	}
	return srv, nil
}

func (d *deferredAIUsageServer) ListAISessions(ctx context.Context, q *pb.AISessionCatalogQuery) (*pb.AISessionCatalogPage, error) {
	srv, err := d.wait(ctx)
	if err != nil {
		return nil, err
	}
	return srv.ListAISessions(ctx, q)
}

func (d *deferredAIUsageServer) QueryAIUsageAnalysis(ctx context.Context, q *pb.AIUsageAnalysisQuery) (*pb.AIUsageAnalysis, error) {
	srv, err := d.wait(ctx)
	if err != nil {
		return nil, err
	}
	return srv.QueryAIUsageAnalysis(ctx, q)
}

func (d *deferredAIUsageServer) QueryAIUsageBuckets(ctx context.Context, q *pb.AIUsageQuery) (*pb.AIUsageBuckets, error) {
	srv, err := d.wait(ctx)
	if err != nil {
		return nil, err
	}
	return srv.QueryAIUsageBuckets(ctx, q)
}

func (d *deferredAIUsageServer) SummarizeAIUsage(ctx context.Context, q *pb.AIUsageSummaryQuery) (*pb.AIUsageBuckets, error) {
	srv, err := d.wait(ctx)
	if err != nil {
		return nil, err
	}
	return srv.SummarizeAIUsage(ctx, q)
}

func (d *deferredAIUsageServer) ListAntigravityModels(ctx context.Context, q *pb.AntigravityModelsQuery) (*pb.AntigravityModels, error) {
	srv, err := d.wait(ctx)
	if err != nil {
		return nil, err
	}
	return srv.ListAntigravityModels(ctx, q)
}

func (d *deferredAIUsageServer) ListAIUsageLogs(ctx context.Context, q *pb.AIUsageLogQuery) (*pb.AIUsageLogs, error) {
	srv, err := d.wait(ctx)
	if err != nil {
		return nil, err
	}
	return srv.ListAIUsageLogs(ctx, q)
}

func (d *deferredAIUsageServer) RepriceAIUsage(ctx context.Context, q *pb.RepriceAIUsageRequest) (*pb.RepriceAIUsageResult, error) {
	srv, err := d.wait(ctx)
	if err != nil {
		return nil, err
	}
	return srv.RepriceAIUsage(ctx, q)
}
