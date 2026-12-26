package coreclient

import (
	"context"
	"io"
	"net"
	"testing"

	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/core"
	"pax-connect/daemon/internal/ipc"
)

type bypassGuardStubServer struct {
	pb.UnimplementedPaxCoreServer
	status string
	calls  []bool
}

func (s *bypassGuardStubServer) Hello(context.Context, *emptypb.Empty) (*pb.HelloResponse, error) {
	return &pb.HelloResponse{ProtocolVersion: 6, Fingerprint: "fp", OwnerPid: 1, ServiceStatus: s.status}, nil
}

func (s *bypassGuardStubServer) SetBypassGuard(_ context.Context, req *pb.SetBypassGuardRequest) (*emptypb.Empty, error) {
	s.calls = append(s.calls, req.GetEnabled())
	return &emptypb.Empty{}, nil
}

func TestSessionSetBypassGuard(t *testing.T) {
	ctx := context.Background()
	srv := &bypassGuardStubServer{status: "STARTED"}
	s := NewInProcess("fp", 1, srv, nil)
	if err := s.SetBypassGuard(ctx, true); err != nil {
		t.Fatal(err)
	}
	if !s.lastBypassGuard || len(srv.calls) != 1 || !srv.calls[0] {
		t.Fatalf("expected SetBypassGuard(true), got last=%v calls=%v", s.lastBypassGuard, srv.calls)
	}
	if err := s.SetBypassGuard(ctx, false); err != nil {
		t.Fatal(err)
	}
	if s.lastBypassGuard || len(srv.calls) != 2 || srv.calls[1] {
		t.Fatalf("expected SetBypassGuard(false), got last=%v calls=%v", s.lastBypassGuard, srv.calls)
	}

	// IDLE status is a no-op returning nil.
	srv.status = "IDLE"
	if err := s.SetBypassGuard(ctx, true); err != nil {
		t.Fatal(err)
	}
	if len(srv.calls) != 2 {
		t.Fatalf("expected no RPC while IDLE, got %v", srv.calls)
	}

	// Missing core (ErrRequired) is a no-op returning nil.
	missing := &Session{
		connect: func(context.Context) (pb.PaxCoreClient, io.Closer, error) { return nil, nil, ErrRequired },
	}
	if err := missing.SetBypassGuard(ctx, true); err != nil {
		t.Fatalf("expected nil on ErrRequired, got %v", err)
	}
}

func TestFrameSetBypassGuardRoundTrip(t *testing.T) {
	sock := shortCoreSock(t)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	srv := &bypassGuardStubServer{status: "STARTED"}
	go func() { _ = core.ServeFrameListener(ctx, ln, srv) }()

	raw, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	fc := ipc.NewFrameConn(raw, nil, nil)
	defer func() { _ = fc.Close() }()

	client := NewFrameCoreClient(fc)
	if _, err := client.SetBypassGuard(ctx, &pb.SetBypassGuardRequest{Enabled: true}); err != nil {
		t.Fatalf("frame SetBypassGuard(true): %v", err)
	}
	if _, err := client.SetBypassGuard(ctx, &pb.SetBypassGuardRequest{Enabled: false}); err != nil {
		t.Fatalf("frame SetBypassGuard(false): %v", err)
	}
	if len(srv.calls) != 2 || !srv.calls[0] || srv.calls[1] {
		t.Fatalf("unexpected frame SetBypassGuard calls: %v", srv.calls)
	}
}
