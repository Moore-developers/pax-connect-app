package core

import (
	"context"
	"testing"
	"time"

	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
)

type stubTickCoreServer struct {
	pb.UnimplementedPaxCoreServer
	hello *pb.HelloResponse
	usage *pb.UsageSnapshot
}

func (s *stubTickCoreServer) Hello(context.Context, *emptypb.Empty) (*pb.HelloResponse, error) {
	return s.hello, nil
}

func (s *stubTickCoreServer) ReadUsage(context.Context, *emptypb.Empty) (*pb.UsageSnapshot, error) {
	return s.usage, nil
}

func TestBuildLiveTickSplitsProxyAndDirectWithSession(t *testing.T) {
	srv := &stubTickCoreServer{
		hello: &pb.HelloResponse{ServiceStatus: "STARTED", SelectedTag: "pax-node-a"},
		usage: &pb.UsageSnapshot{
			Session:          "sess-42",
			ConnectionsKnown: true,
			Counters: []*pb.UsageCounter{
				{Tag: "pax-node-a", Upload: 1000, Download: 4000, Connections: 3},
				{Tag: "pax-node-b", Upload: 500, Download: 2000, Connections: 1},
				{Tag: "direct", Upload: 250, Download: 750, Connections: 2},
				{Tag: "blocked", Upload: 0, Download: 0, Connections: 0},
			},
		},
	}
	var prevUp, prevDown uint64
	tick := buildLiveTick(context.Background(), srv, &prevUp, &prevDown, time.Time{})
	if tick.Session != "sess-42" {
		t.Fatalf("Session=%q, want sess-42", tick.Session)
	}
	if tick.ProxyUpload != 1500 || tick.ProxyDownload != 6000 {
		t.Fatalf("Proxy=(%d,%d), want (1500,6000)", tick.ProxyUpload, tick.ProxyDownload)
	}
	if tick.DirectUpload != 250 || tick.DirectDownload != 750 {
		t.Fatalf("Direct=(%d,%d), want (250,750)", tick.DirectUpload, tick.DirectDownload)
	}
	if tick.UploadTotal != 1750 || tick.DownloadTotal != 6750 {
		t.Fatalf("Total=(%d,%d), want (1750,6750)", tick.UploadTotal, tick.DownloadTotal)
	}
	if tick.ActiveConnections != 6 || !tick.ConnectionsKnown {
		t.Fatalf("Conns=(%d,%v), want (6,true)", tick.ActiveConnections, tick.ConnectionsKnown)
	}
}
