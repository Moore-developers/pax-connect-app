package core

import (
	"context"
	"testing"

	pb "pax-connect/daemon/gen/proto/corev1"
)

type fakeDNSTakeover struct {
	arms    []bool
	disarms int
	closes  int
}

func (f *fakeDNSTakeover) Arm(ipv6 bool) error {
	f.arms = append(f.arms, ipv6)
	return nil
}
func (f *fakeDNSTakeover) Disarm() error {
	f.disarms++
	return nil
}
func (f *fakeDNSTakeover) Close() error {
	f.closes++
	return nil
}

func TestProfileTUNFamily(t *testing.T) {
	cases := []struct {
		name     string
		profile  string
		wantTUN  bool
		wantIPv6 bool
	}{
		{"dual-stack array", `{"inbounds":[{"type":"tun","address":["172.29.231.1/30","fdfe:dcba:9876::1/126"]},{"type":"mixed"}]}`, true, true},
		{"ipv4-only array", `{"inbounds":[{"type":"tun","address":["172.29.231.1/30"]}]}`, true, false},
		{"ipv4-only string", `{"inbounds":[{"type":"tun","address":"172.29.231.1/30"}]}`, true, false},
		{"no tun", `{"inbounds":[{"type":"mixed"}]}`, false, false},
		{"invalid json", `{`, false, false},
	}
	for _, tc := range cases {
		gotTUN, gotV6 := profileTUNFamily(tc.profile)
		if gotTUN != tc.wantTUN || gotV6 != tc.wantIPv6 {
			t.Fatalf("%s: got (%v,%v) want (%v,%v)", tc.name, gotTUN, gotV6, tc.wantTUN, tc.wantIPv6)
		}
	}
}

func TestShouldSuppressNetWatchKeys(t *testing.T) {
	if !shouldSuppressNetWatchKeys([]string{"State:/Network/Global/DNS"}, true) {
		t.Fatal("expected DNS-only change inside self window to be suppressed")
	}
	if !shouldSuppressNetWatchKeys([]string{paxDNSServiceKey, "State:/Network/Interface/utun8/Link"}, true) {
		t.Fatal("expected Pax DNS + ignored link key inside self window to be suppressed")
	}
	if shouldSuppressNetWatchKeys([]string{"State:/Network/Global/DNS"}, false) {
		t.Fatal("expected DNS-only change outside self window NOT to be suppressed")
	}
	if shouldSuppressNetWatchKeys([]string{"State:/Network/Global/DNS", "State:/Network/Global/IPv4"}, true) {
		t.Fatal("expected mixed DNS+IPv4 change NOT to be suppressed")
	}
	if shouldSuppressNetWatchKeys([]string{"State:/Network/Global/IPv6"}, true) {
		t.Fatal("expected IPv6 change NOT to be suppressed")
	}
}

func TestServerDNSTakeoverLifecycle(t *testing.T) {
	fake := &fakeDNSTakeover{}
	s := &server{
		runtime:     &fakeRuntime{},
		parse:       func(_ context.Context, raw []byte, _ string, _ int) (string, error) { return string(raw), nil },
		dnsTakeover: fake,
		done:        make(chan struct{}),
		stateCh:     make(chan struct{}),
	}
	dual := `{"inbounds":[{"type":"tun","address":["172.29.231.1/30","fdfe:dcba:9876::1/126"]}]}`
	if _, err := s.ApplyProfile(context.Background(), &pb.ApplyProfileRequest{ProfileJson: dual, Revision: 1}); err != nil {
		t.Fatal(err)
	}
	if len(fake.arms) != 1 || !fake.arms[0] {
		t.Fatalf("expected Arm(true), got %+v", fake.arms)
	}
	if err := s.clearRuntime(context.Background()); err != nil {
		t.Fatal(err)
	}
	if fake.disarms != 1 {
		t.Fatalf("expected Disarm on clearRuntime, got %d", fake.disarms)
	}
	v4 := `{"inbounds":[{"type":"tun","address":["172.29.231.1/30"]}]}`
	if _, err := s.ApplyProfile(context.Background(), &pb.ApplyProfileRequest{ProfileJson: v4, Revision: 2}); err != nil {
		t.Fatal(err)
	}
	if len(fake.arms) != 2 || fake.arms[1] {
		t.Fatalf("expected Arm(false), got %+v", fake.arms)
	}
	noTUN := `{"inbounds":[{"type":"mixed"}]}`
	if _, err := s.ApplyProfile(context.Background(), &pb.ApplyProfileRequest{ProfileJson: noTUN, Revision: 3}); err != nil {
		t.Fatal(err)
	}
	if fake.disarms != 2 {
		t.Fatalf("expected Disarm on non-TUN profile, got %d", fake.disarms)
	}
}

func TestStartInProcessDNSTakeoverWiring(t *testing.T) {
	noop := func(Options) error { return nil }
	noopCtx := func(context.Context, int) error { return nil }
	parse := func(_ context.Context, raw []byte, _ string, _ int) (string, error) { return string(raw), nil }
	opts := Options{MixedPort: 17890, Resources: t.TempDir(), State: t.TempDir()}

	unprivFake := &fakeDNSTakeover{}
	unprivIP, err := startInProcess(context.Background(), opts, &fakeRuntime{}, parse, false, host{
		dnsTakeover: unprivFake,
	})
	if err != nil {
		t.Fatal(err)
	}
	if unprivIP.server.dnsTakeover != nil {
		t.Fatal("unprivileged startInProcess must not wire dnsTakeover")
	}
	_ = unprivIP.Close()

	privFake := &fakeDNSTakeover{}
	privIP, err := startInProcess(context.Background(), opts, &fakeRuntime{}, parse, true, host{
		euid:        func() int { return 0 },
		prepare:     noop,
		copyRules:   noop,
		cleanup:     noopCtx,
		release:     noopCtx,
		dnsTakeover: privFake,
	})
	if err != nil {
		t.Fatal(err)
	}
	dual := `{"inbounds":[{"type":"tun","address":["172.29.231.1/30","fdfe:dcba:9876::1/126"]}]}`
	if _, err := privIP.Server().ApplyProfile(context.Background(), &pb.ApplyProfileRequest{ProfileJson: dual, Revision: 1}); err != nil {
		t.Fatal(err)
	}
	if len(privFake.arms) != 1 || !privFake.arms[0] {
		t.Fatalf("expected privileged startInProcess Arm(true), got %+v", privFake.arms)
	}
	if err := privIP.Close(); err != nil {
		t.Fatal(err)
	}
	if privFake.disarms != 1 || privFake.closes != 1 {
		t.Fatalf("expected Disarm+Close on Close, got disarms=%d closes=%d", privFake.disarms, privFake.closes)
	}
}
