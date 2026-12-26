package controller

import (
	"context"
	"slices"
	"sync"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

type safeMemoryPrivacy struct {
	mu    sync.Mutex
	value config.NetworkPrivacy
}

func (m *safeMemoryPrivacy) Load() (config.NetworkPrivacy, bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.value, true, nil
}

func (m *safeMemoryPrivacy) Save(_ context.Context, v config.NetworkPrivacy) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.value = v
	return nil
}

type syncRecordingCore struct {
	mu    sync.Mutex
	calls []bool
}

func (f *syncRecordingCore) Apply(context.Context, config.RouteConfig) error { return nil }
func (f *syncRecordingCore) Clear(context.Context) error                     { return nil }
func (f *syncRecordingCore) Shutdown(context.Context) error                  { return nil }
func (f *syncRecordingCore) SetBypassGuard(_ context.Context, enabled bool) error {
	f.mu.Lock()
	f.calls = append(f.calls, enabled)
	f.mu.Unlock()
	return nil
}

func TestNetworkPrivacyConcurrentCASAndHotSyncStress(t *testing.T) {
	t.Parallel()
	c, _ := routingController(t)
	repo := &safeMemoryPrivacy{value: config.DefaultNetworkPrivacy()}
	c.ConfigureNetworkPrivacy(repo)
	coreMock := &syncRecordingCore{}
	c.ConfigureCoreSession(coreMock)
	ctx := context.Background()

	var wantSync []bool
	rev := uint64(1)
	curGuard := true
	curMode := "balanced"

	for round := 0; round < 20; round++ {
		flipGuard := round%2 == 0
		nextGuard := curGuard
		nextMode := curMode
		if flipGuard {
			nextGuard = !curGuard
		} else {
			if curMode == "balanced" {
				nextMode = "strict"
			} else {
				nextMode = "balanced"
			}
		}

		const contenders = 8
		var wg sync.WaitGroup
		type outcome struct {
			ok   bool
			code codes.Code
			err  error
		}
		results := make([]outcome, contenders)
		start := make(chan struct{})
		for i := 0; i < contenders; i++ {
			wg.Add(1)
			go func(idx int) {
				defer wg.Done()
				<-start
				_, err := c.SaveNetworkPrivacy(ctx, &pb.NetworkPrivacy{
					Revision:    rev,
					DnsMode:     nextMode,
					Webrtc:      true,
					BypassGuard: nextGuard,
				})
				if err == nil {
					results[idx] = outcome{ok: true}
					return
				}
				results[idx] = outcome{ok: false, code: status.Code(err), err: err}
			}(i)
		}
		close(start)
		wg.Wait()

		winners := 0
		for _, r := range results {
			if r.ok {
				winners++
			} else if r.code != codes.Aborted && r.code != codes.FailedPrecondition {
				t.Fatalf("round %d: expected Aborted or FailedPrecondition loser, got code=%v err=%v", round, r.code, r.err)
			}
		}
		if winners != 1 {
			t.Fatalf("round %d: expected exactly 1 CAS winner, got %d", round, winners)
		}
		if flipGuard {
			wantSync = append(wantSync, nextGuard)
		}
		rev++
		curGuard = nextGuard
		curMode = nextMode
	}

	got, err := c.GetNetworkPrivacy(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	if got.Revision != 21 || got.BypassGuard != curGuard || got.DnsMode != curMode {
		t.Fatalf("unexpected final state: %+v", got)
	}
	coreMock.mu.Lock()
	gotCalls := slices.Clone(coreMock.calls)
	coreMock.mu.Unlock()
	if !slices.Equal(gotCalls, wantSync) {
		t.Fatalf("SetBypassGuard calls mismatch: got=%v want=%v", gotCalls, wantSync)
	}
}
