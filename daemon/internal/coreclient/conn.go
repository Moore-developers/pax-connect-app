package coreclient

import (
	"context"
	"io"

	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"time"
)

func (s *Session) acquireClient(ctx context.Context) (pb.PaxCoreClient, uint64, bool, error) {
	s.connMu.Lock()
	if s.pooledClient != nil {
		client, gen := s.pooledClient, s.pooledGen
		s.connMu.Unlock()
		return client, gen, true, nil
	}
	s.connMu.Unlock()

	client, closer, err := s.connect(ctx)
	if err != nil {
		return nil, 0, false, err
	}

	s.connMu.Lock()
	if s.pooledClient != nil {
		existing, gen := s.pooledClient, s.pooledGen
		s.connMu.Unlock()
		if closer != nil {
			_ = closer.Close()
		}
		return existing, gen, true, nil
	}
	s.pooledGen++
	s.pooledClient = client
	s.pooledCloser = closer
	gen := s.pooledGen
	s.connMu.Unlock()
	return client, gen, false, nil
}

func (s *Session) invalidateClient(gen uint64) {
	var closer io.Closer
	s.connMu.Lock()
	if s.pooledClient != nil && (gen == 0 || s.pooledGen == gen) {
		closer = s.pooledCloser
		s.pooledClient = nil
		s.pooledCloser = nil
		s.pooledGen++
	}
	s.connMu.Unlock()
	if closer != nil {
		_ = closer.Close()
	}
}

func (s *Session) recordVerifiedRuntime(hello *pb.HelloResponse) {
	if hello == nil {
		return
	}
	s.connMu.Lock()
	if hello.ServiceStatus == "STARTED" {
		s.verifiedSession = hello.RuntimeSession
		s.verifiedTag = hello.SelectedTag
	} else {
		s.verifiedSession = ""
		s.verifiedTag = ""
	}
	s.connMu.Unlock()
}

// LastRuntimeSession returns the verified runtime session from the most recent
// authenticated Apply or SwitchRoute matching expectedTag, avoiding a redundant
// synchronous ObserveCore round-trip right after committing a route transition.
func (s *Session) LastRuntimeSession(expectedTag string) string {
	s.connMu.Lock()
	defer s.connMu.Unlock()
	if expectedTag != "" && s.verifiedTag == expectedTag {
		return s.verifiedSession
	}
	return ""
}

func (s *Session) verifyHello(hello *pb.HelloResponse) error {
	if hello.ProtocolVersion != 6 || hello.Fingerprint != s.fingerprint || s.fingerprint == "" || int(hello.OwnerPid) != s.ownerPID {
		return ErrIdentity
	}
	switch hello.ServiceStatus {
	case "IDLE", "STARTED", "FATAL":
		return nil
	default:
		return ErrUnavailable
	}
}

func (s *Session) openHello(ctx context.Context) (pb.PaxCoreClient, uint64, *pb.HelloResponse, error) {
	client, gen, reused, err := s.acquireClient(ctx)
	if err != nil {
		return nil, 0, nil, err
	}
	probe, done := context.WithTimeout(ctx, time.Second)
	hello, err := client.Hello(probe, &emptypb.Empty{})
	done()
	if err != nil && reused {
		s.invalidateClient(gen)
		client, gen, _, err = s.acquireClient(ctx)
		if err != nil {
			return nil, 0, nil, err
		}
		probe2, done2 := context.WithTimeout(ctx, time.Second)
		hello, err = client.Hello(probe2, &emptypb.Empty{})
		done2()
	}
	if err != nil {
		s.invalidateClient(gen)
		return nil, 0, nil, ErrUnavailable
	}
	if verifyErr := s.verifyHello(hello); verifyErr != nil {
		s.invalidateClient(gen)
		return nil, 0, nil, verifyErr
	}
	s.recordVerifiedRuntime(hello)
	return client, gen, hello, nil
}
