package coreclient

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
)

// UpdateRouting preserves the last committed transport profile and changes only its route rules.
func (s *Session) UpdateRouting(ctx context.Context, l config.RoutingLibrary, apps []config.RoutingApplication, routes map[string]string) error {
	client, gen, hello, err := s.openHello(ctx)
	if err != nil {
		return err
	}
	if hello.ServiceStatus != "STARTED" || s.lastProfile == "" || hello.RuntimeSession != s.rulesRuntimeSession {
		return errors.New("routing_runtime_unavailable")
	}
	neededFixed := referencedFixedRoutes(l, true)
	loaded := make(map[string]string, len(routes))
	for id, tag := range routes {
		if !s.tags[tag] {
			if neededFixed[id] && !s.catalogTags[tag] {
				return errors.New("routing_refresh_required")
			}
			continue
		}
		loaded[id] = tag
	}
	l.WebRTC = s.lastWebRTC
	l.DNSMode = s.lastDNSMode
	compiled, sources, err := config.CompileRoutingEvidence(l, apps, loaded, !s.lastIPv4Only)
	if err != nil {
		return err
	}
	var doc map[string]any
	if json.Unmarshal([]byte(s.lastProfile), &doc) != nil {
		return ErrUnavailable
	}
	route, ok := doc["route"].(map[string]any)
	if !ok {
		return ErrUnavailable
	}
	dns, ok := doc["dns"].(map[string]any)
	if !ok {
		return ErrUnavailable
	}
	if hasFakeIPServer(dns) {
		compiled, sources = config.ApplyFakeIPDirectResolve(compiled, sources, s.lastDNSMode)
	}
	route["rules"] = compiled
	dnsTags := map[string]string{}
	existingDNS := dnsServerTags(dns)
	for id, tag := range loaded {
		dnsTag := "dns-route-" + tag
		if existingDNS[dnsTag] {
			dnsTags[id] = dnsTag
		} else if neededFixed[id] {
			return errors.New("routing_refresh_required")
		}
	}
	dnsRules, err := config.DNSRoutingRules(l, apps, dnsTags, s.lastDNSMode)
	if err != nil {
		return err
	}
	if hasFakeIPServer(dns) {
		dnsRules = config.ApplyFakeIPDNSRulesForProxy(dnsRules, s.lastDNSMode, l.ProxyIPv4Only)
	}
	if s.lastIPv4Only {
		dnsRules = append([]map[string]any{{"query_type": []string{"AAAA"}, "action": "predefined", "rcode": "NOERROR"}}, dnsRules...)
	}
	dns["rules"] = dnsRules
	raw, err := json.Marshal(doc)
	if err != nil {
		return ErrUnavailable
	}
	ack, err := client.UpdateRouting(ctx, &pb.ApplyProfileRequest{ProfileJson: string(raw), Revision: l.Revision, RoutingSources: sources})
	if err != nil || ack.Revision != l.Revision {
		if err != nil {
			s.invalidateClient(gen)
		}
		return errors.New("routing_update_failed")
	}
	s.lastProfile = string(raw)
	s.lastRoutingSources = sources
	s.applied = sha256.Sum256(raw)
	return nil
}

// runtimeOutboundTags reads the private builder output. Catalog candidates
// omitted by the builder must not become eligible for hot updates or switches.
func runtimeOutboundTags(profile string) (map[string]bool, error) {
	var doc struct{ Outbounds []struct{ Tag string } }
	if json.Unmarshal([]byte(profile), &doc) != nil {
		return nil, errors.New("config_invalid")
	}
	tags := make(map[string]bool, len(doc.Outbounds))
	for _, out := range doc.Outbounds {
		tags[out.Tag] = true
	}
	return tags, nil
}

func hasFakeIPServer(dns map[string]any) bool {
	servers, ok := dns["servers"].([]any)
	if !ok {
		return false
	}
	for _, item := range servers {
		srv, ok := item.(map[string]any)
		if ok && srv["type"] == "fakeip" && srv["tag"] == "dns-fakeip" {
			return true
		}
	}
	return false
}

func dnsServerTags(dns map[string]any) map[string]bool {
	out := map[string]bool{}
	servers, ok := dns["servers"].([]any)
	if !ok {
		return out
	}
	for _, item := range servers {
		if srv, ok := item.(map[string]any); ok {
			if tag, _ := srv["tag"].(string); tag != "" {
				out[tag] = true
			}
		}
	}
	return out
}

func referencedFixedRoutes(l config.RoutingLibrary, enabledOnly bool) map[string]bool {
	out := map[string]bool{}
	for _, pkg := range l.Packages {
		if enabledOnly && !pkg.Enabled {
			continue
		}
		if len(pkg.Destination) > 6 && pkg.Destination[:6] == "route:" {
			out[pkg.Destination] = true
		}
		if pkg.Kind == "priority" {
			for _, r := range pkg.Rules {
				if enabledOnly && !r.Enabled {
					continue
				}
				if len(r.Destination) > 6 && r.Destination[:6] == "route:" {
					out[r.Destination] = true
				}
			}
		}
	}
	return out
}
