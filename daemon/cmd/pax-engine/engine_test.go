package main

import (
	"context"
	"log/slog"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/controller"
	"pax-connect/daemon/internal/ipc"
)

func TestRunEngineSingleProcessInProc(t *testing.T) {
	t.Setenv("PAX_FAST_TEST_DB", "1")
	dataDir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	sockDir, err := os.MkdirTemp("/tmp", "paxeng-e2e-*")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.RemoveAll(sockDir) }()
	sockPath := filepath.Join(sockDir, "engine.sock")
	coreSockPath := filepath.Join(sockDir, "core.sock")

	uid := uint32(os.Geteuid())
	home, _, cacheDir, _, err := ipc.ResolveUserPaths(uid)
	if err != nil {
		t.Fatalf("ResolveUserPaths: %v", err)
	}

	engineCtx, cancelEngine := context.WithCancel(context.Background())
	defer cancelEngine()
	errCh := make(chan error, 1)
	go func() {
		errCh <- runEngineContext(engineCtx, engineOptions{
			privileged:     false,
			inprocTestCore: true,
			ownerUID:       uid,
			homeDir:      home,
			dataDir:      dataDir,
			cacheDir:     cacheDir,
			socketPath:   sockPath,
			coreSocket:   coreSockPath,
			stateDir:     filepath.Join(sockDir, "core-state"),
			resourcesDir: filepath.Join(dataDir, "rulesets"),
			mixed:        "127.0.0.1:17890",
			mixedPort:    17890,
		}, slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelError})))
	}()

	// Wait for engine.sock to accept connections.
	var conn net.Conn
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		c, derr := net.Dial("unix", sockPath)
		if derr == nil {
			conn = c
			break
		}
		select {
		case rerr := <-errCh:
			t.Fatalf("runEngine exited early: %v", rerr)
		default:
		}
		time.Sleep(25 * time.Millisecond)
	}
	if conn == nil {
		t.Fatal("timed out waiting for engine.sock")
	}
	fc := ipc.NewFrameConn(conn, nil, nil)
	defer func() { _ = fc.Close() }()

	// Send Hello over 12B Raw UDS Frame.
	reqBytes, err := proto.Marshal(&pb.HelloRequest{ProtocolVersion: controller.ProtocolVersion, ClientVersion: "test/3.0"})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	respBytes, err := fc.Call(ctx, ipc.DaemonMsgHello, reqBytes)
	if err != nil {
		t.Fatalf("Hello over engine.sock: %v", err)
	}
	var hello pb.HelloResponse
	if err := proto.Unmarshal(respBytes, &hello); err != nil {
		t.Fatalf("unmarshal HelloResponse: %v", err)
	}
	if hello.GetProtocolVersion() != controller.ProtocolVersion || hello.GetServiceFingerprint() == "" {
		t.Fatalf("unexpected HelloResponse: %+v", &hello)
	}

	// Verify ZERO legacy JSON .wal files exist under history/journal.
	if entries, rerr := os.ReadDir(filepath.Join(dataDir, "history", "journal")); rerr == nil && len(entries) > 0 {
		t.Fatalf("expected zero JSON .wal files in single-process engine mode, found %d", len(entries))
	}

	// Single-process pax-engine always publishes its 4 KiB live.shm scalar page alongside engine.sock.
	if info, serr := os.Stat(filepath.Join(dataDir, "run", "live.shm")); serr != nil || info.Size() != 4096 {
		t.Fatalf("expected 4096B live.shm in single-process engine mode, info=%v err=%v", info, serr)
	}

	// Trigger clean context shutdown and confirm zero-error exit.
	_ = fc.Close()
	cancelEngine()
	select {
	case rerr := <-errCh:
		if rerr != nil {
			t.Fatalf("runEngineContext shutdown error: %v", rerr)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for pax-engine graceful shutdown")
	}
}

func TestRunEngineUnprivilegedAdvertisesProxyCoreWithoutLiveShm(t *testing.T) {
	t.Setenv("PAX_FAST_TEST_DB", "1")
	dataDir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	sockDir, err := os.MkdirTemp("/tmp", "paxeng-unpriv-*")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.RemoveAll(sockDir) }()
	sockPath := filepath.Join(sockDir, "engine.sock")

	uid := uint32(os.Geteuid())
	home, _, cacheDir, _, err := ipc.ResolveUserPaths(uid)
	if err != nil {
		t.Fatalf("ResolveUserPaths: %v", err)
	}

	engineCtx, cancelEngine := context.WithCancel(context.Background())
	defer cancelEngine()
	errCh := make(chan error, 1)
	go func() {
		errCh <- runEngineContext(engineCtx, engineOptions{
			privileged:     false,
			inprocTestCore: false,
			ownerUID:       uid,
			homeDir:        home,
			dataDir:        dataDir,
			cacheDir:       cacheDir,
			socketPath:     sockPath,
			stateDir:       filepath.Join(sockDir, "core-state"),
			resourcesDir:   filepath.Join(dataDir, "rulesets"),
			mixed:          "127.0.0.1:17890",
			mixedPort:      17890,
		}, slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelError})))
	}()

	var conn net.Conn
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		c, derr := net.Dial("unix", sockPath)
		if derr == nil {
			conn = c
			break
		}
		time.Sleep(25 * time.Millisecond)
	}
	if conn == nil {
		t.Fatal("timed out waiting for unprivileged engine.sock")
	}
	fc := ipc.NewFrameConn(conn, nil, nil)
	defer func() { _ = fc.Close() }()

	reqBytes, _ := proto.Marshal(&pb.HelloRequest{ProtocolVersion: controller.ProtocolVersion, ClientVersion: "test/3.0"})
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	respBytes, err := fc.Call(ctx, ipc.DaemonMsgHello, reqBytes)
	if err != nil {
		t.Fatalf("Hello over unprivileged engine.sock: %v", err)
	}
	var hello pb.HelloResponse
	if err := proto.Unmarshal(respBytes, &hello); err != nil {
		t.Fatalf("unmarshal HelloResponse: %v", err)
	}
	hasProxyCore := false
	for _, cap := range hello.GetCapabilities() {
		if cap == "proxy.core" {
			hasProxyCore = true
			break
		}
	}
	if !hasProxyCore {
		t.Fatalf("unprivileged engine Hello must advertise proxy.core to trigger password sheet; got %v", hello.GetCapabilities())
	}
	if _, serr := os.Stat(filepath.Join(dataDir, "run", "live.shm")); !os.IsNotExist(serr) {
		t.Fatalf("unprivileged pre-auth engine must not publish dummy live.shm; err=%v", serr)
	}

	_ = fc.Close()
	cancelEngine()
	select {
	case rerr := <-errCh:
		if rerr != nil {
			t.Fatalf("unprivileged shutdown error: %v", rerr)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for unprivileged pax-engine shutdown")
	}
}
