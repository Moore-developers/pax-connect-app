package controller

import (
	"encoding/json"
	"net"
	"testing"

	"pax-connect/daemon/internal/ipc"
)

func TestStoreCommittedHubBroadcastsRoutesAndUserAlert(t *testing.T) {
	c := New("test", "fp")
	serverSide, clientSide := net.Pipe()
	defer func() {
		_ = serverSide.Close()
		_ = clientSide.Close()
	}()

	sConn := ipc.NewFrameConn(serverSide, nil, nil)
	c.registerFrameConn(sConn)
	defer c.unregisterFrameConn(sConn)

	// 1. StoreDomainRoutes broadcast via maybeBroadcastRoutesCommitted (deduplicated).
	c.maybeBroadcastRoutesCommitted(42)
	c.maybeBroadcastRoutesCommitted(42) // duplicate must be suppressed

	f, err := ipc.ReadFrame(clientSide)
	if err != nil {
		t.Fatalf("read routes frame: %v", err)
	}
	if f.MsgType != ipc.DaemonMsgStoreCommitted || f.ReqID != 0 {
		t.Fatalf("unexpected frame header: type=%d req=%d", f.MsgType, f.ReqID)
	}
	mask, rev, ok := ipc.DecodeStoreCommitted(f.Payload)
	if !ok || mask != ipc.StoreDomainRoutes || rev != 42 {
		t.Fatalf("unexpected StoreCommitted payload: mask=%d rev=%d ok=%v", mask, rev, ok)
	}

	// 2. UserAlert (402) broadcast.
	done := make(chan struct{})
	go func() {
		c.BroadcastUserAlert("pax.test.1", "Pax Connect · 测试", "内容体")
		close(done)
	}()

	af, err := ipc.ReadFrame(clientSide)
	if err != nil {
		t.Fatalf("read alert frame: %v", err)
	}
	<-done
	if af.MsgType != ipc.DaemonMsgUserAlert || af.ReqID != 0 {
		t.Fatalf("unexpected alert header: type=%d req=%d", af.MsgType, af.ReqID)
	}
	var decoded UserAlert
	if err := json.Unmarshal(af.Payload, &decoded); err != nil {
		t.Fatalf("unmarshal alert: %v", err)
	}
	if decoded.ID != "pax.test.1" || decoded.Title != "Pax Connect · 测试" || decoded.Body != "内容体" {
		t.Fatalf("unexpected decoded alert: %+v", decoded)
	}
}
