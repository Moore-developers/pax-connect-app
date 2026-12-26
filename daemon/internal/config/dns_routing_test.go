package config

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestDNSRoutingUsesActiveDomainRulesAndMode(t *testing.T) {
	l := NewRoutingLibrary()
	l.Packages[0].Rules = []RoutingEntry{
		{ID: "one", Method: "domain_suffix", Target: "one.example", Destination: "route:one", Enabled: true},
		{ID: "deny", Method: "domain", Target: "deny.example", Destination: "block", Enabled: true},
	}
	tags := map[string]string{"route:one": "dns-route-one"}
	for _, mode := range []string{"balanced", "strict"} {
		rules, err := CompileDNSRouting(l, nil, tags, mode)
		if err != nil {
			t.Fatal(err)
		}
		raw, _ := json.Marshal(rules)
		s := string(raw)
		if !strings.Contains(s, "dns-route-one") || !strings.Contains(s, `"action":"reject"`) {
			t.Fatal(s)
		}
		if strings.Contains(s, "dns-domestic") != (mode == "balanced") {
			t.Fatal(mode, s)
		}
	}
	l.Packages[1].Enabled = false
	rules, err := CompileDNSRouting(l, nil, tags, "balanced")
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(rules)
	if strings.Contains(string(raw), "dns-domestic") {
		t.Fatal("disabled Geo still resolves direct", string(raw))
	}
}

func TestDNSRoutingRejectsQueriesForUnloadedFixedOutbound(t *testing.T) {
	l := NewRoutingLibrary()
	l.WebRTC = true
	l.Packages[0].Rules = []RoutingEntry{
		{ID: "missing", Method: "domain", Target: "missing.example", Destination: "route:missing", Enabled: true},
		{ID: "available", Method: "domain", Target: "available.example", Destination: "route:available", Enabled: true},
		{ID: "deny", Method: "domain", Target: "deny.example", Destination: "block", Enabled: true},
		{ID: "direct", Method: "domain_suffix", Target: "example.test", Destination: "direct", Enabled: true},
	}
	rules, err := CompileDNSRouting(l, nil, map[string]string{"route:available": "dns-available"}, "balanced")
	if err != nil || len(rules) < 4 {
		t.Fatal(rules, err)
	}
	for i, want := range []struct{ field, value string }{
		{"action", "reject"}, {"server", "dns-available"}, {"action", "reject"}, {"server", "dns-domestic"},
	} {
		if rules[i][want.field] != want.value {
			t.Fatalf("unexpected DNS rule %d: %v", i, rules[i])
		}
	}
	if rules[0]["no_drop"] != true || rules[0]["server"] != nil {
		t.Fatal("missing fixed route must refuse DNS without choosing another resolver", rules[0])
	}
}

func TestDNSRoutingPreservesFollowDefaultAndRejectsUnknownPredicates(t *testing.T) {
	l := NewRoutingLibrary()
	l.Packages[0].Rules = []RoutingEntry{
		{ID: "skip", Method: "domain", Target: "skip.example", Destination: "default", Enabled: true},
		{ID: "direct", Method: "domain_suffix", Target: "group.example", Destination: "direct", Enabled: true},
	}
	rules, err := CompileDNSRouting(l, nil, nil, "balanced")
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(rules[0])
	if !strings.Contains(string(raw), `"invert":true`) || !strings.Contains(string(raw), "skip.example") {
		t.Fatal(string(raw))
	}
	mixed := map[string]any{"type": "logical", "mode": "and", "rules": []any{map[string]any{"domain": []string{"secret.example"}}, map[string]any{"ip_cidr": []string{"192.0.2.0/24"}}}}
	if match, _ := dnsQueryMatch(mixed); match != nil {
		t.Fatal("IP predicate silently dropped")
	}
}

func TestDNSRoutingSuppressesAAAAForIPv4OnlyFixedRoute(t *testing.T) {
	l := NewRoutingLibrary()
	l.Packages[0].Rules = []RoutingEntry{
		{ID: "v4", Method: "domain", Target: "v4only.example", Destination: "route:v4node", Enabled: true},
		{ID: "dual", Method: "domain", Target: "dual.example", Destination: "route:dualnode", Enabled: true},
	}
	l.IPv4OnlyRoutes = map[string]bool{"route:v4node": true}
	tags := map[string]string{"route:v4node": "dns-v4", "route:dualnode": "dns-dual"}
	rules, err := CompileDNSRouting(l, nil, tags, "balanced")
	if err != nil {
		t.Fatal(err)
	}
	if len(rules) < 3 {
		t.Fatalf("expected at least AAAA suppress + v4 route + dual route, got %d: %+v", len(rules), rules)
	}
	if rules[0]["action"] != "predefined" || rules[0]["rcode"] != "NOERROR" || rules[0]["type"] != "logical" {
		t.Fatalf("expected logical AAAA NOERROR rule first, got %+v", rules[0])
	}
	if rules[1]["server"] != "dns-v4" || rules[2]["server"] != "dns-dual" {
		t.Fatalf("unexpected fixed DNS route order: %+v", rules)
	}
	withFake := ApplyFakeIPDNSRules(rules, "balanced")
	foundPredefined := false
	for _, r := range withFake {
		if r["action"] == "predefined" && r["rcode"] == "NOERROR" && r["type"] == "logical" {
			foundPredefined = true
		}
	}
	if !foundPredefined {
		t.Fatalf("ApplyFakeIPDNSRules dropped fixed-route AAAA suppression: %+v", withFake)
	}
}

func TestApplyFakeIPDNSRulesForProxySuppressesOnlyProxyAAAA(t *testing.T) {
	base := []map[string]any{
		{"domain_suffix": []string{"local", "lan", "home.arpa"}, "server": "dns-intranet"},
		{"domain": []string{"cn.example"}, "server": "dns-domestic"},
		{"rule_set": []string{"geosite-google"}, "server": "dns-remote"},
		{"type": "logical", "mode": "or", "server": "dns-remote", "rules": []any{
			map[string]any{"process_path_regex": []string{"^/"}, "invert": true},
			map[string]any{"process_path": []string{"/usr/sbin/mDNSResponder"}},
		}},
		{"process_path": []string{"/Applications/App.app/Contents/MacOS/App"}, "server": "dns-remote"},
		{"domain": []string{"dual.example"}, "server": "dns-route-dual"},
	}
	got := ApplyFakeIPDNSRulesForProxy(base, "balanced", true)
	raw, _ := json.Marshal(got)
	s := string(raw)
	// No FakeIP rule may allocate AAAA when proxyIPv4Only is true.
	for _, r := range got {
		if r["server"] == "dns-fakeip" {
			if qt, ok := r["query_type"].([]string); ok {
				for _, q := range qt {
					if q == "AAAA" {
						t.Fatalf("FakeIP must not include AAAA when proxyIPv4Only: %+v", r)
					}
				}
			}
			if sub, ok := r["rules"].([]any); ok {
				if subRaw, _ := json.Marshal(sub[0]); strings.Contains(string(subRaw), "AAAA") {
					t.Fatalf("logical FakeIP must not include AAAA when proxyIPv4Only: %+v", r)
				}
			}
		}
	}
	// Domestic and dual-stack fixed route must NOT be preceded by AAAA suppression.
	for i, r := range got {
		if r["server"] == "dns-domestic" || r["server"] == "dns-route-dual" {
			if i > 0 && got[i-1]["action"] == "predefined" && got[i-1]["rcode"] == "NOERROR" {
				if q, _ := got[i-1]["query_type"].([]string); len(q) == 1 && q[0] == "AAAA" {
					t.Fatalf("direct/dual-stack rule must not suppress AAAA: %+v %+v", got[i-1], r)
				}
			}
		}
	}
	if !strings.Contains(s, `"geosite-google"`) || !strings.Contains(s, `"rcode":"NOERROR"`) {
		t.Fatalf("expected google AAAA suppression: %s", s)
	}
	// Catch-all bare dns-remote must also be preceded by AAAA suppression.
	catchAll := ApplyFakeIPDNSRulesForProxy([]map[string]any{
		{"domain_suffix": []string{"local"}, "server": "dns-intranet"},
		{"server": "dns-remote"},
	}, "balanced", true)
	found := false
	for i, r := range catchAll {
		if r["server"] == "dns-remote" && len(r) == 1 {
			if i > 0 && catchAll[i-1]["action"] == "predefined" && catchAll[i-1]["rcode"] == "NOERROR" {
				found = true
			}
		}
	}
	if !found {
		t.Fatalf("catch-all dns-remote missing preceding AAAA suppression: %+v", catchAll)
	}
}
