//go:build darwin

package coreclient

import (
	"context"
	"errors"
	"net"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/shmring"
)

const (
	RingSocket       = Socket + ".ring"
	shmRingHeartbeat = 500 * time.Millisecond
	shmRingReadBatch = 256
)

var errSHMFallback = errors.New("coreclient: fallback to grpc stream")

func dialRootUnix(ctx context.Context, path string) (*net.UnixConn, error) {
	c, err := (&net.Dialer{}).DialContext(ctx, "unix", path)
	if err != nil {
		if errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ECONNREFUSED) {
			return nil, ErrRequired
		}
		return nil, ErrUnavailable
	}
	u, ok := c.(*net.UnixConn)
	if !ok {
		_ = c.Close()
		return nil, ErrIdentity
	}
	raw, err := u.SyscallConn()
	if err != nil {
		_ = c.Close()
		return nil, ErrIdentity
	}
	var authErr error
	err = raw.Control(func(fd uintptr) {
		cred, e := unix.GetsockoptXucred(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERCRED)
		if e != nil || cred.Uid != 0 {
			authErr = ErrIdentity
		}
	})
	if err != nil || authErr != nil {
		_ = c.Close()
		return nil, ErrIdentity
	}
	return u, nil
}

// streamObservationsSHM attaches to pax-core's lock-free mmap SPSC ring via SCM_RIGHTS
// and streams batches directly from shared memory. Returns errSHMFallback if the ring is
// unavailable, mismatched, or overruns so the caller seamlessly falls back to gRPC.
func (s *Session) streamObservationsSHM(ctx context.Context, q config.ObservationRead, onBatch func(config.ObservationBatch) error) error {
	if q.ResetToken != "" || q.Session == "" {
		return errSHMFallback
	}
	dial := s.ringDial
	if dial == nil {
		dial = func(ctx context.Context) (*net.UnixConn, error) {
			return dialRootUnix(ctx, RingSocket)
		}
	}
	conn, err := dial(ctx)
	if err != nil {
		return errSHMFallback
	}
	defer func() { _ = conn.Close() }()

	_ = conn.SetReadDeadline(time.Now().Add(time.Second))
	fd, meta, err := shmring.RecvFD(conn)
	if err != nil {
		return errSHMFallback
	}
	ring, err := shmring.OpenFD(fd)
	if err != nil {
		return errSHMFallback
	}
	defer func() { _ = ring.Close() }()

	session := string(meta)
	if session != "" && session != q.Session {
		return errSHMFallback
	}
	if session == "" {
		session = q.Session
	}

	// Cancel-safe wake reader: close conn when ctx ends so blocked Read returns immediately.
	stopWatch := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stopWatch()

	after := q.After
	lastOverruns := ring.Overruns()
	buf := make([]config.Observation, 0, shmRingReadBatch)
	wakeBuf := make([]byte, 64)

	for {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		recs, err := ring.ReadObservations(buf[:0], shmRingReadBatch)
		if err != nil {
			return errSHMFallback
		}
		if ring.Overruns() != lastOverruns {
			return errSHMFallback
		}
		if len(recs) > 0 {
			// Skip any records already committed prior to ring attachment.
			filtered := recs[:0]
			for i := range recs {
				if recs[i].Session != session {
					return errSHMFallback
				}
				if recs[i].Sequence <= after {
					continue
				}
				if after > 0 && recs[i].Sequence != after+1 {
					return errSHMFallback
				}
				after = recs[i].Sequence
				filtered = append(filtered, recs[i])
			}
			if len(filtered) > 0 {
				out := make([]config.Observation, len(filtered))
				copy(out, filtered)
				batch := config.ObservationBatch{
					Session:    session,
					HighWater:  after,
					Collecting: ring.Collecting(),
					Records:    out,
				}
				if err := onBatch(batch); err != nil {
					return err
				}
			}
			if len(recs) == shmRingReadBatch {
				continue
			}
		}
		_ = conn.SetReadDeadline(time.Now().Add(shmRingHeartbeat))
		_, err = conn.Read(wakeBuf)
		if err != nil {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			var netErr net.Error
			if errors.As(err, &netErr) && netErr.Timeout() {
				// Heartbeat: keep coverage span alive while idle.
				if err := onBatch(config.ObservationBatch{
					Session:    session,
					HighWater:  after,
					Collecting: ring.Collecting(),
				}); err != nil {
					return err
				}
				continue
			}
			return errSHMFallback
		}
	}
}
