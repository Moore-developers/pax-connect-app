package mcpserver

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"sync"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/ipc"
	"pax-connect/daemon/internal/mcpinstall"
	"pax-connect/daemon/internal/processidentity"
)

type backend struct {
	conn  *grpc.ClientConn
	rpc   pb.PaxServiceClient
	ai    pb.AIUsageServiceClient
	hello *pb.HelloResponse
}

type verifiedTarget struct {
	socket      string
	fingerprint string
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
	code := status.Code(err)
	return code == codes.Unavailable || err.Error() == "daemon_unavailable"
}

func (s *Server) connect(ctx context.Context) (*backend, error) {
	target, err := s.resolveTargetLocked(ctx)
	if err != nil {
		return nil, err
	}
	conn, err := grpc.NewClient(
		"passthrough:///pax-user",
		grpc.WithTransportCredentials(insecure.NewCredentials()),
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return ipc.DialUser(ctx, target.socket)
		}),
		grpc.WithDefaultCallOptions(grpc.MaxCallRecvMsgSize(8<<20)),
	)
	if err != nil {
		return nil, errors.New("daemon_unavailable")
	}
	rpc := pb.NewPaxServiceClient(conn)
	hello, err := rpc.Hello(ctx, &pb.HelloRequest{
		ProtocolVersion: ipc.ProtocolVersion,
		ClientVersion:   "pax-mcp/2",
	})
	if err != nil {
		_ = conn.Close()
		return nil, err
	}
	if hello.ProtocolVersion != ipc.ProtocolVersion || hello.DaemonInstance == "" {
		_ = conn.Close()
		return nil, errors.New("protocol_mismatch")
	}
	if !slicesContain(hello.Capabilities, "paxd.user") {
		_ = conn.Close()
		return nil, errors.New("app_mismatch")
	}
	if target.fingerprint != "" {
		owner, ownerErr := processidentity.Read(int(hello.OwnerAppPid))
		ownerPath, pathErr := processidentity.Executable(int(hello.OwnerAppPid))
		if ownerErr != nil || pathErr != nil || ownerPath != target.ownerPath ||
			!processidentity.Alive(owner) || owner.UID != uint32(os.Geteuid()) ||
			hello.ServiceFingerprint != target.fingerprint {
			_ = conn.Close()
			return nil, errors.New("app_mismatch")
		}
	}
	return &backend{
		conn:  conn,
		rpc:   rpc,
		ai:    pb.NewAIUsageServiceClient(conn),
		hello: hello,
	}, nil
}

// resolveTargetLocked caches bundle verification across reconnects in the same process.
func (s *Server) resolveTargetLocked(ctx context.Context) (*verifiedTarget, error) {
	if s.pool.target != nil {
		return s.pool.target, nil
	}
	if s.options.SocketPath != "" {
		t := &verifiedTarget{socket: s.options.SocketPath}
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
	socket, err := verified.Socket(ctx)
	if err != nil {
		return nil, err
	}
	ownerPath, err := filepath.EvalSymlinks(filepath.Join(verified.Path, "Contents/MacOS/PaxConnect"))
	if err != nil {
		return nil, errors.New("app_mismatch")
	}
	t := &verifiedTarget{socket: socket, fingerprint: verified.Fingerprint, ownerPath: ownerPath}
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
