package config

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestNetworkPrivacyPersistenceAndMalformedStore(t *testing.T) {
	dir, e := filepath.EvalSymlinks(t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	_ = os.Chmod(dir, 0700)
	store := NewNetworkPrivacyStore(filepath.Join(dir, "privacy.json"), uint32(os.Geteuid()))
	p, exists, e := store.Load()
	if e != nil || exists || p.DNSMode != "balanced" || !p.WebRTC || !p.BypassGuard {
		t.Fatal(p, exists, e)
	}
	p.DNSMode = "strict"
	p.WebRTC = false
	p.BypassGuard = false
	if e = store.Save(context.Background(), p); e != nil {
		t.Fatal(e)
	}
	got, exists, e := store.Load()
	if e != nil || !exists || got != p {
		t.Fatal("restart changed policy")
	}
	// Legacy files without webrtc keep it OFF; missing bypass_guard defaults to ON.
	_ = os.WriteFile(filepath.Join(dir, "privacy.json"), []byte(`{"revision":1,"dns_mode":"balanced"}`), 0600)
	if legacy, _, e := store.Load(); e != nil || legacy.WebRTC || !legacy.BypassGuard {
		t.Fatal("legacy defaults mismatch (want webrtc=false, bypass_guard=true)", legacy, e)
	}
	// Explicit false for bypass_guard stays OFF across reloads.
	_ = os.WriteFile(filepath.Join(dir, "privacy.json"), []byte(`{"revision":1,"dns_mode":"balanced","webrtc":true,"bypass_guard":false}`), 0600)
	if explicit, _, e := store.Load(); e != nil || !explicit.WebRTC || explicit.BypassGuard {
		t.Fatal("explicit bypass_guard=false was overridden", explicit, e)
	}
	_ = os.WriteFile(filepath.Join(dir, "privacy.json"), []byte(`{"revision":1,"dns_mode":"invalid"}`), 0600)
	if _, _, e = store.Load(); e == nil {
		t.Fatal("corruption silently defaulted")
	}
}
func TestWebRTCEnforcementKeepsRuleLabelsAligned(t *testing.T) {
	l := NewRoutingLibrary()
	l.WebRTC = true
	rules, labels, e := CompileRoutingEvidence(l, nil, nil, true)
	if e != nil || len(rules) != len(labels) {
		t.Fatal(e)
	}
	if rules[0]["action"] != "sniff" || rules[1]["action"] != "hijack-dns" || rules[2]["outbound"] != "proxy" || rules[2]["type"] != "logical" {
		t.Fatal("STUN enforcement not ordered after bootstrap rules (ipv6=true)", rules)
	}
	rulesV4, labelsV4, e := CompileRoutingEvidence(l, nil, nil, false)
	if e != nil || len(rulesV4) != len(labelsV4) {
		t.Fatal(e)
	}
	if rulesV4[0]["action"] != "sniff" || rulesV4[1]["action"] != "hijack-dns" || rulesV4[2]["action"] != "reject" || rulesV4[3]["outbound"] != "proxy" || rulesV4[3]["type"] != "logical" {
		t.Fatal("STUN enforcement must follow IPv6 reject when ipv6=false", rulesV4)
	}
}

func TestEncryptedDNSGuardBalancedAndStrict(t *testing.T) {
	for _, mode := range []string{"balanced", "strict"} {
		l := NewRoutingLibrary()
		l.WebRTC = true
		l.DNSMode = mode
		rules, labels, err := CompileRoutingEvidence(l, nil, nil, true)
		if err != nil || len(rules) != len(labels) {
			t.Fatalf("%s: %v len=%d/%d", mode, err, len(rules), len(labels))
		}
		if rules[0]["action"] != "sniff" || rules[1]["action"] != "hijack-dns" || rules[2]["type"] != "logical" {
			t.Fatalf("%s: bootstrap/STUN order broken: %+v", mode, rules[:4])
		}
		port853 := rules[3]
		if port853["port"] != uint16(853) {
			t.Fatalf("%s: expected port 853 guard at index 3, got %+v", mode, port853)
		}
		if mode == "balanced" && port853["outbound"] != "proxy" {
			t.Fatalf("balanced 853 must route via proxy: %+v", port853)
		}
		if mode == "strict" {
			if port853["action"] != "reject" {
				t.Fatalf("strict 853 must reject: %+v", port853)
			}
			if rules[4]["port"] != uint16(443) || rules[4]["action"] != "reject" || rules[5]["port"] != uint16(443) || rules[5]["action"] != "reject" {
				t.Fatalf("strict domestic DoH guards missing: %+v", rules[4:6])
			}
		}
	}
}
