package singbox

import (
	"context"
	"encoding/json"
	"errors"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/daemon"
	"github.com/sagernet/sing-box/experimental/paxobs"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	R "github.com/sagernet/sing-box/route/rule"
	M "github.com/sagernet/sing/common/metadata"
	"maps"
	"net/netip"
	"pax-connect/daemon/internal/config"
	"reflect"
	"slices"
)

// UpdateRouting changes only matching for future connections. The instance, DNS,
// outbounds and existing sockets remain owned by the same StartedService.
func (r *CoreRuntime) UpdateRouting(ctx context.Context, profile string) error {
	tags, err := fixedRoutingTags(profile)
	if err != nil {
		return err
	}
	effective, err := r.fixed.applyProfile(profile)
	if err != nil {
		return err
	}
	// Admit tracking for newly fixed routes before publishing either table.
	// Concurrent matches retain a lease even during the table swap.
	admitted := maps.Clone(r.fixed.tags)
	maps.Copy(admitted, tags)
	r.fixed.gate.configure(admitted)
	previousProfile := r.fixed.baseProfile
	previousSources := slices.Clone(r.fixed.baseSources)
	previousTags := maps.Clone(r.fixed.tags)
	sources := paxobs.RuleNames(r.ctx)
	paxobs.SetRuleNames(r.ctx, r.fixed.applySources(profile, sources))
	err = r.replaceRouting(ctx, effective)
	paxobs.SetRuleNames(r.ctx, sources)
	if err != nil {
		r.fixed.gate.configure(r.fixed.tags)
		return err
	}
	if err := r.fixed.configure(profile); err != nil {
		return err
	}
	r.closeStaleRoutingConnections(ctx, previousProfile, previousSources, previousTags, profile, sources, tags)
	return nil
}

type routingRuleKey struct{ action, identity string }

type routingRuleEntry struct {
	key   routingRuleKey
	index int
}

type addedRuleMatcher struct {
	action string
	rule   adapter.Rule
}

func canonicalRuleIdentity(raw string) string {
	if evidence, ok := config.RecordedRoutingEvidence(raw); ok {
		return evidence.Package + "\x00" + evidence.Method + "\x00" + evidence.Target
	}
	return raw
}

func isUserRoutingEvidence(e config.RoutingMatchEvidence) bool {
	if e.Package == "" || e.Method == "builtin" {
		return false
	}
	switch e.Package {
	case "Pax 内置规则", "Geo 基础包", "WebRTC出口限制", "DNS 隐私保护", "geosite-google", "geosite-cn", "geoip-cn":
		return false
	}
	return true
}

func routingRuleAction(rule map[string]any) string {
	if action, _ := rule["action"].(string); action == "reject" {
		return "reject"
	}
	if tag, _ := rule["outbound"].(string); tag != "" {
		return tag
	}
	return ""
}

func isFixedOutboundTag(tag string) bool {
	return tag != "" && tag != "proxy" && tag != "direct" && tag != "reject"
}

func connectionMatchesAction(conn *daemon.Connection, action string) bool {
	switch action {
	case "direct":
		return conn.Outbound == "direct"
	case "proxy":
		return conn.Outbound == "proxy" || slices.Contains(conn.ChainList, "proxy")
	case "reject", "":
		return false
	default:
		return fixedConnectionUses(conn, action)
	}
}

func trackedRoutingRuleEntries(profile string, sources []string) (map[routingRuleKey]bool, []routingRuleEntry) {
	keys := map[routingRuleKey]bool{}
	var entries []routingRuleEntry
	doc, err := fixedRoutingDocument(profile)
	if err != nil {
		return keys, nil
	}
	for i, rule := range fixedRoutingRules(doc, "route") {
		action := routingRuleAction(rule)
		if action == "" {
			continue
		}
		var identity string
		hasSource := i < len(sources) && sources[i] != ""
		if isFixedOutboundTag(action) {
			if hasSource {
				identity = canonicalRuleIdentity(sources[i])
			} else {
				raw, _ := json.Marshal(rule)
				identity = string(raw)
			}
		} else {
			if !hasSource {
				continue
			}
			evidence, ok := config.RecordedRoutingEvidence(sources[i])
			if !ok || !isUserRoutingEvidence(evidence) {
				continue
			}
			identity = canonicalRuleIdentity(sources[i])
		}
		key := routingRuleKey{action: action, identity: identity}
		keys[key] = true
		entries = append(entries, routingRuleEntry{key: key, index: i})
	}
	return keys, entries
}

func connectionMetadata(conn *daemon.Connection) adapter.InboundContext {
	meta := adapter.InboundContext{
		Inbound:     conn.Inbound,
		InboundType: conn.InboundType,
		Network:     conn.Network,
		Domain:      conn.Domain,
		Protocol:    conn.Protocol,
	}
	if conn.Destination != "" {
		if dest := M.ParseSocksaddr(conn.Destination); dest.IsValid() {
			meta.Destination = dest
			if dest.IsIP() {
				meta.DestinationAddresses = []netip.Addr{dest.Addr}
			} else if meta.Domain == "" && dest.IsFqdn() {
				meta.Domain = dest.Fqdn
			}
		}
	}
	if conn.ProcessInfo != nil {
		meta.ProcessInfo = &adapter.ConnectionOwner{
			ProcessPath: conn.ProcessInfo.ProcessPath,
		}
	}
	return meta
}

func (r *CoreRuntime) compileAddedRuleMatchers(profile string, added []routingRuleEntry) []addedRuleMatcher {
	if len(added) == 0 {
		return nil
	}
	var opts option.Options
	if opts.UnmarshalJSONContext(r.ctx, []byte(profile)) != nil || opts.Route == nil {
		return nil
	}
	logger := log.NewNOPFactory().Logger()
	matchers := make([]addedRuleMatcher, 0, len(added))
	for _, entry := range added {
		if entry.index < 0 || entry.index >= len(opts.Route.Rules) {
			continue
		}
		matcher, err := R.NewRule(r.ctx, logger, opts.Route.Rules[entry.index], false)
		if err != nil {
			continue
		}
		matchers = append(matchers, addedRuleMatcher{action: entry.key.action, rule: matcher})
	}
	return matchers
}

func (r *CoreRuntime) closeStaleRoutingConnections(ctx context.Context, prevProfile string, prevSources []string, prevTags map[string]bool, nextProfile string, nextSources []string, nextTags map[string]bool) {
	removedFixedTags := map[string]bool{}
	for tag := range prevTags {
		if !nextTags[tag] {
			removedFixedTags[tag] = true
		}
	}
	prevKeys, _ := trackedRoutingRuleEntries(prevProfile, prevSources)
	nextKeys, nextEntries := trackedRoutingRuleEntries(nextProfile, nextSources)
	var removedRules []routingRuleKey
	for key := range prevKeys {
		if key.action == "reject" || removedFixedTags[key.action] || nextKeys[key] {
			continue
		}
		removedRules = append(removedRules, key)
	}
	var addedRules []routingRuleEntry
	for _, entry := range nextEntries {
		if !prevKeys[entry.key] {
			addedRules = append(addedRules, entry)
		}
	}
	if len(removedFixedTags) == 0 && len(removedRules) == 0 && len(addedRules) == 0 {
		return
	}
	addedMatchers := r.compileAddedRuleMatchers(nextProfile, addedRules)
	defer func() {
		for _, m := range addedMatchers {
			_ = m.rule.Close()
		}
	}()
	active, err := r.activeNativeConnections(ctx)
	if err != nil || len(active) == 0 {
		return
	}
	for _, conn := range active {
		closeConn := false
		for tag := range removedFixedTags {
			if fixedConnectionUses(conn, tag) {
				closeConn = true
				break
			}
		}
		if !closeConn && conn.Rule != "" && len(removedRules) > 0 {
			identity := canonicalRuleIdentity(conn.Rule)
			for _, key := range removedRules {
				if key.identity == identity && connectionMatchesAction(conn, key.action) {
					closeConn = true
					break
				}
			}
		}
		if !closeConn && len(addedMatchers) > 0 {
			meta := connectionMetadata(conn)
			for _, m := range addedMatchers {
				if !connectionMatchesAction(conn, m.action) && m.rule.Match(&meta) {
					closeConn = true
					break
				}
			}
		}
		if closeConn {
			_, _ = r.current().CloseConnection(ctx, &daemon.CloseConnectionRequest{Id: conn.Id})
		}
	}
}

// replaceRouting commits effective tables; the original user intent remains in
// fixed.baseProfile so fault and recovery never rewrite saved routing rules.
func (r *CoreRuntime) replaceRouting(ctx context.Context, profile string) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if r.Status() != "STARTED" || r.routingProfile == "" {
		return errors.New("routing_runtime_unavailable")
	}
	if !sameRoutingStructure(r.routingProfile, profile) {
		return errors.New("routing_restart_required")
	}
	var opts option.Options
	if opts.UnmarshalJSONContext(r.ctx, []byte(profile)) != nil || opts.Route == nil {
		return ErrConfig
	}
	router, ok := r.current().Instance().Box().Router().(interface {
		ReplaceNamedRules([]option.Rule, []string) error
	})
	if !ok {
		return errors.New("routing_update_unavailable")
	}
	dnsRouter, ok := r.current().Instance().Box().DNSRouter().(interface{ ReplaceRules([]option.DNSRule) error })
	if !ok {
		return errors.New("routing_update_unavailable")
	}
	var old option.Options
	if old.UnmarshalJSONContext(r.ctx, []byte(r.routingProfile)) != nil {
		return ErrConfig
	}
	if opts.DNS == nil {
		opts.DNS = &option.DNSOptions{}
	}
	if old.DNS == nil {
		old.DNS = &option.DNSOptions{}
	}
	if err := dnsRouter.ReplaceRules(opts.DNS.Rules); err != nil {
		return ErrConfig
	}
	if err := router.ReplaceNamedRules(opts.Route.Rules, paxobs.RuleNames(r.ctx)); err != nil {
		if restore := dnsRouter.ReplaceRules(old.DNS.Rules); restore != nil {
			return errors.New("routing_recovery_required")
		}
		return ErrConfig
	}
	r.routingProfile = profile
	r.cancelCurrentPath(true)
	return nil
}
func sameRoutingStructure(a, b string) bool {
	strip := func(raw string) map[string]any {
		var doc map[string]any
		if json.Unmarshal([]byte(raw), &doc) != nil {
			return nil
		}
		route, ok := doc["route"].(map[string]any)
		if !ok {
			return nil
		}
		delete(route, "rules")
		if dns, ok := doc["dns"].(map[string]any); ok {
			delete(dns, "rules")
		}
		return doc
	}
	old, next := strip(a), strip(b)
	return old != nil && next != nil && reflect.DeepEqual(old, next)
}

// SetRoutingSources freezes bounded product labels for the next table construction.
func (r *CoreRuntime) SetRoutingSources(sources []string) { paxobs.SetRuleNames(r.ctx, sources) }
