package coreclient

import (
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
)

type benchCoreServer struct {
	pb.UnimplementedPaxCoreServer
	fingerprint string
	ownerPID    int32
	batch       config.ObservationBatch
}

func (s *benchCoreServer) Hello(context.Context, *emptypb.Empty) (*pb.HelloResponse, error) {
	return &pb.HelloResponse{ProtocolVersion: 6, Fingerprint: s.fingerprint, OwnerPid: s.ownerPID, ServiceStatus: "STARTED"}, nil
}

func (s *benchCoreServer) ReadObservations(ctx context.Context, q *pb.ObservationRequest) (*pb.ObservationBatch, error) {
	out := &pb.ObservationBatch{Session: s.batch.Session, HighWater: s.batch.HighWater, Collecting: true}
	out.ProtoRecords = make([]*pb.ObservationProto, len(s.batch.Records))
	for i, e := range s.batch.Records {
		p := &pb.ObservationProto{
			Session:    e.Session,
			Sequence:   e.Sequence,
			AtUnixNano: e.At.UnixNano(),
			Kind:       e.Kind,
			Upload:     e.Upload,
			Download:   e.Download,
		}
		if e.Flow != nil {
			p.Flow = &pb.FlowFactProto{
				Key:               e.Flow.Key,
				Domain:            e.Flow.Domain,
				Ip:                e.Flow.IP,
				Port:              uint32(e.Flow.Port),
				Transport:         e.Flow.Transport,
				RouteId:           e.Flow.RouteID,
				RouteName:         e.Flow.RouteName,
				Direction:         e.Flow.Direction,
				Process:           e.Flow.Process,
				StartedAtUnixNano: e.Flow.StartedAt.UnixNano(),
			}
		}
		out.ProtoRecords[i] = p
	}
	return out, nil
}

func BenchmarkCoreClientReadObservations256(b *testing.B) {
	dir, err := os.MkdirTemp("/tmp", "paxb-")
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = os.RemoveAll(dir) }()
	sock := filepath.Join(dir, "c.sock")
	lis, err := net.Listen("unix", sock)
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = lis.Close() }()

	now := time.Now()
	records := make([]config.Observation, 256)
	for i := range records {
		records[i] = config.Observation{
			Session:  "bench-sess",
			Sequence: uint64(i + 1),
			At:       now,
			Kind:     "started",
			Flow: &config.FlowFact{
				Key:        fmt.Sprintf("bench-sess/1/%d", i),
				Domain:     "api.example.com",
				IP:         "93.184.216.34",
				Port:       443,
				Transport:  "tcp",
				RouteID:    "pax-node-1",
				RouteName:  "Tokyo 01",
				Direction:  "proxy",
				Process:    "/Applications/Safari.app/Contents/MacOS/Safari",
				StartedAt:  now,
			},
		}
	}

	srv := grpc.NewServer()
	pb.RegisterPaxCoreServer(srv, &benchCoreServer{
		fingerprint: "bench-fp",
		ownerPID:    42,
		batch:       config.ObservationBatch{Session: "bench-sess", HighWater: 256, Records: records},
	})
	go func() { _ = srv.Serve(lis) }()
	defer srv.Stop()

	dial := func(ctx context.Context, _ string) (net.Conn, error) {
		var d net.Dialer
		return d.DialContext(ctx, "unix", sock)
	}
	sess := New("bench-fp", 42, nil)
	sess.connect = func(ctx context.Context) (pb.PaxCoreClient, io.Closer, error) {
		probe, err := dial(ctx, "")
		if err != nil {
			return nil, nil, err
		}
		_ = probe.Close()
		conn, err := grpc.NewClient("passthrough:///bench-core", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(dial))
		if err != nil {
			return nil, nil, err
		}
		return pb.NewPaxCoreClient(conn), conn, nil
	}

	ctx := context.Background()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		got, err := sess.ReadObservationPage(ctx, config.ObservationRead{Session: "bench-sess", After: 0, Limit: 256})
		if err != nil || len(got.Records) != 256 {
			b.Fatalf("got=%d err=%v", len(got.Records), err)
		}
	}
}
