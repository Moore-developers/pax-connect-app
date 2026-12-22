package singbox

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"strings"
	"testing"

	"pax-connect/daemon/internal/config"
)

func TestCoreCatalogProfileOmitsUnusableFixedRouteWithoutTakingDownCurrentRoute(t *testing.T) {
	ctx := context.Background()
	rules := testRules(t)
	b := testProfile()
	b.ID, b.IPv4Only = "b", true
	a := b
	a.ID, a.Server = "a", "2001:db8::1"
	library := config.NewRoutingLibrary()
	library.Packages[0].Rules = []config.RoutingEntry{
		{ID: "fixed", Method: "domain", Target: "api.anthropic.com", Destination: "route:a", Enabled: true},
	}
	b.Routing = &library
	raw, err := CoreCatalogProfile(ctx, []config.RouteConfig{a, b}, b, rules, "127.0.0.1:17890")
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(raw, config.RuntimeTag(a)) || !strings.Contains(raw, config.RuntimeTag(b)) ||
		!strings.Contains(raw, "\"no_drop\":true") {
		t.Fatal("unusable candidate survived in the profile or lost its reject rule")
	}
	if _, err = ValidateCoreOptions(ctx, []byte(raw), t.TempDir(), 17890); err != nil {
		t.Fatal("the core could not admit B with A rejected:", err)
	}
	if _, err = CoreCatalogProfile(ctx, []config.RouteConfig{a, b}, a, rules, "127.0.0.1:17890"); !errors.Is(err, config.ErrIPv6Unavailable) {
		t.Fatalf("selecting unusable A should fail explicitly, got %v", err)
	}
}

func TestCoreCatalogProfileOmitsRouteRejectedByNativeConstructor(t *testing.T) {
	ctx := context.Background()
	rules := testRules(t)
	b := testProfile()
	b.ID = "b"
	a, err := config.RouteFromDocument([]byte(`{
		"type":"vmess","tag":"A","server":"test.invalid","server_port":443,
		"uuid":"00000000-0000-4000-8000-000000000001","packet_encoding":"unknown",
		"transport":{"type":"ws","path":"/"}
	}`), "a", "")
	if err != nil {
		t.Fatal(err)
	}
	if err = ValidateRouteDocument(ctx, a.Document); err != nil {
		t.Fatalf("fixture should decode like a saved legacy document: %v", err)
	}
	library := config.NewRoutingLibrary()
	library.Packages[0].Rules = []config.RoutingEntry{
		{ID: "fixed", Method: "domain", Target: "api.anthropic.com", Destination: "route:a", Enabled: true},
	}
	b.Routing = &library
	raw, err := CoreCatalogProfile(ctx, []config.RouteConfig{a}, b, rules, "127.0.0.1:17890")
	if err != nil || strings.Contains(raw, config.RuntimeTag(a)) || !strings.Contains(raw, "\"no_drop\":true") {
		t.Fatalf("invalid outbound should be replaced by the matching reject: %v", err)
	}
}

func TestValidateCatalogRouteMatchesCoreCatalogProfile(t *testing.T) {
	ctx := context.Background()
	valid := testProfile()
	valid.ID = "valid"
	if err := ValidateCatalogRoute(ctx, valid, false); err != nil {
		t.Fatalf("valid dual-stack route failed: %v", err)
	}
	if err := ValidateCatalogRoute(ctx, valid, true); err != nil {
		t.Fatalf("valid ipv4-only route failed: %v", err)
	}
	v6 := valid
	v6.ID, v6.Server = "v6", "2001:db8::1"
	if err := ValidateCatalogRoute(ctx, v6, true); !errors.Is(err, config.ErrIPv6Unavailable) {
		t.Fatalf("ipv6 literal with ipv4Only=true got %v, want ErrIPv6Unavailable", err)
	}
	invalid, err := config.RouteFromDocument([]byte(`{
		"type":"vmess","tag":"A","server":"test.invalid","server_port":443,
		"uuid":"00000000-0000-4000-8000-000000000001","packet_encoding":"unknown",
		"transport":{"type":"ws","path":"/"}
	}`), "invalid", "")
	if err != nil {
		t.Fatal(err)
	}
	if err := ValidateCatalogRoute(ctx, invalid, false); err == nil {
		t.Fatal("route rejected by native constructor must fail ValidateCatalogRoute")
	}
}

func TestCoreCatalogProfileBuildsSelectableRoutes(t *testing.T) {
	a := testProfile()
	a.ID = "a"
	a.ResolvedConfigRevision = 1
	b := a
	b.ID = "b"
	b.ResolvedConfigRevision = 2
	raw, err := CoreCatalogProfile(context.Background(), []config.RouteConfig{a, b}, a, testRules(t), "127.0.0.1:17890")
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		Outbounds []struct {
			Type, Tag, Default string
			Outbounds          []string
		}
	}
	if err = json.Unmarshal([]byte(raw), &doc); err != nil {
		t.Fatal(err)
	}
	found := false
	for _, o := range doc.Outbounds {
		if o.Type == "selector" && o.Tag == "proxy" {
			found = true
			if o.Default != config.RuntimeTag(a) || len(o.Outbounds) != 2 {
				t.Fatal("selector lost routes")
			}
		}
	}
	if !found {
		t.Fatal("missing runtime selector")
	}
}

func TestOfflinePolicyMatchesGeneratedCoreRules(t *testing.T) {
	p := testProfile()
	p.ID = "fixture"
	p.ResolvedConfigRevision = 1
	raw, err := CoreCatalogProfile(context.Background(), []config.RouteConfig{p}, p, testRules(t), "127.0.0.1:17890")
	if err != nil {
		t.Fatal(err)
	}
	var document struct {
		Route struct {
			Rules []json.RawMessage
			Final string
		}
	}
	if err = json.Unmarshal([]byte(raw), &document); err != nil {
		t.Fatal(err)
	}
	offline := config.ConfiguredRoutingRules()
	// CoreCatalogProfile applies ApplyFakeIPDirectResolve, inserting one action=resolve rule
	// right before geosite-cn direct (len(offline) rules total instead of len(offline)-1).
	if len(document.Route.Rules) != len(offline) || document.Route.Final != config.DefaultRoutingOutbound {
		t.Fatal("offline policy diverged", len(offline), document.Route)
	}
	for i, rawRule := range document.Route.Rules {
		var fields map[string]any
		if err = json.Unmarshal(rawRule, &fields); err != nil {
			t.Fatal(err)
		}
		if _, leaked := fields["View"]; leaked {
			t.Fatal("presentation metadata entered core")
		}
		switch i {
		case 0:
			if fields["action"] != "sniff" {
				t.Fatal(fields)
			}
		case 1:
			if fields["action"] != "hijack-dns" {
				t.Fatal(fields)
			}
		case 2:
			if fields["ip_is_private"] != true || fields["outbound"] != "direct" {
				t.Fatal(fields)
			}
		case 3:
			if fields["outbound"] != "proxy" {
				t.Fatal(fields)
			}
		case 4:
			if fields["action"] != "resolve" || fields["server"] != "dns-domestic" || fields["rule_set"] != "geosite-cn" {
				t.Fatal(fields)
			}
		case 5, 6:
			if fields["outbound"] != "direct" {
				t.Fatal(fields)
			}
		}
	}
}

func TestCoreCatalogProfileRulesMatchCompiledRouting(t *testing.T) {
	p := testProfile()
	p.ID = "fixture"
	p.ResolvedConfigRevision = 1
	p.NetworkPrivacy.WebRTC = true
	library := config.NewRoutingLibrary()
	for i := range library.Packages {
		if library.Packages[i].Kind == "geo" {
			library.Packages[i].GeoContent = []config.RoutingEntry{
				{ID: "geosite", Method: "source", Target: "geosite", Enabled: true, Match: json.RawMessage(`{"domain":["example.cn"]}`)},
				{ID: "geoip", Method: "source", Target: "geoip", Enabled: true, Match: json.RawMessage(`{"ip_cidr":["203.0.113.0/24"]}`)},
			}
		}
	}
	p.Routing = &library
	raw, err := CoreCatalogProfile(context.Background(), []config.RouteConfig{p}, p, testRules(t), "127.0.0.1:17890")
	if err != nil {
		t.Fatal(err)
	}
	var document struct {
		Route struct{ Rules []map[string]any }
	}
	if err = json.Unmarshal([]byte(raw), &document); err != nil {
		t.Fatal(err)
	}
	expectedLibrary := library
	expectedLibrary.WebRTC = true
	compiled, err := config.CompileRouting(expectedLibrary, p.RoutingApplications, map[string]string{"route:" + p.ID: config.RuntimeTag(p)}, true)
	if err != nil {
		t.Fatal(err)
	}
	var want []map[string]any
	data, _ := json.Marshal(compiled)
	if err = json.Unmarshal(data, &want); err != nil {
		t.Fatal(err)
	}
	gotRules, wantRules := normalizeSingletons(document.Route.Rules), normalizeSingletons(want)
	if !reflect.DeepEqual(gotRules, wantRules) {
		got, _ := json.MarshalIndent(gotRules, "", " ")
		exp, _ := json.MarshalIndent(wantRules, "", " ")
		t.Fatalf("route rules diverged from CompileRouting\ngot: %s\nwant: %s", got, exp)
	}
	for _, rule := range document.Route.Rules {
		if rule["action"] == "hijack-dns" {
			if _, merged := rule["ip_is_private"]; merged {
				t.Fatal("hijack-dns merged ip_is_private", rule)
			}
		}
		if rule["ip_is_private"] == true {
			if _, merged := rule["rule_set"]; merged {
				t.Fatal("private-network rule merged rule_set", rule)
			}
		}
	}
}

// normalizeSingletons folds one-element arrays to scalars: sing-box emits Listable
// values that way, which is the same JSON meaning.
func normalizeSingletons(v any) any {
	switch x := v.(type) {
	case []map[string]any:
		out := make([]any, len(x))
		for i := range x {
			out[i] = normalizeSingletons(x[i])
		}
		return out
	case []any:
		if len(x) == 1 {
			if _, nested := x[0].(map[string]any); !nested {
				return normalizeSingletons(x[0])
			}
		}
		out := make([]any, len(x))
		for i := range x {
			out[i] = normalizeSingletons(x[i])
		}
		return out
	case map[string]any:
		out := map[string]any{}
		for k, e := range x {
			out[k] = normalizeSingletons(e)
		}
		return out
	}
	return v
}

func TestCoreCatalogProfileTrimsIdleRouteDNSServersAndEnablesSelectorInterrupt(t *testing.T) {
	ctx := context.Background()
	rules := testRules(t)
	var catalog []config.RouteConfig
	for i := 0; i < 20; i++ {
		p := testProfile()
		p.ID = "node-" + string(rune('a'+i))
		p.ResolvedConfigRevision = uint64(i + 1)
		catalog = append(catalog, p)
	}
	selected := catalog[0]
	library := config.NewRoutingLibrary()
	library.Packages[0].Rules = []config.RoutingEntry{
		{ID: "pin-c", Method: "domain", Target: "api.anthropic.com", Destination: "route:" + catalog[2].ID, Enabled: true},
	}
	selected.Routing = &library

	raw, err := CoreCatalogProfile(ctx, catalog, selected, rules, "127.0.0.1:17890")
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		DNS struct {
			Servers []struct {
				Tag string `json:"tag"`
			} `json:"servers"`
		} `json:"dns"`
		Outbounds []struct {
			Tag                       string `json:"tag"`
			InterruptExistConnections bool   `json:"interrupt_exist_connections"`
		} `json:"outbounds"`
	}
	if err := json.Unmarshal([]byte(raw), &doc); err != nil {
		t.Fatal(err)
	}
	routeDNSCount := 0
	hasPinnedDNS := false
	wantPinnedDNS := "dns-route-" + config.RuntimeTag(catalog[2])
	for _, srv := range doc.DNS.Servers {
		if strings.HasPrefix(srv.Tag, "dns-route-") {
			routeDNSCount++
			if srv.Tag == wantPinnedDNS {
				hasPinnedDNS = true
			}
		}
	}
	if routeDNSCount != 1 || !hasPinnedDNS {
		t.Fatalf("routeDNSCount=%d hasPinnedDNS=%v, want exactly 1 (%s) out of 20 routes", routeDNSCount, hasPinnedDNS, wantPinnedDNS)
	}
	foundSelector := false
	for _, out := range doc.Outbounds {
		if out.Tag == "proxy" {
			foundSelector = true
			if !out.InterruptExistConnections {
				t.Fatal("expected proxy selector to enable interrupt_exist_connections")
			}
		}
	}
	if !foundSelector {
		t.Fatal("missing proxy selector")
	}
}
