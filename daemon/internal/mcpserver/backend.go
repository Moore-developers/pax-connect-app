package mcpserver

import (
	"context"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"sync"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/ipc"
	"pax-connect/daemon/internal/mcpinstall"
	"pax-connect/daemon/internal/processidentity"
)

type backend struct {
	conn  io.Closer
	rpc   paxClient
	hello *pb.HelloResponse
}

type verifiedTarget struct {
	sockets     []string
	fingerprint string
	enginePath  string
	ownerPath   string
}

type backendPool struct {
	mu      sync.Mutex
	target  *verifiedTarget
	current *backend
}

// acquire returns a warm, multiplexed Unix-socket gRPC connection in O(1) time.
// Bundle verification, UDS dial, Hello RPC, and process-identity checks run once
// per connection lifetime rather than on every tool call.
func (s *Server) acquire(ctx context.Context) (*backend, error) {
	s.pool.mu.Lock()
	defer s.pool.mu.Unlock()
	if s.pool.current != nil {
		return s.pool.current, nil
	}
	b, err := s.open(ctx)
	if err != nil {
		return nil, err
	}
	s.pool.current = b
	return b, nil
}

// invalidate drops a broken connection so the next call reconnects cleanly.
func (s *Server) invalidate(b *backend) {
	s.pool.mu.Lock()
	defer s.pool.mu.Unlock()
	if s.pool.current == b {
		s.pool.current = nil
		s.pool.target = nil
		if b != nil && b.conn != nil {
			_ = b.conn.Close()
		}
	}
}

// Close releases the persistent gRPC connection.
func (s *Server) Close() {
	s.pool.mu.Lock()
	b := s.pool.current
	s.pool.current = nil
	s.pool.target = nil
	s.pool.mu.Unlock()
	if b != nil && b.conn != nil {
		_ = b.conn.Close()
	}
}

// withBackend runs fn on a warm connection and transparently retries once if
// the daemon restarted and closed the cached Unix socket (idempotent reads only).
func (s *Server) withBackend(ctx context.Context, retryable bool, fn func(*backend) (map[string]any, error)) (map[string]any, error) {
	b, err := s.acquire(ctx)
	if err != nil {
		return nil, err
	}
	out, err := fn(b)
	if err != nil && retryable && isTransientTransport(err) {
		s.invalidate(b)
		b, err = s.acquire(ctx)
		if err != nil {
			return nil, err
		}
		out, err = fn(b)
	}
	if err != nil && isTransientTransport(err) {
		s.invalidate(b)
	}
	return out, err
}

func isTransientTransport(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, ipc.ErrFrameClosed) || err.Error() == "daemon_unavailable" {
		return true
	}
	code, _ := ipc.SplitFrameError(err.Error())
	return code == "unavailable"
}

func (s *Server) connect(ctx context.Context) (*backend, error) {
	target, err := s.resolveTargetLocked(ctx)
	if err != nil {
		return nil, err
	}
	rawConn, err := dialFirstEngine(ctx, target.sockets)
	if err != nil {
		return nil, errors.New("daemon_unavailable")
	}
	fc := ipc.NewFrameConn(rawConn, nil, nil)
	client := &frameRPCClient{fc: fc}
	hello, err := client.Hello(ctx, &pb.HelloRequest{
		ProtocolVersion: ipc.ProtocolVersion,
		ClientVersion:   "pax-mcp/2",
	})
	if err != nil {
		_ = fc.Close()
		return nil, err
	}
	if hello.ProtocolVersion != ipc.ProtocolVersion || hello.DaemonInstance == "" {
		_ = fc.Close()
		return nil, errors.New("protocol_mismatch")
	}
	if !slicesContain(hello.Capabilities, "paxd.user") {
		_ = fc.Close()
		return nil, errors.New("app_mismatch")
	}
	if target.fingerprint != "" {
		owner, ownerErr := processidentity.Read(int(hello.OwnerAppPid))
		ownerPath, pathErr := processidentity.Executable(int(hello.OwnerAppPid))
		if resolved, rErr := filepath.EvalSymlinks(ownerPath); rErr == nil {
			ownerPath = resolved
		}
		validUID := owner.UID == uint32(os.Geteuid()) || owner.UID == 0
		validPath := ownerPath == target.enginePath || ownerPath == target.ownerPath
		if ownerErr != nil || pathErr != nil || !validPath ||
			!processidentity.Alive(owner) || !validUID ||
			hello.ServiceFingerprint != target.fingerprint {
			_ = fc.Close()
			return nil, errors.New("app_mismatch")
		}
	}
	return &backend{
		conn:  fc,
		rpc:   client,
		hello: hello,
	}, nil
}

func dialFirstEngine(ctx context.Context, sockets []string) (net.Conn, error) {
	var lastErr error
	for _, sock := range sockets {
		conn, err := ipc.DialEngine(ctx, ipc.FrameSocketPath(sock))
		if err == nil {
			return conn, nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = errors.New("daemon_unavailable")
	}
	return nil, lastErr
}

// resolveTargetLocked caches bundle verification across reconnects in the same process.
func (s *Server) resolveTargetLocked(ctx context.Context) (*verifiedTarget, error) {
	if s.pool.target != nil {
		return s.pool.target, nil
	}
	if s.options.SocketPath != "" {
		t := &verifiedTarget{sockets: []string{s.options.SocketPath}}
		s.pool.target = t
		return t, nil
	}
	bundle := s.options.AppBundle
	if bundle == "" {
		bundle = "/Applications/PaxConnect.app"
	}
	verified, err := mcpinstall.Verify(ctx, bundle)
	if err != nil {
		return nil, err
	}
	if s.options.BundleCodeHash != "" && s.options.BundleCodeHash != verified.CodeHash {
		return nil, errors.New("app_mismatch")
	}
	sockets, err := verified.EngineSockets(ctx)
	if err != nil {
		return nil, err
	}
	enginePath, err := filepath.EvalSymlinks(filepath.Join(verified.Path, "Contents/MacOS/pax-engine"))
	if err != nil {
		return nil, errors.New("app_mismatch")
	}
	ownerPath, _ := filepath.EvalSymlinks(filepath.Join(verified.Path, "Contents/MacOS/PaxConnect"))
	t := &verifiedTarget{
		sockets:     sockets,
		fingerprint: verified.Fingerprint,
		enginePath:  enginePath,
		ownerPath:   ownerPath,
	}
	s.pool.target = t
	return t, nil
}

func slicesContain(values []string, want string) bool {
	for _, v := range values {
		if v == want {
			return true
		}
	}
	return false
}
