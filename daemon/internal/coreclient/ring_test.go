//go:build darwin

package coreclient

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/shmring"
)

func TestStreamObservationsSHMReceivesBatchesAndFallsBackOnGap(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "pax-cc-ring-")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.RemoveAll(dir) }()

	prod, err := shmring.Create(dir, 16384)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = prod.Close() }()
	prod.SetCollecting(true)

	sock := filepath.Join(dir, "core.sock.ring")
	lis, err := net.ListenUnix("unix", &net.UnixAddr{Name: sock, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = lis.Close() }()

	wakeConnCh := make(chan *net.UnixConn, 1)
	go func() {
		conn, err := lis.AcceptUnix()
		if err != nil {
			return
		}
		if err := shmring.SendFD(conn, prod.FD(), []byte("s1")); err != nil {
			_ = conn.Close()
			return
		}
		wakeConnCh <- conn
	}()

	now := time.Now()
	for seq := uint64(1); seq <= 3; seq++ {
		prod.WriteObservation(&config.Observation{
			Session:  "s1",
			Sequence: seq,
			At:       now,
			Kind:     "started",
			Flow:     &config.FlowFact{Key: "s1/1/1", Domain: "example.com", StartedAt: now},
		})
	}

	sess := New("fp", 1, nil)
	sess.ringDial = func(ctx context.Context) (*net.UnixConn, error) {
		return net.DialUnix("unix", nil, &net.UnixAddr{Name: sock, Net: "unix"})
	}

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	var got []uint64
	err = sess.streamObservationsSHM(ctx, config.ObservationRead{Session: "s1", After: 0}, func(b config.ObservationBatch) error {
		for _, r := range b.Records {
			got = append(got, r.Sequence)
		}
		if len(got) == 3 {
			// Push a sequence gap (seq 10 instead of 4) and wake consumer; should trigger fallback.
			prod.WriteObservation(&config.Observation{
				Session:  "s1",
				Sequence: 10,
				At:       now,
				Kind:     "closed",
			})
			select {
			case c := <-wakeConnCh:
				_, _ = c.Write([]byte{1})
				defer func() { _ = c.Close() }()
			default:
			}
		}
		return nil
	})
	if err != errSHMFallback {
		t.Fatalf("expected errSHMFallback on sequence gap, got %v", err)
	}
	if len(got) != 3 || got[0] != 1 || got[1] != 2 || got[2] != 3 {
		t.Fatalf("unexpected sequences: %v", got)
	}
}
