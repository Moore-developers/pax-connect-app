//go:build darwin

package controller

/*
#include <libproc.h>
#include <mach/mach_time.h>
#include <sys/resource.h>
#include <unistd.h>

static int paxReadSelfRusage(uint64_t *physFootprint, uint64_t *cpuNS) {
	struct rusage_info_v4 info;
	if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&info) != 0) {
		return -1;
	}
	mach_timebase_info_data_t tb = {1, 1};
	mach_timebase_info(&tb);
	uint64_t ticks = info.ri_user_time + info.ri_system_time;
	__uint128_t ns = ((__uint128_t)ticks * (__uint128_t)tb.numer) / (__uint128_t)(tb.denom ? tb.denom : 1);
	*physFootprint = info.ri_phys_footprint;
	*cpuNS = (uint64_t)ns;
	return 0;
}
*/
import "C"

import (
	"context"
	"os"
	"runtime"
	"runtime/metrics"
	"time"

	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/paxv1"
)

var engineMetricsStartTime = time.Now()

// QueryEngineMetrics returns on-demand, zero-STW self-sampled resource metrics
// for the running pax-engine process (works identically for root LaunchDaemon
// and unprivileged cold-start modes without cross-UID permission barriers).
func (c *Controller) QueryEngineMetrics(_ context.Context, _ *emptypb.Empty) (*pb.EngineMetrics, error) {
	var phys C.uint64_t
	var cpuNS C.uint64_t
	_ = C.paxReadSelfRusage(&phys, &cpuNS)

	heapSamples := []metrics.Sample{{Name: "/memory/classes/heap/objects:bytes"}}
	metrics.Read(heapSamples)
	var heapBytes uint64
	if heapSamples[0].Value.Kind() == metrics.KindUint64 {
		heapBytes = heapSamples[0].Value.Uint64()
	}

	uptime := uint64(0)
	if d := time.Since(engineMetricsStartTime); d > 0 {
		uptime = uint64(d / time.Second)
	}

	return &pb.EngineMetrics{
		Pid:                uint32(os.Getpid()),
		Privileged:         os.Geteuid() == 0,
		PhysFootprintBytes: uint64(phys),
		CpuTimeNs:          uint64(cpuNS),
		GoHeapInuseBytes:   heapBytes,
		Goroutines:         uint32(runtime.NumGoroutine()),
		UptimeSeconds:      uptime,
	}, nil
}
