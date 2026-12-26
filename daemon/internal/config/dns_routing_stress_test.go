package config

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

func TestDNSRoutingMatrixAndScaleStress(t *testing.T) {
	l := NewRoutingLibrary()
	tags := map[string]string{"route:v4": "tag-v4", "route:dual": "tag-dual"}
	l.IPv4OnlyRoutes = map[string]bool{"route:v4": true}

	// Build 300 realistic custom rules spanning domain, domain_suffix, ip_cidr, and port.
	var custom []RoutingEntry
	for i := 0; i < 300; i++ {
		switch i % 4 {
		case 0:
			custom = append(custom, RoutingEntry{
				ID: fmt.Sprintf("d-%d", i), Method: "domain",
				Target: fmt.Sprintf("app%d.example.com", i), Destination: "route:v4", Enabled: true,
			})
		case 1:
			custom = append(custom, RoutingEntry{
				ID: fmt.Sprintf("s-%d", i), Method: "domain_suffix",
				Target: fmt.Sprintf("svc%d.example.org", i), Destination: "route:dual", Enabled: true,
			})
		case 2:
			custom = append(custom, RoutingEntry{
				ID: fmt.Sprintf("ip-%d", i), Method: "cidr",
				Target: fmt.Sprintf("198.51.%d.0/24", i%250), Destination: "direct", Enabled: true,
			})
		default:
			custom = append(custom, RoutingEntry{
				ID: fmt.Sprintf("p-%d", i), Method: "process",
				Target: fmt.Sprintf("/Applications/App%d.app/Contents/MacOS/App", i), Destination: "default", Enabled: true,
			})
		}
	}
	l.Packages[0].Rules = custom

	start := time.Now()
	for _, mode := range []string{"balanced", "strict"} {
		for _, ipv4Only := range []bool{false, true} {
			for _, webrtc := range []bool{false, true} {
				lib := l
				lib.DNSMode = mode
				lib.WebRTC = webrtc
				compiled, sources, err := CompileRoutingEvidence(lib, nil, tags, !ipv4Only)
				if err != nil {
					t.Fatalf("mode=%s v4Only=%v webrtc=%v compile error: %v", mode, ipv4Only, webrtc, err)
				}
				rules, _ := ApplyFakeIPDirectResolve(compiled, sources, mode)
				routeRaw, _ := json.Marshal(rules)
				routeJSON := string(routeRaw)

				// Check M1b port-853 policy.
				if mode == "balanced" {
					if !strings.Contains(routeJSON, "853") || !strings.Contains(routeJSON, `"outbound":"proxy"`) {
						t.Fatalf("balanced mode missing port 853 proxy rule")
					}
				} else {
					if !strings.Contains(routeJSON, "853") || !strings.Contains(routeJSON, `"action":"reject"`) {
						t.Fatalf("strict mode missing port 853 reject rule")
					}
					for _, doh := range []string{"dns.alidns.com", "doh.pub"} {
						if !strings.Contains(routeJSON, doh) {
							t.Fatalf("strict mode missing domestic DoH block for %s", doh)
						}
					}
				}

				dnsRules, err := CompileDNSRouting(lib, nil, tags, mode)
				if err != nil {
					t.Fatalf("mode=%s v4Only=%v webrtc=%v DNS compile error: %v", mode, ipv4Only, webrtc, err)
				}
				finalDNS := ApplyFakeIPDNSRulesForProxy(dnsRules, mode, ipv4Only)
				if ipv4Only {
					for _, r := range finalDNS {
						if r["server"] == "dns-fakeip" {
							raw, _ := json.Marshal(r)
							if strings.Contains(string(raw), `"AAAA"`) {
								t.Fatalf("mode=%s v4Only=true allocated FakeIP AAAA: %s", mode, string(raw))
							}
						}
					}
					// Ensure AAAA suppression exists for proxy-bound queries.
					hasSuppress := false
					for _, r := range finalDNS {
						if r["action"] == "predefined" && r["rcode"] == "NOERROR" {
							raw, _ := json.Marshal(r)
							if strings.Contains(string(raw), `"AAAA"`) {
								hasSuppress = true
								break
							}
						}
					}
					if !hasSuppress {
						t.Fatalf("mode=%s v4Only=true missing predefined NOERROR AAAA suppression", mode)
					}
				}
				// Ensure domestic AAAA is never preceded by AAAA suppression.
				for i, r := range finalDNS {
					if r["server"] == "dns-domestic" && i > 0 {
						prev := finalDNS[i-1]
						if prev["action"] == "predefined" && prev["rcode"] == "NOERROR" {
							if qt, ok := prev["query_type"].([]string); ok && len(qt) == 1 && qt[0] == "AAAA" {
								t.Fatalf("mode=%s v4Only=%v suppressed domestic AAAA", mode, ipv4Only)
							}
						}
					}
				}
			}
		}
	}
	elapsed := time.Since(start)
	if elapsed > 2*time.Second {
		t.Fatalf("8-cell x 300-rule DNS/routing matrix too slow: %v", elapsed)
	}
	t.Logf("8-cell x 300-rule matrix compiled and verified in %v", elapsed)
}
