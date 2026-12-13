package singbox

import (
	"pax-connect/daemon/internal/config"
	"strings"
	"testing"
	"time"
)

func TestEncryptedPoolBudgetsSeparateDomesticAndOverseas(t *testing.T) {
	t.Parallel()
	dom := &encryptedPool{pool: "domestic"}
	if p, total := dom.budgets(); p != 1500*time.Millisecond || total != 3*time.Second {
		t.Fatalf("domestic budgets = (%v, %v), want (1.5s, 3s)", p, total)
	}
	over := &encryptedPool{pool: "overseas"}
	if p, total := over.budgets(); p != 4*time.Second || total != 8*time.Second {
		t.Fatalf("overseas budgets = (%v, %v), want (4s, 8s)", p, total)
	}
}

func TestCurrentPathTargetsAvoidHTTPSAndCloudflareLoop(t *testing.T) {
	t.Parallel()
	if len(currentPathRaceTargets) == 0 {
		t.Fatal("currentPathRaceTargets must not be empty")
	}
	for _, target := range currentPathRaceTargets {
		if !strings.HasPrefix(target, "http://") {
			t.Fatalf("current-path target %q should use http:// inside encrypted tunnel to avoid inner TLS RTT overhead", target)
		}
		if strings.Contains(target, "cloudflare.com") {
			t.Fatalf("current-path target %q must avoid cloudflare.com self-looping on CF CDN nodes", target)
		}
	}
}

func TestChainEndpointDNSAvoidsCloudflareSelfLoop(t *testing.T) {
	t.Parallel()
	front := config.RouteConfig{
		NodeProfile: config.NodeProfile{
			ID:           "front",
			ProtocolName: "socks",
			Server: "198.51.100.1",
			Port:   1080,
		},
	}
	chain := config.RouteConfig{
		NodeProfile: config.NodeProfile{
			ID:           "final",
			ProtocolName: "socks",
			Server: "u14-s5.example.com",
			Port:   35065,
		},
		Front: &front,
	}
	_, servers, err := plannedOutbounds(chain, "proxy")
	if err != nil {
		t.Fatalf("plannedOutbounds: %v", err)
	}
	if len(servers) != 1 {
		t.Fatalf("expected 1 chain endpoint DNS server, got %d", len(servers))
	}
	if got, _ := servers[0]["server"].(string); got != "8.8.8.8" {
		t.Fatalf("chain endpoint DNS server = %q, want 8.8.8.8", got)
	}
}
