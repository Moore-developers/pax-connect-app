package core

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
)

func TestStartInProcessLifecycleAndZeroGRPC(t *testing.T) {
	ctx := context.Background()
	tmp := t.TempDir()
	rt := &fakeRuntime{state: "IDLE"}
	ip, err := startInProcess(ctx, Options{
		OwnerPID:  os.Getpid(),
		OwnerUID:  os.Geteuid(),
		Socket:    filepath.Join(tmp, "core.sock"),
		State:     filepath.Join(tmp, "state"),
		Version:   "3.0.0-stage1",
		MixedPort: 17890,
	}, rt, func(_ context.Context, raw []byte, _ string, _ int) (string, error) {
		return string(raw), nil
	}, false, host{
		euid: os.Geteuid,
	})
	if err != nil {
		t.Fatalf("startInProcess: %v", err)
	}
	defer func() { _ = ip.Close() }()

	if ip.Fingerprint() == "" {
		t.Fatal("expected non-empty executable fingerprint")
	}
	hello, err := ip.Server().Hello(ctx, &emptypb.Empty{})
	if err != nil {
		t.Fatalf("Hello: %v", err)
	}
	if hello.ServiceStatus != "IDLE" || int(hello.OwnerPid) != os.Getpid() || hello.Fingerprint != ip.Fingerprint() {
		t.Fatalf("unexpected hello: %+v", hello)
	}

	// Ensure no legacy gRPC core.sock was bound.
	if _, err := os.Stat(filepath.Join(tmp, "core.sock")); !os.IsNotExist(err) {
		t.Fatalf("legacy gRPC core.sock must not exist in in-process mode, err=%v", err)
	}

	if _, err := ip.Server().ApplyProfile(ctx, &pb.ApplyProfileRequest{ProfileJson: `{"ok":true}`, Revision: 7}); err != nil {
		t.Fatalf("ApplyProfile: %v", err)
	}
	hello, _ = ip.Server().Hello(ctx, &emptypb.Empty{})
	if hello.ServiceStatus != "STARTED" {
		t.Fatalf("expected STARTED after ApplyProfile, got %s", hello.ServiceStatus)
	}

	if _, err := ip.Server().ClearProfile(ctx, &emptypb.Empty{}); err != nil {
		t.Fatalf("ClearProfile: %v", err)
	}
	hello, _ = ip.Server().Hello(ctx, &emptypb.Empty{})
	if hello.ServiceStatus != "IDLE" {
		t.Fatalf("expected IDLE after ClearProfile, got %s", hello.ServiceStatus)
	}

	if _, err := ip.Server().Shutdown(ctx, &emptypb.Empty{}); err != nil {
		t.Fatalf("Shutdown: %v", err)
	}
	select {
	case <-ip.Done():
	default:
		t.Fatal("expected Done channel to close after Shutdown")
	}
}
