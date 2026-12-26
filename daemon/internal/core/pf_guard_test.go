package core

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/network"
)

type fakePFGuard struct {
	arms         []string
	disarms      int
	cleanups     int
	closes       int
}

func (f *fakePFGuard) Arm(tunIface string, physIfaces []string) error {
	f.arms = append(f.arms, tunIface+"|"+strings.Join(physIfaces, ","))
	return nil
}
func (f *fakePFGuard) Disarm() error       { f.disarms++; return nil }
func (f *fakePFGuard) CleanupStale() error { f.cleanups++; return nil }
func (f *fakePFGuard) Close() error        { f.closes++; return nil }

type ifaceRuntime struct {
	fakeRuntime
	iface string
}

func (r *ifaceRuntime) Interface() string { return r.iface }

func TestBuildPFAnchorRulesOrderAndValidation(t *testing.T) {
	if _, err := buildPFAnchorRules("en0", []string{"en0"}); err == nil {
		t.Fatal("expected non-utun TUN interface to be rejected")
	}
	if _, err := buildPFAnchorRules("utun7", []string{"en0; rm -rf /"}); err == nil {
		t.Fatal("expected invalid physical interface name to be rejected")
	}
	if _, err := buildPFAnchorRules("utun7", nil); err == nil {
		t.Fatal("expected empty physical interface list to be rejected")
	}
	rules, err := buildPFAnchorRules("utun7", []string{"en5", "en0", "en0"})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(rules, "on { en0, en5 }") {
		t.Fatalf("expected sorted deduped interface list, got:\n%s", rules)
	}
	if strings.Contains(rules, "icmp") && strings.Contains(rules, "icmp6 user") {
		t.Fatal("user root must not be attached to icmp6")
	}
	if strings.Contains(rules, "198.18.") || strings.Contains(rules, "fc00::") {
		t.Fatalf("FakeIP ranges must not be allowed in pf rules:\n%s", rules)
	}
	idxRoot := strings.Index(rules, "proto { tcp, udp } user root")
	idxDNS := strings.Index(rules, "to any port { 53, 853 }")
	idxLAN := strings.Index(rules, "192.168.0.0/16")
	idxBlock4 := strings.Index(rules, "block return out quick on { en0, en5 } inet all")
	idxBlock6 := strings.Index(rules, "block return out quick on { en0, en5 } inet6 all")
	if idxRoot < 0 || idxDNS <= idxRoot || idxLAN <= idxDNS || idxBlock4 <= idxLAN || idxBlock6 <= idxLAN {
		t.Fatalf("invalid pf rule ordering:\n%s", rules)
	}
}

func TestParsePFToken(t *testing.T) {
	out := "No ALTQ support in kernel\nALTQ related functions disabled\npf enabled\nToken : 123456789012345\n"
	if got := parsePFToken(out); got != "123456789012345" {
		t.Fatalf("got token %q", got)
	}
	if got := parsePFToken("pf enabled\n"); got != "" {
		t.Fatalf("expected empty token, got %q", got)
	}
}

func TestAssembleMainPFRulesetPreservesLiveAnchorsAndOrder(t *testing.T) {
	sr := "scrub-anchor \"com.apple/*\" all fragment reassemble\n" +
		"dummynet-anchor \"com.apple/*\" all\n" +
		"anchor \"com.apple/*\" all\n" +
		"anchor \"orbstack\" all\n"
	sn := "nat-anchor \"com.apple/*\" all\n" +
		"rdr-anchor \"com.apple/*\" all\n"
	combined, already := assembleMainPFRuleset(sr, sn)
	if already {
		t.Fatal("expected alreadyPresent=false")
	}
	idxScrub := strings.Index(combined, "scrub-anchor")
	idxNAT := strings.Index(combined, "nat-anchor")
	idxRDR := strings.Index(combined, "rdr-anchor")
	idxDN := strings.Index(combined, "dummynet-anchor")
	idxApple := strings.Index(combined, "\nanchor \"com.apple/*\"")
	idxOrb := strings.Index(combined, `anchor "orbstack"`)
	idxPax := strings.Index(combined, `anchor "com.pax-connect"`)
	if idxScrub < 0 || idxNAT <= idxScrub || idxRDR <= idxNAT || idxDN <= idxRDR || idxApple <= idxDN || idxOrb <= idxApple || idxPax <= idxOrb {
		t.Fatalf("unexpected assembled pf section order:\n%s", combined)
	}
	if _, already := assembleMainPFRuleset(combined, sn); !already {
		t.Fatal("expected alreadyPresent=true when com.pax-connect already exists")
	}
}

func TestNativePFGuardArmDisarmAndDryRunSafety(t *testing.T) {
	dir := t.TempDir()
	var calls []string
	mainRules := "scrub-anchor \"com.apple/*\" all fragment reassemble\nanchor \"com.apple/*\" all\nanchor \"orbstack\" all\n"
	mainNAT := "nat-anchor \"com.apple/*\" all\nrdr-anchor \"com.apple/*\" all\n"
	g := &nativePFGuard{
		stateDir: dir,
		readConf: func() ([]byte, error) { return []byte("anchor \"com.apple/*\"\n"), nil },
		runner: func(_ context.Context, stdin string, args ...string) (string, string, error) {
			cmd := strings.Join(args, " ")
			calls = append(calls, cmd)
			switch cmd {
			case "-sr":
				return mainRules, "No ALTQ support in kernel\n", nil
			case "-sn":
				return mainNAT, "No ALTQ support in kernel\n", nil
			case "-n -f -":
				if !strings.Contains(stdin, `anchor "orbstack"`) || !strings.Contains(stdin, `anchor "com.pax-connect"`) {
					t.Fatalf("dry-run missing anchors:\n%s", stdin)
				}
				return "", "", nil
			case "-f -":
				if !strings.Contains(stdin, `anchor "orbstack"`) || !strings.Contains(stdin, `anchor "com.pax-connect"`) {
					t.Fatalf("main load missing anchors:\n%s", stdin)
				}
				mainRules = stdin
				return "", "", nil
			case "-a com.pax-connect -f -":
				return "", "", nil
			case "-E":
				return "", "pf enabled\nToken : 424242\n", nil
			case "-a com.pax-connect -F all", "-X 424242":
				return "", "", nil
			}
			return "", "", errors.New("unexpected pfctl call: " + cmd)
		},
	}
	if err := g.Arm("utun7", []string{"en0"}); err != nil {
		t.Fatal(err)
	}
	if raw, err := os.ReadFile(filepath.Join(dir, pfTokenFilename)); err != nil || strings.TrimSpace(string(raw)) != "424242" {
		t.Fatalf("token file mismatch: %q %v", string(raw), err)
	}
	idxDry, idxLoad := -1, -1
	for i, c := range calls {
		if c == "-n -f -" {
			idxDry = i
		}
		if c == "-f -" {
			idxLoad = i
		}
	}
	if idxDry < 0 || idxLoad <= idxDry {
		t.Fatalf("expected dry-run before main load, got %v", calls)
	}
	count := len(calls)
	if err := g.Arm("utun7", []string{"en0"}); err != nil {
		t.Fatal(err)
	}
	if len(calls) != count {
		t.Fatalf("expected idempotent Arm to skip pfctl calls, got %v", calls[count:])
	}
	if err := g.Disarm(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, pfTokenFilename)); !os.IsNotExist(err) {
		t.Fatalf("expected token file removed on Disarm, got %v", err)
	}

	// Failed dry-run must never mutate live main ruleset.
	badGuard := &nativePFGuard{
		stateDir: dir,
		readConf: func() ([]byte, error) { return []byte(""), nil },
		runner: func(_ context.Context, _ string, args ...string) (string, string, error) {
			cmd := strings.Join(args, " ")
			switch cmd {
			case "-sr":
				return "anchor \"com.apple/*\" all\n", "", nil
			case "-sn":
				return "", "", nil
			case "-n -f -":
				return "", "syntax error", errors.New("exit status 1")
			case "-f -":
				t.Fatal("must not call pfctl -f - after failed dry-run")
			}
			return "", "", nil
		},
	}
	if err := badGuard.Arm("utun7", []string{"en0"}); err == nil || !strings.Contains(err.Error(), "pf_main_ruleset_syntax_error") {
		t.Fatalf("expected syntax error, got %v", err)
	}

	// CleanupStale flushes anchor and releases saved token.
	_ = os.WriteFile(filepath.Join(dir, pfTokenFilename), []byte("999000\n"), 0600)
	var staleCalls []string
	staleGuard := &nativePFGuard{
		stateDir: dir,
		runner: func(_ context.Context, _ string, args ...string) (string, string, error) {
			staleCalls = append(staleCalls, strings.Join(args, " "))
			return "", "", nil
		},
	}
	if err := staleGuard.CleanupStale(); err != nil {
		t.Fatal(err)
	}
	if len(staleCalls) != 2 || staleCalls[0] != "-a com.pax-connect -F all" || staleCalls[1] != "-X 999000" {
		t.Fatalf("unexpected stale cleanup calls: %v", staleCalls)
	}
}

func TestServerPFGuardLifecycleAndInproc(t *testing.T) {
	fake := &fakePFGuard{}
	phys := []string{"en0"}
	rt := &ifaceRuntime{iface: "utun7"}
	s := &server{
		runtime:    rt,
		parse:      func(_ context.Context, raw []byte, _ string, _ int) (string, error) { return string(raw), nil },
		pfGuard:    fake,
		physIfaces: func() []string { return phys },
		physical:   func(context.Context) (network.Physical, error) { return network.Physical{Name: "en0", Epoch: "e1"}, nil },
		done:       make(chan struct{}),
		stateCh:    make(chan struct{}),
	}
	dual := `{"inbounds":[{"type":"tun","address":["172.29.231.1/30","fdfe:dcba:9876::1/126"]}]}`
	if _, err := s.ApplyProfile(context.Background(), &pb.ApplyProfileRequest{ProfileJson: dual, Revision: 1, BypassGuard: true}); err != nil {
		t.Fatal(err)
	}
	if len(fake.arms) != 1 || fake.arms[0] != "utun7|en0" {
		t.Fatalf("expected Arm(utun7|en0), got %+v", fake.arms)
	}
	phys = []string{"en0", "en5"}
	s.physical = func(context.Context) (network.Physical, error) { return network.Physical{Name: "en5", Epoch: "e2"}, nil }
	s.handleNetworkChange(context.Background())
	if len(fake.arms) != 2 || fake.arms[1] != "utun7|en0,en5" {
		t.Fatalf("expected re-Arm on network change, got %+v", fake.arms)
	}
	if err := s.clearRuntime(context.Background()); err != nil {
		t.Fatal(err)
	}
	if fake.disarms != 1 {
		t.Fatalf("expected Disarm on clearRuntime, got %d", fake.disarms)
	}
	if _, err := s.ApplyProfile(context.Background(), &pb.ApplyProfileRequest{ProfileJson: dual, Revision: 2, BypassGuard: false}); err != nil {
		t.Fatal(err)
	}
	if fake.disarms != 2 {
		t.Fatalf("expected Disarm when BypassGuard=false, got %d", fake.disarms)
	}

	// Verify privileged startInProcess runs CleanupStale + Close.
	inprocFake := &fakePFGuard{}
	noop := func(Options) error { return nil }
	noopCtx := func(context.Context, int) error { return nil }
	opts := Options{MixedPort: 17890, Resources: t.TempDir(), State: t.TempDir()}
	ip, err := startInProcess(context.Background(), opts, &ifaceRuntime{iface: "utun7"}, s.parse, true, host{
		euid:      func() int { return 0 },
		prepare:   noop,
		copyRules: noop,
		cleanup:   noopCtx,
		release:   noopCtx,
		pfGuard:   func(string) pfGuard { return inprocFake },
	})
	if err != nil {
		t.Fatal(err)
	}
	if inprocFake.cleanups != 1 {
		t.Fatalf("expected CleanupStale on privileged start, got %d", inprocFake.cleanups)
	}
	_ = ip.Close()
	if inprocFake.closes != 1 {
		t.Fatalf("expected Close on InProcess.Close, got %d", inprocFake.closes)
	}
}

func TestCoreSetBypassGuardHotToggle(t *testing.T) {
	if !allowMethod(pb.PaxCore_SetBypassGuard_FullMethodName) {
		t.Fatal("allowMethod must allow PaxCore.SetBypassGuard")
	}
	fake := &fakePFGuard{}
	rt := &ifaceRuntime{iface: "utun7"}
	s := &server{
		runtime:    rt,
		parse:      func(_ context.Context, raw []byte, _ string, _ int) (string, error) { return string(raw), nil },
		pfGuard:    fake,
		physIfaces: func() []string { return []string{"en0"} },
		done:       make(chan struct{}),
		stateCh:    make(chan struct{}),
	}
	dual := `{"inbounds":[{"type":"tun","address":["172.29.231.1/30","fdfe:dcba:9876::1/126"]}]}`
	ctx := context.Background()
	if _, err := s.ApplyProfile(ctx, &pb.ApplyProfileRequest{ProfileJson: dual, Revision: 1, BypassGuard: false}); err != nil {
		t.Fatal(err)
	}
	applyCount := func() int {
		n := 0
		for _, c := range rt.calls {
			if c == "apply" {
				n++
			}
		}
		return n
	}
	if len(fake.arms) != 0 {
		t.Fatalf("expected no Arm when BypassGuard=false, got %+v", fake.arms)
	}
	if applyCount() != 1 {
		t.Fatalf("expected 1 apply, got %d", applyCount())
	}
	if _, err := s.SetBypassGuard(ctx, &pb.SetBypassGuardRequest{Enabled: true}); err != nil {
		t.Fatal(err)
	}
	if len(fake.arms) != 1 || fake.arms[0] != "utun7|en0" {
		t.Fatalf("expected Arm(utun7|en0), got %+v", fake.arms)
	}
	if applyCount() != 1 {
		t.Fatalf("hot toggle must not re-apply runtime, got %d", applyCount())
	}
	disarmsBefore := fake.disarms
	if _, err := s.SetBypassGuard(ctx, &pb.SetBypassGuardRequest{Enabled: false}); err != nil {
		t.Fatal(err)
	}
	if fake.disarms != disarmsBefore+1 {
		t.Fatalf("expected Disarm on disable, got %d -> %d", disarmsBefore, fake.disarms)
	}
	if err := s.clearRuntime(ctx); err != nil {
		t.Fatal(err)
	}
	armsBeforeIdle := len(fake.arms)
	if _, err := s.SetBypassGuard(ctx, &pb.SetBypassGuardRequest{Enabled: true}); err != nil {
		t.Fatal(err)
	}
	if len(fake.arms) != armsBeforeIdle {
		t.Fatalf("expected no Arm while IDLE, got %+v", fake.arms)
	}
}
