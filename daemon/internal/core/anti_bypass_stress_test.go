package core

import (
	"context"
	"errors"
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"google.golang.org/grpc"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/network"
)

func TestPFGuardTokenRefCountInvariantUnderChaos(t *testing.T) {
	dir := t.TempDir()
	var (
		mu             sync.Mutex
		activeTokens   = map[string]bool{}
		anchorRules    string
		nextToken      = 100001
		failEnable     bool
		failAnchorLoad bool
		failMainLoad   bool
		failDisable    bool
	)
	runner := func(_ context.Context, stdin string, args ...string) (string, string, error) {
		mu.Lock()
		defer mu.Unlock()
		joined := strings.Join(args, " ")
		switch {
		case joined == "-sr":
			return "scrub-anchor \"com.apple/*\" all fragment reassemble\nanchor \"com.apple/*\" all\n", "", nil
		case joined == "-sn":
			return "nat-anchor \"com.apple/*\" all\n", "", nil
		case joined == "-n -f -":
			return "", "", nil
		case joined == "-f -":
			if failMainLoad {
				return "", "busy", errors.New("exit 1")
			}
			return "", "", nil
		case joined == "-a com.pax-connect -f -":
			if failAnchorLoad {
				return "", "load failed", errors.New("exit 1")
			}
			anchorRules = stdin
			return "", "", nil
		case joined == "-a com.pax-connect -F all":
			anchorRules = ""
			return "", "", nil
		case joined == "-E":
			if failEnable {
				return "", "enable denied", errors.New("exit 1")
			}
			tok := fmt.Sprintf("%d", nextToken)
			nextToken++
			activeTokens[tok] = true
			return "", fmt.Sprintf("No ALTQ support in kernel\npf enabled\nToken : %s\n", tok), nil
		case strings.HasPrefix(joined, "-X "):
			if failDisable {
				return "", "disable transient", errors.New("exit 1")
			}
			tok := strings.TrimPrefix(joined, "-X ")
			delete(activeTokens, tok)
			return "", "", nil
		default:
			return "", "", fmt.Errorf("unexpected pfctl args: %s", joined)
		}
	}

	g := &nativePFGuard{
		stateDir: dir,
		runner:   runner,
		readConf: func() ([]byte, error) { return []byte("anchor \"com.apple/*\"\n"), nil },
	}
	rng := rand.New(rand.NewSource(42))
	ifaces := [][]string{{"en0"}, {"en0", "en5"}, {"en5"}, {"en0"}}

	for i := 0; i < 120; i++ {
		mu.Lock()
		failEnable = rng.Intn(6) == 0
		failAnchorLoad = rng.Intn(7) == 0
		failMainLoad = rng.Intn(8) == 0
		failDisable = rng.Intn(10) == 0
		wasEmpty := len(activeTokens) == 0
		enableFail := failEnable
		mu.Unlock()

		op := rng.Intn(10)
		switch {
		case op < 5:
			err := g.Arm("utun7", ifaces[rng.Intn(len(ifaces))])
			mu.Lock()
			if err != nil && wasEmpty && enableFail && anchorRules != "" {
				mu.Unlock()
				t.Fatalf("step %d: anchor rules not rolled back when pfctl -E failed", i)
			}
			mu.Unlock()
		case op < 8:
			_ = g.Disarm()
		default:
			_ = g.CleanupStale()
		}

		mu.Lock()
		if len(activeTokens) > 1 {
			snapshot := make([]string, 0, len(activeTokens))
			for k := range activeTokens {
				snapshot = append(snapshot, k)
			}
			mu.Unlock()
			t.Fatalf("step %d: token leak detected, activeTokens=%v", i, snapshot)
		}
		mu.Unlock()
	}

	// Final healthy teardown must release every token, clear rules, and delete pf.token.
	mu.Lock()
	failEnable, failAnchorLoad, failMainLoad, failDisable = false, false, false, false
	mu.Unlock()

	if err := g.Arm("utun7", []string{"en0"}); err != nil {
		t.Fatalf("final arm failed: %v", err)
	}
	if err := g.Close(); err != nil {
		t.Fatalf("final close failed: %v", err)
	}
	// If an earlier transient -X failure left a simulated kernel token behind, CleanupStale
	// clears the anchor and removes any persisted token file. Wait: verify exact invariant.
	mu.Lock()
	tokCount := len(activeTokens)
	rulesLeft := anchorRules
	mu.Unlock()
	if rulesLeft != "" {
		t.Fatalf("expected empty anchor rules after Close, got %q", rulesLeft)
	}
	if _, err := os.Stat(filepath.Join(dir, pfTokenFilename)); !os.IsNotExist(err) {
		t.Fatalf("expected %s to be deleted after Close, stat err=%v", pfTokenFilename, err)
	}
	if tokCount != 0 {
		t.Fatalf("expected 0 active kernel tokens after Close, got %d", tokCount)
	}
}

func TestAssembleMainPFRulesetEdgeMatrix(t *testing.T) {
	// 1. Multi-vendor anchors (Apple + OrbStack + Tailscale + Little Snitch) + full sections.
	sr := strings.Join([]string{
		`# anchor "com.pax-connect"`,
		`scrub-anchor "com.apple/*" all fragment reassemble`,
		`dummynet-anchor "com.apple/*" all`,
		`anchor "com.apple/*" all`,
		`anchor "orbstack" all`,
		`anchor "com.tailscale/*" all`,
		`anchor "at.obdev.littlesnitch" all`,
		`pass quick on lo0 all`,
	}, "\n")
	sn := strings.Join([]string{
		`nat-anchor "com.apple/*" all`,
		`rdr-anchor "com.apple/*" all`,
		`binat-anchor "com.apple/*" all`,
	}, "\n")
	combined, already := assembleMainPFRuleset(sr, sn)
	if already {
		t.Fatal("commented anchor must not be treated as already present")
	}
	idxScrub := strings.Index(combined, `scrub-anchor "com.apple/*"`)
	idxNat := strings.Index(combined, `nat-anchor "com.apple/*"`)
	idxRdr := strings.Index(combined, `rdr-anchor "com.apple/*"`)
	idxBinat := strings.Index(combined, `binat-anchor "com.apple/*"`)
	idxDummy := strings.Index(combined, `dummynet-anchor "com.apple/*"`)
	idxFilter := strings.Index(combined, "\nanchor \"com.apple/*\"")
	idxPax := strings.Index(combined, `anchor "com.pax-connect"`)
	if !(idxScrub >= 0 && idxScrub < idxNat && idxNat < idxRdr && idxRdr < idxBinat && idxBinat < idxDummy && idxDummy < idxFilter && idxFilter < idxPax) {
		t.Fatalf("invalid pf.conf section order:\n%s", combined)
	}
	for _, want := range []string{`anchor "orbstack"`, `anchor "com.tailscale/*"`, `anchor "at.obdev.littlesnitch"`, `pass quick on lo0 all`} {
		if !strings.Contains(combined, want) {
			t.Fatalf("dropped live rule %q:\n%s", want, combined)
		}
	}

	// 2. Active com.pax-connect anchor returns alreadyPresent=true.
	if _, already := assembleMainPFRuleset("anchor \"com.apple/*\"\nanchor \"com.pax-connect\" all\n", ""); !already {
		t.Fatal("expected alreadyPresent=true for active com.pax-connect anchor")
	}

	// 3. Empty live ruleset returns empty combined and alreadyPresent=false.
	if got, already := assembleMainPFRuleset("", ""); got != "" || already {
		t.Fatalf("expected empty/false for blank ruleset, got (%q, %v)", got, already)
	}
}

func TestBuildPFAnchorRulesInjectionFuzz(t *testing.T) {
	badTUNs := []string{"", "utun", "utun7\npass all", "en0", "../utun7", "utun7;id", "utun-1"}
	for _, tun := range badTUNs {
		if _, err := buildPFAnchorRules(tun, []string{"en0"}); err == nil {
			t.Fatalf("expected invalid TUN %q to be rejected", tun)
		}
	}
	badPhys := []string{"en0;id", "en0\npass all", "../en0", "en-0", "en0 en1"}
	for _, phys := range badPhys {
		if _, err := buildPFAnchorRules("utun7", []string{phys}); err == nil {
			t.Fatalf("expected invalid phys iface %q to be rejected", phys)
		}
	}
	rules, err := buildPFAnchorRules("utun7", []string{"en5", "en0", "en5", "en1"})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(rules, "on { en0, en1, en5 }") {
		t.Fatalf("expected sorted deduped interface set, got:\n%s", rules)
	}
}

type safePFGuard struct {
	mu      sync.Mutex
	armed   bool
	arms    int
	disarms int
}

func (f *safePFGuard) Arm(string, []string) error {
	f.mu.Lock()
	f.armed = true
	f.arms++
	f.mu.Unlock()
	return nil
}
func (f *safePFGuard) Disarm() error {
	f.mu.Lock()
	f.armed = false
	f.disarms++
	f.mu.Unlock()
	return nil
}
func (f *safePFGuard) CleanupStale() error { return nil }
func (f *safePFGuard) Close() error        { return f.Disarm() }

type safeDNSTakeover struct {
	mu      sync.Mutex
	armed   bool
	arms    int
	disarms int
}

func (f *safeDNSTakeover) Arm(bool) error {
	f.mu.Lock()
	f.armed = true
	f.arms++
	f.mu.Unlock()
	return nil
}
func (f *safeDNSTakeover) Disarm() error {
	f.mu.Lock()
	f.armed = false
	f.disarms++
	f.mu.Unlock()
	return nil
}
func (f *safeDNSTakeover) Close() error { return f.Disarm() }

type safeIfaceRuntime struct {
	mu    sync.Mutex
	state string
	iface string
}

func (*safeIfaceRuntime) Register(grpc.ServiceRegistrar) {}
func (r *safeIfaceRuntime) Apply(string) error {
	r.mu.Lock()
	r.state = "STARTED"
	r.mu.Unlock()
	return nil
}
func (r *safeIfaceRuntime) Clear() error {
	r.mu.Lock()
	r.state = "IDLE"
	r.mu.Unlock()
	return nil
}
func (r *safeIfaceRuntime) Status() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.state
}
func (*safeIfaceRuntime) Close()               {}
func (*safeIfaceRuntime) RecordFailure(string) {}
func (r *safeIfaceRuntime) Interface() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.iface
}

func TestCoreAntiBypassConcurrentRaceStress(t *testing.T) {
	pf := &safePFGuard{}
	dns := &safeDNSTakeover{}
	rt := &safeIfaceRuntime{iface: "utun7"}
	var epochMu sync.Mutex
	epochIdx := 0

	s := &server{
		runtime:     rt,
		parse:       func(_ context.Context, raw []byte, _ string, _ int) (string, error) { return string(raw), nil },
		pfGuard:     pf,
		dnsTakeover: dns,
		physIfaces:  func() []string { return []string{"en0"} },
		physical: func(context.Context) (network.Physical, error) {
			epochMu.Lock()
			epochIdx++
			e := fmt.Sprintf("e%d", epochIdx)
			epochMu.Unlock()
			return network.Physical{Name: "en0", Epoch: e}, nil
		},
		done:    make(chan struct{}),
		stateCh: make(chan struct{}),
	}

	dual := `{"inbounds":[{"type":"tun","address":["172.29.231.1/30","fdfe:dcba:9876::1/126"]}]}`
	v4 := `{"inbounds":[{"type":"tun","address":["172.29.231.1/30"]}]}`
	ctx := context.Background()

	var wg sync.WaitGroup
	for g := 0; g < 16; g++ {
		wg.Add(1)
		go func(id int) {
			defer wg.Done()
			for i := 0; i < 25; i++ {
				switch (id + i) % 5 {
				case 0:
					prof := dual
					if i%2 == 1 {
						prof = v4
					}
					_, _ = s.ApplyProfile(ctx, &pb.ApplyProfileRequest{ProfileJson: prof, Revision: uint64(i + 1), BypassGuard: (id+i)%2 == 0})
				case 1:
					_, _ = s.SetBypassGuard(ctx, &pb.SetBypassGuardRequest{Enabled: i%2 == 0})
				case 2:
					s.handleNetworkChange(ctx)
				case 3:
					_, _ = s.ClearProfile(ctx, nil)
				default:
					_, _ = s.Hello(ctx, nil)
				}
			}
		}(g)
	}
	wg.Wait()

	if err := s.clearRuntime(ctx); err != nil {
		t.Fatal(err)
	}
	pf.mu.Lock()
	pfArmed := pf.armed
	pf.mu.Unlock()
	dns.mu.Lock()
	dnsArmed := dns.armed
	dns.mu.Unlock()
	if pfArmed || dnsArmed {
		t.Fatalf("expected disarmed after ClearProfile, got pfArmed=%v dnsArmed=%v", pfArmed, dnsArmed)
	}
}
