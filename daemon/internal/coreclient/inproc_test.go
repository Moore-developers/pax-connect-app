package coreclient

import (
	"context"
	"os"
	"sync"
	"testing"
	"time"

	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
)

type fakeInprocCoreServer struct {
	pb.UnimplementedPaxCoreServer
	mu          sync.Mutex
	fingerprint string
	ownerPID    int
	status      string
	selected    string
	session     string
	batches     []*pb.ObservationBatch
	shutdown    bool
}

func (f *fakeInprocCoreServer) Hello(context.Context, *emptypb.Empty) (*pb.HelloResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return &pb.HelloResponse{
		ProtocolVersion: 6,
		CoreVersion:     "3.0.0-stage1",
		Fingerprint:     f.fingerprint,
		OwnerPid:        int32(f.ownerPID),
		ServiceStatus:   f.status,
		RuntimeSession:  f.session,
		SelectedTag:     f.selected,
	}, nil
}

func (f *fakeInprocCoreServer) ApplyProfile(_ context.Context, req *pb.ApplyProfileRequest) (*pb.ApplyProfileResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.status = "STARTED"
	f.session = "sess-inproc"
	f.selected = "route-a"
	return &pb.ApplyProfileResponse{Revision: req.Revision}, nil
}

func (f *fakeInprocCoreServer) ClearProfile(context.Context, *emptypb.Empty) (*emptypb.Empty, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.status = "IDLE"
	return &emptypb.Empty{}, nil
}

func (f *fakeInprocCoreServer) Shutdown(context.Context, *emptypb.Empty) (*emptypb.Empty, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.status = "IDLE"
	f.shutdown = true
	return &emptypb.Empty{}, nil
}

func (f *fakeInprocCoreServer) StreamObservations(_ *pb.ObservationRequest, stream pb.PaxCore_StreamObservationsServer) error {
	for _, b := range f.batches {
		if err := stream.Send(b); err != nil {
			return err
		}
	}
	<-stream.Context().Done()
	return stream.Context().Err()
}

func TestNewInProcessSessionAndStreaming(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()

	srv := &fakeInprocCoreServer{
		fingerprint: "deadbeef",
		ownerPID:    os.Getpid(),
		status:      "IDLE",
		batches: []*pb.ObservationBatch{
			{
				Session:    "sess-inproc",
				HighWater:  1,
				Collecting: true,
				ProtoRecords: []*pb.ObservationProto{
					{
						Session:    "sess-inproc",
						Sequence:   1,
						AtUnixNano: time.Now().UnixNano(),
						Kind:       "flow_snapshot",
					},
				},
			},
		},
	}

	sess := NewInProcess("deadbeef", os.Getpid(), srv, func(_ context.Context, _ config.RouteConfig) (string, error) {
		return `{"outbounds":[{"tag":"route-a","type":"direct"}]}`, nil
	})

	if err := sess.Ready(ctx); err != nil {
		t.Fatalf("Ready: %v", err)
	}

	var got []config.ObservationBatch
	streamCtx, stopStream := context.WithCancel(ctx)
	err := sess.StreamObservations(streamCtx, config.ObservationRead{Session: "sess-inproc", After: 0}, func(b config.ObservationBatch) error {
		got = append(got, b)
		stopStream()
		return nil
	})
	if err != nil && streamCtx.Err() == nil {
		t.Fatalf("StreamObservations: %v", err)
	}
	if len(got) != 1 || len(got[0].Records) != 1 || got[0].Records[0].Sequence != 1 {
		t.Fatalf("unexpected streamed batches: %+v", got)
	}

	if err := sess.Clear(ctx); err != nil {
		t.Fatalf("Clear: %v", err)
	}
	if err := sess.Shutdown(ctx); err != nil {
		t.Fatalf("Shutdown: %v", err)
	}
	if !srv.shutdown {
		t.Fatal("expected Shutdown to propagate in-process")
	}
}
