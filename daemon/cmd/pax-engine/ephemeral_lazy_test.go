package main

import (
	"context"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/controller"
)

func TestStartEphemeralDataPlaneDoesNotDeadlockLogsReady(t *testing.T) {
	t.Parallel()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	owner := uint32(os.Geteuid())
	state := controller.New("test", "")
	if err := state.ConfigureHistoryConsumers(controller.HistoryConsumerLogs, controller.HistoryConsumerTraffic); err != nil {
		t.Fatal(err)
	}
	defer func() {
		closeCtx, done := context.WithTimeout(context.Background(), 3*time.Second)
		defer done()
		_ = state.CloseHistoryIngest(closeCtx)
		_ = state.CloseHistoryTraffic(closeCtx)
		_ = state.CloseHistoryLogs(closeCtx)
	}()

	state.PrepareAsyncDataPlane(true, true, true, true)
	state.CompleteAsyncIcons()
	state.CompleteAsyncAIUsage()

	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	hooks := makeEphemeralLazyHooks(ctx, state, logger, dir, "", "", os.ErrNotExist, owner, nil)

	var wg sync.WaitGroup
	coreReady := make(chan struct{})
	close(coreReady)
	logsDone := make(chan struct{})
	trafficDone := make(chan struct{})

	startEphemeralDataPlane(ctx, state, logger, dir, owner, hooks, &wg, coreReady, logsDone, trafficDone)

	done := make(chan struct{})
	go func() {
		wg.Wait()
		close(done)
	}()

	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("startEphemeralDataPlane deadlocked waiting for logsDone/trafficDone")
	}

	queryCtx, qCancel := context.WithTimeout(ctx, 2*time.Second)
	defer qCancel()
	if _, err := state.QueryLogs(queryCtx, &pb.LogQuery{Limit: 1}); err != nil {
		t.Fatalf("QueryLogs after ephemeral startup: %v", err)
	}
}
