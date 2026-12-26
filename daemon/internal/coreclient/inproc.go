package coreclient

import (
	"context"
	"errors"
	"io"
	"net"

	"google.golang.org/grpc"
	"google.golang.org/grpc/metadata"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
)

type nopCloser struct{}

func (nopCloser) Close() error { return nil }

// NewInProcess constructs a coreclient.Session that dispatches all PaxCore RPCs
// directly in-memory against srv (zero UDS, zero protobuf framing, zero second Go process).
func NewInProcess(
	fingerprint string,
	ownerPID int,
	srv pb.PaxCoreServer,
	build func(context.Context, config.RouteConfig) (string, error),
) *Session {
	client := &inprocCoreClient{srv: srv}
	s := &Session{
		fingerprint: fingerprint,
		ownerPID:    ownerPID,
		build:       build,
		inprocSrv:   srv,
		connect: func(context.Context) (pb.PaxCoreClient, io.Closer, error) {
			if srv == nil {
				return nil, nil, ErrRequired
			}
			return client, nopCloser{}, nil
		},
		// Bypass cross-process SCM_RIGHTS shmring; use direct in-process Go channel streaming.
		ringDial: func(context.Context) (*net.UnixConn, error) {
			return nil, errSHMFallback
		},
	}
	return s
}

// IsInProcessCollecting reports whether this session is bound directly to an in-process
// PaxCore runtime that is actively collecting observations (enables zero-heartbeat coverage proof).
func (s *Session) IsInProcessCollecting() bool {
	if s == nil || s.inprocSrv == nil {
		return false
	}
	if rt, ok := s.inprocSrv.(interface{ IsCollecting() bool }); ok {
		return rt.IsCollecting()
	}
	return false
}

type inprocCoreClient struct {
	srv pb.PaxCoreServer
}

func (c *inprocCoreClient) VerifyCurrentPath(ctx context.Context, in *pb.CurrentPathRequest, _ ...grpc.CallOption) (*pb.CurrentPathResult, error) {
	return c.srv.VerifyCurrentPath(ctx, in)
}

func (c *inprocCoreClient) ReadObservations(ctx context.Context, in *pb.ObservationRequest, _ ...grpc.CallOption) (*pb.ObservationBatch, error) {
	return c.srv.ReadObservations(ctx, in)
}

func (c *inprocCoreClient) ReadUsage(ctx context.Context, in *emptypb.Empty, _ ...grpc.CallOption) (*pb.UsageSnapshot, error) {
	return c.srv.ReadUsage(ctx, in)
}

func (c *inprocCoreClient) Hello(ctx context.Context, in *emptypb.Empty, _ ...grpc.CallOption) (*pb.HelloResponse, error) {
	return c.srv.Hello(ctx, in)
}

func (c *inprocCoreClient) ApplyProfile(ctx context.Context, in *pb.ApplyProfileRequest, _ ...grpc.CallOption) (*pb.ApplyProfileResponse, error) {
	return c.srv.ApplyProfile(ctx, in)
}

func (c *inprocCoreClient) UpdateRouting(ctx context.Context, in *pb.ApplyProfileRequest, _ ...grpc.CallOption) (*pb.ApplyProfileResponse, error) {
	return c.srv.UpdateRouting(ctx, in)
}

func (c *inprocCoreClient) ClearProfile(ctx context.Context, in *emptypb.Empty, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	return c.srv.ClearProfile(ctx, in)
}

func (c *inprocCoreClient) IdentifyTUNOwner(ctx context.Context, in *pb.IdentifyTUNOwnerRequest, _ ...grpc.CallOption) (*pb.IdentifyTUNOwnerResponse, error) {
	return c.srv.IdentifyTUNOwner(ctx, in)
}

func (c *inprocCoreClient) SelectRoute(ctx context.Context, in *pb.SelectRouteRequest, _ ...grpc.CallOption) (*pb.SelectRouteResponse, error) {
	return c.srv.SelectRoute(ctx, in)
}

func (c *inprocCoreClient) SetPaused(ctx context.Context, in *pb.SetPausedRequest, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	return c.srv.SetPaused(ctx, in)
}

func (c *inprocCoreClient) SetBypassGuard(ctx context.Context, in *pb.SetBypassGuardRequest, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	return c.srv.SetBypassGuard(ctx, in)
}

func (c *inprocCoreClient) Shutdown(ctx context.Context, in *emptypb.Empty, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	return c.srv.Shutdown(ctx, in)
}

type nativeObservationStreamer interface {
	StreamObservationsNative(ctx context.Context, req config.ObservationRead, onBatch func(config.ObservationBatch) error) error
}

func (c *inprocCoreClient) StreamObservationsNative(ctx context.Context, req config.ObservationRead, onBatch func(config.ObservationBatch) error) (bool, error) {
	native, ok := c.srv.(nativeObservationStreamer)
	if !ok {
		return false, nil
	}
	return true, native.StreamObservationsNative(ctx, req, onBatch)
}

func (c *inprocCoreClient) StreamObservations(ctx context.Context, in *pb.ObservationRequest, _ ...grpc.CallOption) (grpc.ServerStreamingClient[pb.ObservationBatch], error) {
	stream := &inprocObsStream{
		ctx:  ctx,
		ch:   make(chan *pb.ObservationBatch, 16),
		done: make(chan error, 1),
	}
	go func() {
		err := c.srv.StreamObservations(in, stream)
		stream.done <- err
		close(stream.ch)
	}()
	return stream, nil
}

type inprocObsStream struct {
	grpc.ServerStream
	grpc.ClientStream
	ctx  context.Context
	ch   chan *pb.ObservationBatch
	done chan error
}

func (s *inprocObsStream) Context() context.Context       { return s.ctx }
func (s *inprocObsStream) SetHeader(metadata.MD) error    { return nil }
func (s *inprocObsStream) SendHeader(metadata.MD) error   { return nil }
func (s *inprocObsStream) SetTrailer(metadata.MD)         {}
func (s *inprocObsStream) Header() (metadata.MD, error)   { return nil, nil }
func (s *inprocObsStream) Trailer() metadata.MD           { return nil }
func (s *inprocObsStream) CloseSend() error               { return nil }
func (s *inprocObsStream) SendMsg(any) error              { return nil }
func (s *inprocObsStream) RecvMsg(any) error              { return errors.New("inproc_recvmsg_unused") }

func (s *inprocObsStream) Send(b *pb.ObservationBatch) error {
	select {
	case s.ch <- b:
		return nil
	case <-s.ctx.Done():
		return s.ctx.Err()
	}
}

func (s *inprocObsStream) Recv() (*pb.ObservationBatch, error) {
	select {
	case b, ok := <-s.ch:
		if ok {
			return b, nil
		}
		if err := <-s.done; err != nil {
			return nil, err
		}
		return nil, io.EOF
	case <-s.ctx.Done():
		return nil, s.ctx.Err()
	}
}
