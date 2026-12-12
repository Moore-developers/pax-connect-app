package core

import (
	"context"
	"errors"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/network"
	"sync"
	"testing"
	"time"
)

func TestWaitOwnerWithEventsDispatchesNativePowerAndNetChangesSubSecond(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	powerCh := make(chan bool, 2)
	netCh := make(chan struct{}, 2)
	shutdown := make(chan struct{})
	served := make(chan error, 1)

	var (
		mu          sync.Mutex
		powerEvents []bool
		netEvents   int
	)
	powerDone := make(chan struct{}, 2)
	netDone := make(chan struct{}, 2)

	loopDone := make(chan error, 1)
	go func() {
		loopDone <- waitOwnerWithEvents(ctx, shutdown, nil, nil, powerCh, netCh, func() bool { return true },
			func(sleeping bool) {
				mu.Lock()
				powerEvents = append(powerEvents, sleeping)
				mu.Unlock()
				powerDone <- struct{}{}
			},
			func() {
				mu.Lock()
				netEvents++
				mu.Unlock()
				netDone <- struct{}{}
			},
			served,
		)
	}()

	start := time.Now()
	powerCh <- true
	powerCh <- false
	netCh <- struct{}{}

	for i := 0; i < 2; i++ {
		select {
		case <-powerDone:
		case <-time.After(500 * time.Millisecond):
			t.Fatal("power event dispatch timed out")
		}
	}
	select {
	case <-netDone:
	case <-time.After(500 * time.Millisecond):
		t.Fatal("network event dispatch timed out")
	}
	if elapsed := time.Since(start); elapsed >= 500*time.Millisecond {
		t.Fatalf("native event dispatch took %v, want < 500ms", elapsed)
	}

	cancel()
	<-loopDone

	mu.Lock()
	defer mu.Unlock()
	if len(powerEvents) != 2 || !powerEvents[0] || powerEvents[1] {
		t.Fatalf("unexpected power events: %v", powerEvents)
	}
	if netEvents != 1 {
		t.Fatalf("netEvents=%d, want 1", netEvents)
	}
}

func TestNetWatchIgnoresVirtualInterfaceLinkKeys(t *testing.T) {
	ignored := []string{
		"State:/Network/Interface/utun0/Link",
		"State:/Network/Interface/utun12/Link",
		"State:/Network/Interface/lo0/Link",
		"State:/Network/Interface/awdl0/Link",
		"State:/Network/Interface/llw0/Link",
		"State:/Network/Interface/anpi0/Link",
		"State:/Network/Interface/bridge0/Link",
	}
	for _, key := range ignored {
		if isRelevantNetWatchKey(key) {
			t.Fatalf("expected virtual interface key %q to be ignored", key)
		}
	}
	relevant := []string{
		"State:/Network/Interface/en0/Link",
		"State:/Network/Interface/en1/Link",
		"State:/Network/Interface/pdp_ip0/Link",
		"State:/Network/Global/IPv4",
		"State:/Network/Global/IPv6",
		"State:/Network/Global/DNS",
	}
	for _, key := range relevant {
		if !isRelevantNetWatchKey(key) {
			t.Fatalf("expected physical/global key %q to remain relevant", key)
		}
	}
}

type netChangeMockRuntime struct {
	Runtime
	status  string
	resets  int
	applied int
}

func (m *netChangeMockRuntime) Apply(string) error {
	m.applied++
	m.status = "STARTED"
	return nil
}
func (m *netChangeMockRuntime) Clear() error {
	m.status = "IDLE"
	return nil
}
func (m *netChangeMockRuntime) Status() string                            { return m.status }
func (m *netChangeMockRuntime) Close()                                    {}
func (m *netChangeMockRuntime) RecordFailure(string)                      {}
func (m *netChangeMockRuntime) HandleKernelNetworkChange(context.Context) { m.resets++ }

func TestServerHandleNetworkChangeSuppressesSelfAndUnchangedPhysicalEpoch(t *testing.T) {
	rt := &netChangeMockRuntime{status: "IDLE"}
	currentEpoch := "epoch-wifi-a"
	var sampleErr error
	s := &server{
		opts:    Options{State: t.TempDir(), MixedPort: 17890},
		runtime: rt,
		parse:   func(_ context.Context, raw []byte, _ string, _ int) (string, error) { return string(raw), nil },
		conflict: func(context.Context, string) network.ConflictResult {
			return network.ConflictResult{Kind: network.ConflictNone}
		},
		physical: func(context.Context) (network.Physical, error) {
			if sampleErr != nil {
				return network.Physical{}, sampleErr
			}
			return network.Physical{Name: "en0", Index: 1, Epoch: currentEpoch}, nil
		},
		done: make(chan struct{}),
	}
	ctx := context.Background()
	if _, err := s.ApplyProfile(ctx, &pb.ApplyProfileRequest{ProfileJson: `{}`, Revision: 1}); err != nil {
		t.Fatal(err)
	}
	// Self-induced utun/DNS SCDynamicStore trailing event 120ms after ApplyProfile: same physical epoch.
	s.handleNetworkChange(ctx)
	s.handleNetworkChange(ctx)
	if rt.resets != 0 {
		t.Fatalf("self-induced unchanged physical epoch triggered %d resets, want 0", rt.resets)
	}

	// Real Wi-Fi switch (epoch changes): must reset immediately.
	currentEpoch = "epoch-wifi-b"
	s.handleNetworkChange(ctx)
	if rt.resets != 1 {
		t.Fatalf("physical epoch change resets=%d, want 1", rt.resets)
	}

	// Repeated notification on same new epoch: suppressed.
	s.handleNetworkChange(ctx)
	if rt.resets != 1 {
		t.Fatalf("duplicate epoch resets=%d, want 1", rt.resets)
	}

	// Offline -> Online onto the same Wi-Fi must still reset stale sockets once online returns.
	sampleErr = errors.New("offline")
	s.handleNetworkChange(ctx)
	if rt.resets != 1 {
		t.Fatalf("offline event should not reset immediately, got %d", rt.resets)
	}
	sampleErr = nil
	s.handleNetworkChange(ctx)
	if rt.resets != 2 {
		t.Fatalf("offline->online recovery resets=%d, want 2", rt.resets)
	}
}
