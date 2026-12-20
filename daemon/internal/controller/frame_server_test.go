package controller

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/ipc"
)

func TestServeDaemonFrameUnaryAndWatchPush(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "pax-daemon-frame-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	sock := filepath.Join(dir, "pax-frame.sock")

	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	state := New("0.1.0-test", "fp-test")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _ = ServeDaemonFrame(ctx, ln, state) }()

	rawConn, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	events := make(chan *pb.WatchEvent, 4)
	fc := ipc.NewFrameConn(rawConn, nil, func(msgType uint16, payload []byte) {
		if msgType == ipc.DaemonMsgWatchEvent {
			var ev pb.WatchEvent
			if proto.Unmarshal(payload, &ev) == nil {
				events <- &ev
			}
		}
	})
	defer func() { _ = fc.Close() }()

	reqBytes, _ := proto.Marshal(&pb.HelloRequest{
		ProtocolVersion: ProtocolVersion,
		ClientVersion:   "test/1",
	})
	respBytes, err := fc.Call(ctx, ipc.DaemonMsgHello, reqBytes)
	if err != nil {
		t.Fatalf("Hello frame call: %v", err)
	}
	var hello pb.HelloResponse
	if err := proto.Unmarshal(respBytes, &hello); err != nil {
		t.Fatalf("unmarshal HelloResponse: %v", err)
	}
	if hello.ProtocolVersion != ProtocolVersion || hello.ServiceFingerprint != "fp-test" {
		t.Fatalf("unexpected HelloResponse: %+v", &hello)
	}

	// Start Watch push stream and verify initial snapshot arrives as push frame.
	watchReq, _ := proto.Marshal(&pb.WatchRequest{FromSeq: hello.SnapshotSeq})
	if _, err := fc.Call(ctx, ipc.DaemonMsgWatch, watchReq); err != nil {
		t.Fatalf("Watch frame call: %v", err)
	}
	select {
	case ev := <-events:
		if ev.GetSnapshot() == nil {
			t.Fatalf("expected initial snapshot push event, got %+v", ev)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for initial WatchEvent push")
	}

	// Verify protocol mismatch maps to failed_precondition:<msg>.
	badHello, _ := proto.Marshal(&pb.HelloRequest{ProtocolVersion: 1, ClientVersion: "old"})
	_, err = fc.Call(ctx, ipc.DaemonMsgHello, badHello)
	if err == nil {
		t.Fatal("expected protocol mismatch error")
	}
	code, _ := ipc.SplitFrameError(err.Error())
	if code != "failed_precondition" {
		t.Fatalf("expected failed_precondition code, got %q (raw=%q)", code, err.Error())
	}
}
