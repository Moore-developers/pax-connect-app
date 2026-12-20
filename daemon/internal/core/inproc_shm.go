//go:build darwin

package core

import (
	"context"
	"time"

	"pax-connect/daemon/internal/shmring"
)

// StartLiveShmPump opens the 4 KiB Seqlock shared-memory scalar page at shmPath and
// keeps it synchronized with the in-process core runtime.
// When proxy status is IDLE/OFF, zero updates are written after the initial state
// publication (0 syscalls, 0 wakeups). When STARTED, scalar counters are written
// every 1 second with 2 atomic stores (~3 ns) directly into MAP_SHARED memory.
func (ip *InProcess) StartLiveShmPump(ctx context.Context, shmPath string, ownerUID uint32) (*shmring.LiveShm, error) {
	shm, err := shmring.CreateLiveShm(shmPath, ownerUID)
	if err != nil {
		return nil, err
	}

	var prevUp, prevDown uint64
	var prevAt time.Time
	var lastStatus uint32 = 999
	var lastUp, lastDown, lastConns uint64
	var idleZeroTicks int

	publish := func(force bool) {
		tick := buildLiveTick(ctx, ip.server, &prevUp, &prevDown, prevAt)
		prevAt = time.Now()
		st := mapLiveShmStatus(tick.ServiceStatus)
		if !force && st == shmring.LiveStatusOff && lastStatus == shmring.LiveStatusOff {
			idleZeroTicks++
			return
		}
		if tick.UploadBps == 0 && tick.DownloadBps == 0 && st == lastStatus &&
			tick.UploadTotal == lastUp && tick.DownloadTotal == lastDown && tick.ActiveConnections == lastConns {
			idleZeroTicks++
			if !force {
				return
			}
		} else {
			idleZeroTicks = 0
		}
		var flags uint32
		if tick.ConnectionsKnown {
			flags |= shmring.LiveFlagConnsKnown
		}
		if st == shmring.LiveStatusFatal || st == shmring.LiveStatusDegraded {
			flags |= shmring.LiveFlagHasProblem
		}
		var routes []shmring.LiveRouteSlot
		if len(tick.Routes) > 0 {
			routes = make([]shmring.LiveRouteSlot, 0, min(len(tick.Routes), shmring.LiveShmMaxRoutes))
			for tag, c := range tick.Routes {
				routes = append(routes, shmring.LiveRouteSlot{
					Tag:      tag,
					Upload:   c.Up,
					Download: c.Down,
				})
				if len(routes) >= shmring.LiveShmMaxRoutes {
					break
				}
			}
		}
		shm.Write(shmring.LiveScalarSnapshot{
			UpdatedMs:         tick.AtMs,
			Status:            st,
			Flags:             flags,
			SessionHash:       shmring.LiveShmHash(tick.Session),
			SelectedRouteHash: shmring.LiveShmHash(tick.SelectedTag),
			ActiveConns:       tick.ActiveConnections,
			UploadTotal:       tick.UploadTotal,
			DownloadTotal:     tick.DownloadTotal,
			ProxyUpload:       tick.ProxyUpload,
			ProxyDownload:     tick.ProxyDownload,
			DirectUpload:      tick.DirectUpload,
			DirectDownload:    tick.DirectDownload,
			UploadBps:         tick.UploadBps,
			DownloadBps:       tick.DownloadBps,
			Routes:            routes,
		})
		lastStatus = st
		lastUp = tick.UploadTotal
		lastDown = tick.DownloadTotal
		lastConns = tick.ActiveConnections
	}

	publish(true)
	go func() {
		var ticker *time.Ticker
		var tickC <-chan time.Time
		stopTicker := func() {
			if ticker != nil {
				ticker.Stop()
				ticker = nil
				tickC = nil
			}
		}
		defer stopTicker()
		trafficAwaker, _ := ip.runtime.(interface{ ArmTrafficWake() <-chan struct{} })
		byteReader, _ := ip.runtime.(liveByteTotalsRuntime)
		for {
			stateCh := ip.server.stateChanged()
			var trafficWake <-chan struct{}
			if lastStatus == shmring.LiveStatusOff && !ip.server.isActive() {
				stopTicker()
			} else if idleZeroTicks >= 2 && trafficAwaker != nil {
				// Proxy is ON but 0 B/s for >=2s: stop 1Hz ticker and park on byte-arrival edge.
				stopTicker()
				trafficWake = trafficAwaker.ArmTrafficWake()
				if byteReader != nil {
					curUp, curDown := byteReader.LiveByteTotals()
					if curUp != lastUp || curDown != lastDown {
						idleZeroTicks = 0
						publish(true)
						if fn := ip.onTrafficWake.Load(); fn != nil && *fn != nil {
							(*fn)()
						}
						continue
					}
				}
			} else if ticker == nil {
				ticker = time.NewTicker(time.Second)
				tickC = ticker.C
			}
			select {
			case <-ctx.Done():
				return
			case <-ip.Done():
				return
			case <-stateCh:
				idleZeroTicks = 0
				publish(true)
			case <-trafficWake:
				idleZeroTicks = 0
				publish(true)
				if fn := ip.onTrafficWake.Load(); fn != nil && *fn != nil {
					(*fn)()
				}
			case <-tickC:
				publish(false)
			}
		}
	}()
	return shm, nil
}

func mapLiveShmStatus(s string) uint32 {
	switch s {
	case "STARTING":
		return shmring.LiveStatusStarting
	case "STARTED":
		return shmring.LiveStatusStarted
	case "DEGRADED":
		return shmring.LiveStatusDegraded
	case "FATAL":
		return shmring.LiveStatusFatal
	default:
		return shmring.LiveStatusOff
	}
}
