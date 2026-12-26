package controller

import (
	"context"
	"errors"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"testing"
)

type memoryPrivacy struct {
	value config.NetworkPrivacy
	fail  bool
}

func (m *memoryPrivacy) Load() (config.NetworkPrivacy, bool, error) { return m.value, true, nil }
func (m *memoryPrivacy) Save(_ context.Context, v config.NetworkPrivacy) error {
	if m.fail {
		return errors.New("write_failed")
	}
	m.value = v
	return nil
}
func TestNetworkPrivacyCASAndSaveFailureDoNotChangeIntent(t *testing.T) {
	t.Parallel()
	c, _ := routingController(t)
	repo := &memoryPrivacy{value: config.DefaultNetworkPrivacy()}
	c.ConfigureNetworkPrivacy(repo)
	ctx := context.Background()
	initial, e := c.GetNetworkPrivacy(ctx, nil)
	if e != nil || initial.DnsMode != "balanced" || !initial.Webrtc {
		t.Fatal(initial, e)
	}
	value, e := c.SaveNetworkPrivacy(ctx, &pb.NetworkPrivacy{Revision: 1, DnsMode: "strict", Webrtc: true})
	if e != nil || value.Revision != 2 {
		t.Fatal(value, e)
	}
	if _, e = c.SaveNetworkPrivacy(ctx, &pb.NetworkPrivacy{Revision: 1, DnsMode: "balanced"}); e == nil {
		t.Fatal("stale settings accepted")
	}
	repo.fail = true
	if _, e = c.SaveNetworkPrivacy(ctx, &pb.NetworkPrivacy{Revision: 2, DnsMode: "balanced"}); e == nil {
		t.Fatal("save failure hidden")
	}
	saved, e := c.GetNetworkPrivacy(ctx, nil)
	if e != nil || saved.DnsMode != "strict" || !saved.Webrtc {
		t.Fatal("failed save mutated saved policy", saved, e)
	}
}

// An atomic rename can succeed before the durability barrier reports failure.
type uncertainPrivacy struct{ memoryPrivacy }

func (m *uncertainPrivacy) Save(_ context.Context, v config.NetworkPrivacy) error {
	m.value = v
	return errors.New("directory_sync_failed")
}
func TestNetworkPrivacyRereadRecoversUncertainDurability(t *testing.T) {
	t.Parallel()
	c, _ := routingController(t)
	repo := &uncertainPrivacy{memoryPrivacy{value: config.DefaultNetworkPrivacy()}}
	c.ConfigureNetworkPrivacy(repo)
	if _, err := c.SaveNetworkPrivacy(context.Background(), &pb.NetworkPrivacy{Revision: 1, DnsMode: "strict"}); err == nil {
		t.Fatal("uncertain save reported success")
	}
	current, err := c.GetNetworkPrivacy(context.Background(), nil)
	if err != nil || current.Revision != 2 || current.DnsMode != "strict" {
		t.Fatal("reread did not reconcile durable revision", current, err)
	}
	if c.privacy.failure != nil {
		t.Fatal("valid reread did not clear failure")
	}
}

type bypassGuardFakeCore struct {
	calls []bool
}

func (f *bypassGuardFakeCore) Apply(context.Context, config.RouteConfig) error { return nil }
func (f *bypassGuardFakeCore) Clear(context.Context) error                     { return nil }
func (f *bypassGuardFakeCore) Shutdown(context.Context) error                  { return nil }
func (f *bypassGuardFakeCore) SetBypassGuard(_ context.Context, enabled bool) error {
	f.calls = append(f.calls, enabled)
	return nil
}

func TestNetworkPrivacyHotSyncsBypassGuardOnlyOnChange(t *testing.T) {
	t.Parallel()
	c, _ := routingController(t)
	repo := &memoryPrivacy{value: config.DefaultNetworkPrivacy()}
	c.ConfigureNetworkPrivacy(repo)
	fakeCore := &bypassGuardFakeCore{}
	c.ConfigureCoreSession(fakeCore)
	ctx := context.Background()

	// Changing only DnsMode while keeping BypassGuard true must not call SetBypassGuard.
	if _, err := c.SaveNetworkPrivacy(ctx, &pb.NetworkPrivacy{Revision: 1, DnsMode: "strict", Webrtc: true, BypassGuard: true}); err != nil {
		t.Fatal(err)
	}
	if len(fakeCore.calls) != 0 {
		t.Fatalf("expected no SetBypassGuard call when unchanged, got %v", fakeCore.calls)
	}
	// Turning BypassGuard off calls SetBypassGuard(false) once.
	if _, err := c.SaveNetworkPrivacy(ctx, &pb.NetworkPrivacy{Revision: 2, DnsMode: "strict", Webrtc: true, BypassGuard: false}); err != nil {
		t.Fatal(err)
	}
	if len(fakeCore.calls) != 1 || fakeCore.calls[0] {
		t.Fatalf("expected [false], got %v", fakeCore.calls)
	}
	// Turning BypassGuard back on calls SetBypassGuard(true) once.
	if _, err := c.SaveNetworkPrivacy(ctx, &pb.NetworkPrivacy{Revision: 3, DnsMode: "strict", Webrtc: true, BypassGuard: true}); err != nil {
		t.Fatal(err)
	}
	if len(fakeCore.calls) != 2 || !fakeCore.calls[1] {
		t.Fatalf("expected [false true], got %v", fakeCore.calls)
	}
}

func TestNetworkPrivacyProjectsSavedAndActiveToSnapshot(t *testing.T) {
	t.Parallel()
	c, _ := routingController(t)
	repo := &memoryPrivacy{value: config.DefaultNetworkPrivacy()}
	c.ConfigureNetworkPrivacy(repo)
	fakeCore := &bypassGuardFakeCore{}
	c.ConfigureCoreSession(fakeCore)
	ctx := context.Background()

	snap := c.snapshot()
	if snap.GetSavedPrivacy().GetDnsMode() != "balanced" || !snap.GetSavedPrivacy().GetWebrtc() || !snap.GetSavedPrivacy().GetBypassGuard() {
		t.Fatalf("expected initial saved privacy in snapshot, got %+v", snap.GetSavedPrivacy())
	}
	if snap.GetActivePrivacy() != nil {
		t.Fatalf("expected nil active privacy while proxy off, got %+v", snap.GetActivePrivacy())
	}

	if err := c.applyCore(ctx, config.RouteConfig{}); err != nil {
		t.Fatal(err)
	}
	c.proxyState(pb.ProtectionStatus_PROTECTION_STATUS_PROTECTED, "", nil)
	snap = c.snapshot()
	if snap.GetActivePrivacy().GetDnsMode() != "balanced" || !snap.GetActivePrivacy().GetBypassGuard() {
		t.Fatalf("expected active privacy frozen on applyCore, got %+v", snap.GetActivePrivacy())
	}

	// Updating DNS/WebRTC updates SavedPrivacy without mutating frozen ActivePrivacy;
	// toggling BypassGuard live-syncs ActivePrivacy immediately.
	if _, err := c.SaveNetworkPrivacy(ctx, &pb.NetworkPrivacy{Revision: 1, DnsMode: "strict", Webrtc: false, BypassGuard: false}); err != nil {
		t.Fatal(err)
	}
	snap = c.snapshot()
	if snap.GetSavedPrivacy().GetDnsMode() != "strict" || snap.GetSavedPrivacy().GetWebrtc() || snap.GetSavedPrivacy().GetBypassGuard() {
		t.Fatalf("unexpected saved privacy after save: %+v", snap.GetSavedPrivacy())
	}
	if snap.GetActivePrivacy().GetDnsMode() != "balanced" || !snap.GetActivePrivacy().GetWebrtc() || snap.GetActivePrivacy().GetBypassGuard() {
		t.Fatalf("unexpected active privacy after save: %+v", snap.GetActivePrivacy())
	}

	c.proxyState(pb.ProtectionStatus_PROTECTION_STATUS_OFF, "", nil)
	if got := c.snapshot().GetActivePrivacy(); got != nil {
		t.Fatalf("expected active privacy cleared when proxy stops, got %+v", got)
	}
}
