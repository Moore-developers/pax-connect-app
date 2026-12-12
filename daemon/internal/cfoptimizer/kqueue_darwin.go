//go:build darwin

package cfoptimizer

import (
	"context"
	"errors"
	"net/netip"
	"sort"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// KqueueOptions configures the non-blocking Darwin kqueue TCP scanner.
type KqueueOptions struct {
	InterfaceIndex int
	Port           int
	Concurrency    int
	MaxSYNPerSec   int
	InitialTimeout time.Duration
	AdaptiveCutoff bool
	MinCutoff      time.Duration
	MaxCutoff      time.Duration
}

var raiseNofileOnce sync.Once

func raiseNofileLimit() {
	raiseNofileOnce.Do(func() {
		var rlim unix.Rlimit
		if unix.Getrlimit(unix.RLIMIT_NOFILE, &rlim) != nil {
			return
		}
		target := uint64(16384)
		if rlim.Max < target {
			target = rlim.Max
		}
		if rlim.Cur < target {
			rlim.Cur = target
			_ = unix.Setrlimit(unix.RLIMIT_NOFILE, &rlim)
		}
	})
}

type kqSlot struct {
	fd       int
	ip       string
	started  time.Time
	deadline time.Time
}

// ProbeTCPKqueue probes thousands of literal IPs over a bound physical interface
// using a single Darwin kqueue event loop with zero goroutines per connection.
func ProbeTCPKqueue(ctx context.Context, ips []string, opts KqueueOptions, emit func(ip string, rtt time.Duration, err error)) error {
	if len(ips) == 0 {
		return nil
	}
	if opts.InterfaceIndex <= 0 {
		return ErrEnvironment
	}
	raiseNofileLimit()

	port := opts.Port
	if port <= 0 {
		port = 443
	}
	maxConc := opts.Concurrency
	if maxConc <= 0 {
		maxConc = 1024
	}
	if maxConc > 2048 {
		maxConc = 2048
	}
	maxRate := opts.MaxSYNPerSec
	if maxRate <= 0 {
		maxRate = 6000
	}
	timeout := opts.InitialTimeout
	if timeout <= 0 {
		timeout = 800 * time.Millisecond
	}
	minCut := opts.MinCutoff
	if minCut <= 0 {
		minCut = 180 * time.Millisecond
	}
	maxCut := opts.MaxCutoff
	if maxCut <= 0 {
		maxCut = 450 * time.Millisecond
	}

	kq, err := unix.Kqueue()
	if err != nil {
		return err
	}
	defer func() { _ = unix.Close(kq) }()

	inflight := make(map[int]*kqSlot, min(maxConc, len(ips)))
	defer func() {
		for fd := range inflight {
			_ = unix.Close(fd)
		}
	}()

	var rttSamples []time.Duration
	curTimeout := timeout
	curLimit := maxConc

	// Token bucket pacing to protect home router NAT tables from SYN floods.
	tokens := float64(min(128, curLimit))
	lastRefill := time.Now()
	maxTokens := float64(min(256, curLimit))

	nextIdx := 0
	events := make([]unix.Kevent_t, 256)
	changes := make([]unix.Kevent_t, 0, 256)
	pollTimeout := unix.Timespec{Sec: 0, Nsec: int64(15 * time.Millisecond)}

	updateAdaptive := func(rtt time.Duration) {
		if !opts.AdaptiveCutoff || len(rttSamples) >= 256 {
			return
		}
		rttSamples = append(rttSamples, rtt)
		if len(rttSamples) == 32 || len(rttSamples) == 64 || len(rttSamples) == 128 || len(rttSamples) == 256 {
			cp := append([]time.Duration(nil), rttSamples...)
			sort.Slice(cp, func(i, j int) bool { return cp[i] < cp[j] })
			p25 := cp[len(cp)/4]
			cut := time.Duration(float64(p25) * 2.2)
			if cut < minCut {
				cut = minCut
			}
			if cut > maxCut {
				cut = maxCut
			}
			if cut < curTimeout {
				curTimeout = cut
			}
		}
	}

	for nextIdx < len(ips) || len(inflight) > 0 {
		if err := ctx.Err(); err != nil {
			return err
		}

		now := time.Now()
		dt := now.Sub(lastRefill).Seconds()
		if dt > 0 {
			tokens += dt * float64(maxRate)
			if tokens > maxTokens {
				tokens = maxTokens
			}
			lastRefill = now
		}

		changes = changes[:0]
		for nextIdx < len(ips) && len(inflight) < curLimit && tokens >= 1.0 && len(changes) < 256 {
			ip := ips[nextIdx]
			addr, parseErr := netip.ParseAddr(ip)
			if parseErr != nil {
				nextIdx++
				emit(ip, 0, parseErr)
				continue
			}
			addr = addr.Unmap()

			af := unix.AF_INET
			level, opt := unix.IPPROTO_IP, unix.IP_BOUND_IF
			var sa unix.Sockaddr
			if addr.Is4() {
				sa = &unix.SockaddrInet4{Port: port, Addr: addr.As4()}
			} else {
				af = unix.AF_INET6
				level, opt = unix.IPPROTO_IPV6, unix.IPV6_BOUND_IF
				sa = &unix.SockaddrInet6{Port: port, Addr: addr.As16()}
			}

			fd, sockErr := unix.Socket(af, unix.SOCK_STREAM, 0)
			if sockErr != nil {
				if errors.Is(sockErr, syscall.EMFILE) || errors.Is(sockErr, syscall.ENFILE) || errors.Is(sockErr, syscall.ENOBUFS) {
					curLimit = max(64, curLimit/2)
					break
				}
				nextIdx++
				emit(ip, 0, sockErr)
				continue
			}
			if err := unix.SetNonblock(fd, true); err != nil {
				_ = unix.Close(fd)
				nextIdx++
				emit(ip, 0, err)
				continue
			}
			if err := unix.SetsockoptInt(fd, level, opt, opts.InterfaceIndex); err != nil {
				_ = unix.Close(fd)
				return ErrEnvironment
			}
			// Avoid TIME_WAIT accumulation on closed probe sockets.
			_ = unix.SetsockoptLinger(fd, unix.SOL_SOCKET, unix.SO_LINGER, &unix.Linger{Onoff: 1, Linger: 0})

			started := time.Now()
			connErr := unix.Connect(fd, sa)
			if connErr == nil {
				_ = unix.Close(fd)
				nextIdx++
				tokens -= 1.0
				rtt := time.Since(started)
				if rtt <= 0 {
					rtt = time.Microsecond
				}
				updateAdaptive(rtt)
				emit(ip, rtt, nil)
				continue
			}
			if errors.Is(connErr, syscall.ENOBUFS) || errors.Is(connErr, syscall.EADDRNOTAVAIL) {
				_ = unix.Close(fd)
				curLimit = max(64, curLimit/2)
				break
			}
			if !errors.Is(connErr, syscall.EINPROGRESS) {
				_ = unix.Close(fd)
				nextIdx++
				tokens -= 1.0
				emit(ip, 0, connErr)
				continue
			}

			nextIdx++
			tokens -= 1.0
			inflight[fd] = &kqSlot{
				fd:       fd,
				ip:       ip,
				started:  started,
				deadline: started.Add(curTimeout),
			}
			changes = append(changes, unix.Kevent_t{
				Ident:  uint64(fd),
				Filter: unix.EVFILT_WRITE,
				Flags:  unix.EV_ADD | unix.EV_ONESHOT,
			})
		}

		if len(inflight) == 0 && len(changes) == 0 {
			continue
		}

		n, keErr := unix.Kevent(kq, changes, events, &pollTimeout)
		if keErr != nil && !errors.Is(keErr, syscall.EINTR) {
			return keErr
		}

		completedAt := time.Now()
		for i := 0; i < n; i++ {
			ev := events[i]
			fd := int(ev.Ident)
			slot, ok := inflight[fd]
			if !ok {
				continue
			}
			delete(inflight, fd)
			if ev.Flags&unix.EV_ERROR != 0 {
				_ = unix.Close(fd)
				emit(slot.ip, 0, syscall.Errno(ev.Data))
				continue
			}
			soErr, gErr := unix.GetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_ERROR)
			_ = unix.Close(fd)
			if gErr != nil || soErr != 0 {
				if soErr != 0 {
					emit(slot.ip, 0, syscall.Errno(soErr))
				} else {
					emit(slot.ip, 0, gErr)
				}
				continue
			}
			rtt := completedAt.Sub(slot.started)
			if rtt <= 0 {
				rtt = time.Microsecond
			}
			updateAdaptive(rtt)
			emit(slot.ip, rtt, nil)
		}

		// Sweep timed-out sockets (respecting dynamically tightened cutoff).
		sweepNow := time.Now()
		for fd, slot := range inflight {
			if !sweepNow.Before(slot.deadline) || sweepNow.Sub(slot.started) >= curTimeout {
				delete(inflight, fd)
				_ = unix.Close(fd)
				emit(slot.ip, 0, context.DeadlineExceeded)
			}
		}

		// Slowly recover concurrency window if previously backed off.
		if curLimit < maxConc && len(inflight) < curLimit/2 {
			curLimit = min(maxConc, curLimit+32)
		}
	}

	return ctx.Err()
}
