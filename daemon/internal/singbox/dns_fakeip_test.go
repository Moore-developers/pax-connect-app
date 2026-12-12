package singbox

import (
	"context"
	"encoding/json"
	"net/netip"
	"path/filepath"
	"testing"
	"time"

	"github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	"pax-connect/daemon/internal/config"
)

func TestProxyOnlyFakeIPPolicyAndRuntime(t *testing.T) {
	p := testProfile()
	p.NetworkPrivacy = config.DefaultNetworkPrivacy()
	p.NetworkPrivacy.DNSMode = "balanced"
	policy, err := dnsPolicy(p, true)
	if err != nil {
		t.Fatal(err)
	}
	// Replace external DoH servers with unreachable loopback UDP so any real
	// upstream query fails fast; FakeIP must answer locally in <10ms.
	policy["servers"] = []any{
		map[string]any{"type": "udp", "tag": "dns-remote", "server": "127.0.0.1", "server_port": 1},
		map[string]any{"type": "udp", "tag": "dns-local", "server": "127.0.0.1", "server_port": 1},
		map[string]any{"type": "udp", "tag": "dns-domestic", "server": "127.0.0.1", "server_port": 1},
		map[string]any{"type": "local", "tag": "dns-intranet"},
		map[string]any{"type": "fakeip", "tag": "dns-fakeip", "inet4_range": "198.18.0.0/15", "inet6_range": "fc00::/18"},
	}
	rules := policy["rules"].([]any)
	// Strip rule_set rules in this unit test so no bundled .srs files are required.
	filtered := make([]any, 0, len(rules))
	for _, rawRule := range rules {
		m, ok := rawRule.(map[string]any)
		if ok && m["rule_set"] != nil {
			continue
		}
		filtered = append(filtered, rawRule)
	}
	policy["rules"] = filtered

	state := t.TempDir()
	doc := map[string]any{
		"log":       map[string]any{"level": "error"},
		"outbounds": []any{map[string]any{"type": "direct", "tag": "direct"}, map[string]any{"type": "direct", "tag": "proxy"}},
		"route":     map[string]any{"final": "proxy"},
		"dns":       policy,
	}
	raw, _ := json.Marshal(doc)
	canonical, err := ValidateCoreOptions(context.Background(), raw, state, 17893)
	if err != nil {
		t.Fatalf("ValidateCoreOptions rejected fakeip profile: %v", err)
	}
	var validated map[string]any
	if err := json.Unmarshal([]byte(canonical), &validated); err != nil {
		t.Fatal(err)
	}
	cache := validated["experimental"].(map[string]any)["cache_file"].(map[string]any)
	if cache["enabled"] != true || cache["store_fakeip"] != nil || cache["store_dns"] != true {
		t.Fatalf("expected pure-RAM fakeip (store_fakeip unset) and store_dns=true, got %v", cache)
	}

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	if err := r.Apply(canonical); err != nil {
		t.Fatalf("CoreRuntime.Apply failed: %v", err)
	}
	q := new(dns.Msg)
	q.SetQuestion("brand-new-foreign-site.example.com.", dns.TypeA)
	start := time.Now()
	answer, err := r.current().Instance().Box().DNSRouter().Exchange(context.Background(), q, adapter.DNSQueryOptions{})
	elapsed := time.Since(start)
	if err != nil || answer == nil || len(answer.Answer) != 1 {
		t.Fatalf("FakeIP exchange failed: answer=%v err=%v", answer, err)
	}
	aRec, ok := answer.Answer[0].(*dns.A)
	if !ok {
		t.Fatalf("expected A record, got %T", answer.Answer[0])
	}
	ip, ok := netip.AddrFromSlice(aRec.A)
	if !ok || !netip.MustParsePrefix("198.18.0.0/15").Contains(ip) {
		t.Fatalf("expected IP in 198.18.0.0/15, got %v", aRec.A)
	}
	if elapsed > 50*time.Millisecond {
		t.Fatalf("FakeIP lookup too slow: %v", elapsed)
	}

	// Verify HTTPS (Type 65) returns instant empty NOERROR without upstream DoH.
	qHTTPS := new(dns.Msg)
	qHTTPS.SetQuestion("brand-new-foreign-site.example.com.", dns.TypeHTTPS)
	startHTTPS := time.Now()
	ansHTTPS, err := r.current().Instance().Box().DNSRouter().Exchange(context.Background(), qHTTPS, adapter.DNSQueryOptions{})
	if err != nil || ansHTTPS == nil || ansHTTPS.Rcode != dns.RcodeSuccess || len(ansHTTPS.Answer) != 0 || time.Since(startHTTPS) > 50*time.Millisecond {
		t.Fatalf("HTTPS fast NOERROR failed: ans=%v err=%v elapsed=%v", ansHTTPS, err, time.Since(startHTTPS))
	}

	// Reject arbitrary fakeip tags in core policy.
	badDoc := map[string]any{
		"dns": map[string]any{
			"servers": []any{map[string]any{"type": "fakeip", "tag": "custom-fakeip", "inet4_range": "198.18.0.0/15"}},
		},
		"experimental": map[string]any{"cache_file": map[string]any{"path": filepath.Join(state, "cache.db")}},
	}
	badRaw, _ := json.Marshal(badDoc)
	if _, err := ValidateCoreOptions(context.Background(), badRaw, state, 17893); err == nil || err.Error() != "core_dns_server_forbidden" {
		t.Fatalf("expected core_dns_server_forbidden for custom fakeip tag, got %v", err)
	}
}
