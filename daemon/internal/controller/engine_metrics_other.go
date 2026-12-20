//go:build !darwin

package controller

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

func (c *Controller) QueryEngineMetrics(_ context.Context, _ *emptypb.Empty) (*pb.EngineMetrics, error) {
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
		PhysFootprintBytes: heapBytes,
		GoHeapInuseBytes:   heapBytes,
		Goroutines:         uint32(runtime.NumGoroutine()),
		UptimeSeconds:      uptime,
	}, nil
}
