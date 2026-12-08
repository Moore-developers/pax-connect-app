package shmring

import (
	"fmt"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"pax-connect/daemon/internal/config"
)

func sampleObservation(seq uint64, now time.Time) config.Observation {
	closed := now.Add(time.Second)
	obsUntil := now.Add(500 * time.Millisecond)
	return config.Observation{
		Session:  "bench-sess",
		Sequence: seq,
		At:       now,
		Kind:     "started",
		Upload:   1234,
		Download: 5678,
		Flow: &config.FlowFact{
			Key:                fmt.Sprintf("bench-sess/1/%d", seq),
			Domain:             "api.example.com",
			IP:                 "93.184.216.34",
			Port:               443,
			Transport:          "tcp",
			RouteID:            "pax-node-1",
			RouteName:          "Tokyo 01",
			Direction:          "proxy",
			Process:            "/Applications/Safari.app/Contents/MacOS/Safari",
			ProcessStatus:      "identified",
			Purpose:            "access",
			Phase:              "routing",
			IPSource:           "destination",
			Rule:               "domain_suffix=example.com",
			RuleSource:         "Pax 包：Proxy",
			EstablishmentState: "ready",
			EstablishmentMS:    15,
			ResponseKnown:      true,
			ResponseMS:         42,
			StartedAt:          now,
			RoutingMatchedAt:   now,
			ObservedUntil:      &obsUntil,
			ClosedAt:           &closed,
			Evidence:           "native_tracker",
			DNS: &config.DNSFact{
				Upstream:   "1.1.1.1",
				Outbound:   "proxy",
				Pool:       "overseas",
				UpstreamAt: now,
				QueryType:  "A",
				Result:     "NOERROR",
				Answers:    []string{"93.184.216.34"},
			},
		},
	}
}

func TestRingRoundTripWrapAndSCMRights(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "pax-shm-")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.RemoveAll(dir) }()

	prod, err := Create(dir, 16384)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = prod.Close() }()
	prod.SetCollecting(true)

	sock := filepath.Join(dir, "r.sock")
	lis, err := net.ListenUnix("unix", &net.UnixAddr{Name: sock, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = lis.Close() }()

	sendErr := make(chan error, 1)
	go func() {
		conn, err := lis.AcceptUnix()
		if err != nil {
			sendErr <- err
			return
		}
		defer func() { _ = conn.Close() }()
		sendErr <- SendFD(conn, prod.FD(), []byte("bench-sess"))
	}()

	cli, err := net.DialUnix("unix", nil, &net.UnixAddr{Name: sock, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = cli.Close() }()

	fd, meta, err := RecvFD(cli)
	if err != nil {
		t.Fatal(err)
	}
	if err := <-sendErr; err != nil {
		t.Fatal(err)
	}
	if string(meta) != "bench-sess" {
		t.Fatalf("meta=%q", meta)
	}

	cons, err := OpenFD(fd)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = cons.Close() }()
	if !cons.Collecting() {
		t.Fatal("collecting flag not visible")
	}

	now := time.Unix(1700000000, 123456789)
	var dst []config.Observation
	// Push 200 observations through a 16 KiB ring to exercise multiple wrap-arounds.
	for i := uint64(1); i <= 200; i++ {
		want := sampleObservation(i, now)
		if !prod.WriteObservation(&want) {
			t.Fatalf("unexpected overrun at seq %d", i)
		}
		dst, err = cons.ReadObservations(dst[:0], 16)
		if err != nil || len(dst) != 1 {
			t.Fatalf("read seq %d: len=%d err=%v", i, len(dst), err)
		}
		if !reflect.DeepEqual(dst[0], want) {
			t.Fatalf("mismatch at seq %d:\ngot:  %+v\nwant: %+v", i, dst[0], want)
		}
	}
	if prod.Overruns() != 0 || cons.Overruns() != 0 {
		t.Fatalf("unexpected overruns: %d", cons.Overruns())
	}
}

func TestRingOverrunCountsCleanly(t *testing.T) {
	prod, err := Create(t.TempDir(), 4096)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = prod.Close() }()
	now := time.Now()
	obs := sampleObservation(1, now)
	written := 0
	for i := 0; i < 100; i++ {
		if prod.WriteObservation(&obs) {
			written++
		}
	}
	if written == 0 || prod.Overruns() == 0 {
		t.Fatalf("expected overrun on 4 KiB ring: written=%d overruns=%d", written, prod.Overruns())
	}
}

func BenchmarkSHMRingObservationTransfer256(b *testing.B) {
	dir, err := os.MkdirTemp("/tmp", "pax-shmb-")
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = os.RemoveAll(dir) }()

	prod, err := Create(dir, DefaultCapacity)
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = prod.Close() }()

	sock := filepath.Join(dir, "b.sock")
	lis, err := net.ListenUnix("unix", &net.UnixAddr{Name: sock, Net: "unix"})
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = lis.Close() }()
	go func() {
		conn, err := lis.AcceptUnix()
		if err == nil {
			_ = SendFD(conn, prod.FD(), []byte("bench-sess"))
			_ = conn.Close()
		}
	}()
	cli, err := net.DialUnix("unix", nil, &net.UnixAddr{Name: sock, Net: "unix"})
	if err != nil {
		b.Fatal(err)
	}
	fd, _, err := RecvFD(cli)
	_ = cli.Close()
	if err != nil {
		b.Fatal(err)
	}
	cons, err := OpenFD(fd)
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = cons.Close() }()

	now := time.Now()
	records := make([]config.Observation, 256)
	for i := range records {
		records[i] = config.Observation{
			Session:  "bench-sess",
			Sequence: uint64(i + 1),
			At:       now,
			Kind:     "started",
			Flow: &config.FlowFact{
				Key:       fmt.Sprintf("bench-sess/1/%d", i),
				Domain:    "api.example.com",
				IP:        "93.184.216.34",
				Port:      443,
				Transport: "tcp",
				RouteID:   "pax-node-1",
				RouteName: "Tokyo 01",
				Direction: "proxy",
				Process:   "/Applications/Safari.app/Contents/MacOS/Safari",
				StartedAt: now,
			},
		}
	}
	dst := make([]config.Observation, 0, 256)
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		for k := range records {
			if !prod.WriteObservation(&records[k]) {
				b.Fatal("overrun")
			}
		}
		dst, err = cons.ReadObservations(dst[:0], 256)
		if err != nil || len(dst) != 256 {
			b.Fatalf("read=%d err=%v", len(dst), err)
		}
	}
	b.StopTimer()
	b.ReportMetric(float64(b.Elapsed().Nanoseconds())/float64(b.N*256), "ns/event")
}
