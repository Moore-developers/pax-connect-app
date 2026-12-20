package coreclient

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"testing"

	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/core"
	"pax-connect/daemon/internal/ipc"
)

type stubCoreServer struct {
	pb.UnimplementedPaxCoreServer
}

func (s *stubCoreServer) Hello(context.Context, *emptypb.Empty) (*pb.HelloResponse, error) {
	return &pb.HelloResponse{ProtocolVersion: 6, Fingerprint: "fp-m3", OwnerPid: 42, ServiceStatus: "STARTED"}, nil
}

func (s *stubCoreServer) SelectRoute(_ context.Context, req *pb.SelectRouteRequest) (*pb.SelectRouteResponse, error) {
	if req.OutboundTag == "bad" {
		return nil, status.Error(codes.InvalidArgument, "unknown_route_tag")
	}
	return &pb.SelectRouteResponse{SelectedTag: req.OutboundTag, OldConnectionsClosed: true}, nil
}

func (s *stubCoreServer) ApplyProfile(_ context.Context, req *pb.ApplyProfileRequest) (*pb.ApplyProfileResponse, error) {
	if req.ProfileJson == "conflict" {
		detail := &errdetails.ErrorInfo{
			Reason:   "tun_conflict_other",
			Domain:   "pax.core",
			Metadata: map[string]string{"name": "Tailscale", "kind": "app", "interface": "utun4"},
		}
		st, _ := status.New(codes.FailedPrecondition, "tun_conflict_other").WithDetails(detail)
		return nil, st.Err()
	}
	return &pb.ApplyProfileResponse{Revision: req.Revision}, nil
}

func (s *stubCoreServer) ReadUsage(context.Context, *emptypb.Empty) (*pb.UsageSnapshot, error) {
	return &pb.UsageSnapshot{
		Session:  "sess-1",
		Sequence: 7,
		Counters: []*pb.UsageCounter{{Tag: "us-1", Upload: 1234, Download: 5678, Connections: 7}},
	}, nil
}

func shortCoreSock(tb testing.TB) string {
	tb.Helper()
	dir, err := os.MkdirTemp("/tmp", "pax-core-frame-")
	if err != nil {
		tb.Fatal(err)
	}
	tb.Cleanup(func() { _ = os.RemoveAll(dir) })
	return filepath.Join(dir, "c.sock")
}

func TestFrameCoreClientRoundTrip(t *testing.T) {
	sock := shortCoreSock(t)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _ = core.ServeFrameListener(ctx, ln, &stubCoreServer{}) }()

	raw, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	fc := ipc.NewFrameConn(raw, nil, nil)
	defer func() { _ = fc.Close() }()

	client := NewFrameCoreClient(fc)

	hello, err := client.Hello(ctx, &emptypb.Empty{})
	if err != nil || hello.ProtocolVersion != 6 || hello.Fingerprint != "fp-m3" {
		t.Fatalf("Hello got %+v err=%v", hello, err)
	}

	sel, err := client.SelectRoute(ctx, &pb.SelectRouteRequest{OutboundTag: "us-1"})
	if err != nil || sel.SelectedTag != "us-1" || !sel.OldConnectionsClosed {
		t.Fatalf("SelectRoute got %+v err=%v", sel, err)
	}

	_, err = client.SelectRoute(ctx, &pb.SelectRouteRequest{OutboundTag: "bad"})
	if status.Convert(err).Message() != "unknown_route_tag" {
		t.Fatalf("expected unknown_route_tag, got %v", err)
	}

	usage, err := client.ReadUsage(ctx, &emptypb.Empty{})
	if err != nil || usage.Session != "sess-1" || len(usage.Counters) != 1 || usage.Counters[0].Download != 5678 {
		t.Fatalf("ReadUsage got %+v err=%v", usage, err)
	}

	_, err = client.ApplyProfile(ctx, &pb.ApplyProfileRequest{ProfileJson: "conflict"})
	scrubbed := scrubbedStartFailure(err)
	var conflict *tunConflict
	if !errors.As(scrubbed, &conflict) {
		t.Fatalf("expected *tunConflict, got %T (%v)", scrubbed, scrubbed)
	}
	code, params := conflict.ProductFailure()
	if code != "tun_conflict_other" || len(params) != 3 || params[0] != "Tailscale" || params[1] != "app" || params[2] != "utun4" {
		t.Fatalf("unexpected tunConflict: code=%q params=%v", code, params)
	}
}

func TestConnectCorePrefersFrameAndFallsBackToLegacy(t *testing.T) {
	ctx := context.Background()
	frameSock := shortCoreSock(t)
	frameLn, err := net.Listen("unix", frameSock)
	if err != nil {
		t.Fatalf("listen frame: %v", err)
	}
	serveCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	go func() { _ = core.ServeFrameListener(serveCtx, frameLn, &stubCoreServer{}) }()

	legacySock := shortCoreSock(t)
	legacyLn, err := net.Listen("unix", legacySock)
	if err != nil {
		t.Fatalf("listen legacy: %v", err)
	}
	gs := grpc.NewServer()
	pb.RegisterPaxCoreServer(gs, &stubCoreServer{})
	go func() { _ = gs.Serve(legacyLn) }()
	defer gs.Stop()

	legacyCalled := false
	client, closer, err := connectCore(ctx,
		func(ctx context.Context, _ string) (*net.UnixConn, error) {
			c, e := (&net.Dialer{}).DialContext(ctx, "unix", frameSock)
			if e != nil {
				return nil, e
			}
			return c.(*net.UnixConn), nil
		},
		func(ctx context.Context, _ string) (net.Conn, error) {
			legacyCalled = true
			return (&net.Dialer{}).DialContext(ctx, "unix", legacySock)
		},
	)
	if err != nil {
		t.Fatalf("connectCore frame path: %v", err)
	}
	if legacyCalled {
		t.Fatalf("expected frame path without dialing legacy socket")
	}
	if hello, err := client.Hello(ctx, &emptypb.Empty{}); err != nil || hello.Fingerprint != "fp-m3" {
		t.Fatalf("frame Hello: %+v err=%v", hello, err)
	}
	_ = closer.Close()

	// Fallback to legacy gRPC when frame socket is unavailable.
	client2, closer2, err := connectCore(ctx,
		func(context.Context, string) (*net.UnixConn, error) { return nil, ErrRequired },
		func(ctx context.Context, _ string) (net.Conn, error) {
			legacyCalled = true
			return (&net.Dialer{}).DialContext(ctx, "unix", legacySock)
		},
	)
	if err != nil || !legacyCalled {
		t.Fatalf("connectCore fallback path: err=%v legacyCalled=%v", err, legacyCalled)
	}
	if hello, err := client2.Hello(ctx, &emptypb.Empty{}); err != nil || hello.Fingerprint != "fp-m3" {
		t.Fatalf("legacy Hello: %+v err=%v", hello, err)
	}
	_ = closer2.Close()

	// Identity mismatch on frame socket must fail closed without falling back.
	_, _, err = connectCore(ctx,
		func(context.Context, string) (*net.UnixConn, error) { return nil, ErrIdentity },
		func(context.Context, string) (net.Conn, error) {
			t.Fatal("must not fall back after ErrIdentity")
			return nil, nil
		},
	)
	if !errors.Is(err, ErrIdentity) {
		t.Fatalf("expected ErrIdentity, got %v", err)
	}
}

func BenchmarkFrameCoreClientHello(b *testing.B) {
	sock := shortCoreSock(b)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		b.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _ = core.ServeFrameListener(ctx, ln, &stubCoreServer{}) }()

	raw, err := net.Dial("unix", sock)
	if err != nil {
		b.Fatal(err)
	}
	fc := ipc.NewFrameConn(raw, nil, nil)
	defer func() { _ = fc.Close() }()
	client := NewFrameCoreClient(fc)

	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := client.Hello(ctx, &emptypb.Empty{}); err != nil {
			b.Fatal(err)
		}
	}
}
