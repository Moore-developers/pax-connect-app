package coreclient

import (
	"context"
	"net"
	"sync"
	"testing"

	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/core"
	"pax-connect/daemon/internal/ipc"
)

type atomicBypassServer struct {
	pb.UnimplementedPaxCoreServer
	mu     sync.Mutex
	status string
	calls  int
	last   bool
}

func (s *atomicBypassServer) Hello(context.Context, *emptypb.Empty) (*pb.HelloResponse, error) {
	s.mu.Lock()
	st := s.status
	s.mu.Unlock()
	return &pb.HelloResponse{ProtocolVersion: 6, Fingerprint: "fp", OwnerPid: 1, ServiceStatus: st}, nil
}

func (s *atomicBypassServer) SetBypassGuard(_ context.Context, req *pb.SetBypassGuardRequest) (*emptypb.Empty, error) {
	s.mu.Lock()
	s.calls++
	s.last = req.GetEnabled()
	s.mu.Unlock()
	return &emptypb.Empty{}, nil
}

func TestFrameAndInprocSetBypassGuardConcurrentStress(t *testing.T) {
	sock := shortCoreSock(t)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	srv := &atomicBypassServer{status: "STARTED"}
	go func() { _ = core.ServeFrameListener(ctx, ln, srv) }()

	raw, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	fc := ipc.NewFrameConn(raw, nil, nil)
	defer func() { _ = fc.Close() }()
	client := NewFrameCoreClient(fc)

	const goroutines = 16
	const iters = 25
	var wg sync.WaitGroup
	errCh := make(chan error, goroutines*iters*2)
	for g := 0; g < goroutines; g++ {
		wg.Add(1)
		go func(id int) {
			defer wg.Done()
			for i := 0; i < iters; i++ {
				if _, err := client.SetBypassGuard(ctx, &pb.SetBypassGuardRequest{Enabled: (id+i)%2 == 0}); err != nil {
					errCh <- err
				}
				if _, err := client.Hello(ctx, &emptypb.Empty{}); err != nil {
					errCh <- err
				}
			}
		}(g)
	}
	wg.Wait()
	close(errCh)
	for e := range errCh {
		t.Fatalf("concurrent frame RPC failed: %v", e)
	}
	srv.mu.Lock()
	got := srv.calls
	srv.mu.Unlock()
	if got != goroutines*iters {
		t.Fatalf("expected %d SetBypassGuard calls, got %d", goroutines*iters, got)
	}

	// Sequential in-process Session coherence check.
	sess := NewInProcess("fp", 1, srv, nil)
	if err := sess.SetBypassGuard(ctx, true); err != nil || !sess.lastBypassGuard {
		t.Fatalf("expected lastBypassGuard=true, got %v err=%v", sess.lastBypassGuard, err)
	}
	if err := sess.SetBypassGuard(ctx, false); err != nil || sess.lastBypassGuard {
		t.Fatalf("expected lastBypassGuard=false, got %v err=%v", sess.lastBypassGuard, err)
	}
}
