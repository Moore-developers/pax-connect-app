package measurement

import (
	"fmt"
	"slices"
	"strings"
)

const PurityScoreModel = "pax.purity.v1"

// Public, transparent list of 30 high-share VPS / cloud hosting ASNs (see docs/specs/network-diagnostics-scoring.md).
var publicVPSASNs = map[string]string{
	"AS25820":  "IT7 Networks",
	"AS36352":  "ColoCrossing",
	"AS20473":  "Vultr",
	"AS14061":  "DigitalOcean",
	"AS63949":  "Akamai / Linode",
	"AS24940":  "Hetzner",
	"AS16276":  "OVH",
	"AS51167":  "Contabo",
	"AS12876":  "Scaleway",
	"AS202425": "RackNerd / IP Volume",
	"AS197540": "Netcup",
	"AS212238": "Datacamp / CDN77",
	"AS60068":  "CDN77",
	"AS9009":   "M247",
	"AS396982": "Google Cloud",
	"AS15169":  "Google LLC",
	"AS16509":  "Amazon AWS",
	"AS14618":  "Amazon AWS",
	"AS8075":   "Microsoft Azure",
	"AS31898":  "Oracle Cloud",
	"AS45102":  "Alibaba Cloud",
	"AS132203": "Tencent Cloud",
	"AS136907": "Huawei Cloud",
	"AS53667":  "FranTech / BuyVM",
	"AS62563":  "GTHost",
	"AS32244":  "Liquid Web",
	"AS174":    "Cogent",
	"AS49505":  "Selectel",
	"AS206092": "Hostinger",
	"AS46606":  "Unified Layer",
}

// PublicVPSOrg returns the transparent label if an ASN is in the high-share public VPS catalog.
func PublicVPSOrg(asn string) (string, bool) {
	norm := normalizeScoreASN(asn)
	if norm == "" {
		return "", false
	}
	org, ok := publicVPSASNs[norm]
	return org, ok
}

type purityRuleHit struct {
	id, label, source string
	delta, cap        int
	strong            bool
}

// EvaluatePurity computes a deterministic, white-box 0–100 IP purity score with hard caps
// and appends structured `score_bill` facts. Insufficient sources never masquerade as 100.
func EvaluatePurity(report *NetworkDiagnosticReport) {
	if report == nil {
		return
	}
	// Strip prior score_bill / ip_origin facts so re-evaluation is idempotent.
	kept := report.Facts[:0]
	for _, f := range report.Facts {
		if f.Group == "score_bill" || (f.Group == "registration" && f.Label == "原生/广播") {
			continue
		}
		kept = append(kept, f)
	}
	report.Facts = kept

	// Compute native vs broadcast registration fact when RIR country and geo country exist.
	rirCountry := registrationCountry(report.Facts)
	geoCountries, consensusCountry := observedGeoCountries(report)
	if rirCountry != "" && consensusCountry != "" {
		if rirCountry == consensusCountry {
			report.Facts = append(report.Facts, NetworkDiagnosticFact{
				Group: "registration", Label: "原生/广播",
				Value: "native|" + rirCountry, Source: "RIPEstat", State: "clear", ProviderID: "ripestat-rir",
			})
		} else {
			report.Facts = append(report.Facts, NetworkDiagnosticFact{
				Group: "registration", Label: "原生/广播",
				Value: "broadcast|" + rirCountry + ">" + consensusCountry, Source: "RIPEstat", State: "hit", ProviderID: "ripestat-rir",
			})
		}
	}

	var hits []purityRuleHit
	if srcs := hitSourcesFor(report.Facts, "Tor"); len(srcs) > 0 {
		hits = append(hits, purityRuleHit{id: "tor_exit", label: "Tor 匿名出口", source: joinSources(srcs), delta: -55, cap: 25, strong: true})
	}
	if srcs := hitSourcesFor(report.Facts, "代理", "VPN"); len(srcs) >= 2 {
		hits = append(hits, purityRuleHit{id: "commercial_vpn_multi", label: "商业 VPN / 公开代理出口", source: joinSources(srcs), delta: -28, cap: 45, strong: true})
	} else if len(srcs) == 1 {
		hits = append(hits, purityRuleHit{id: "commercial_vpn_single", label: "单源 VPN / 代理标记", source: joinSources(srcs), delta: -16, cap: 64, strong: true})
	}
	if srcs := hitSourcesFor(report.Facts, "滥用标记", "恶意扫描", "威胁情报名单"); len(srcs) > 0 {
		hits = append(hits, purityRuleHit{id: "abuse_record", label: "滥用 / 高风控记录", source: joinSources(srcs), delta: -12, cap: 55, strong: true})
	}
	if srcs := hitSourcesFor(report.Facts, "已知漏洞"); len(srcs) > 0 {
		hits = append(hits, purityRuleHit{id: "known_vulns", label: "公开已知漏洞记录", source: joinSources(srcs), delta: -8, cap: 60, strong: true})
	}
	dcSrcs := hitSourcesFor(report.Facts, "机房 IP")
	if report.IPType == "hosting" || len(dcSrcs) > 0 {
		src := joinSources(dcSrcs)
		if src == "" {
			src = "直查归属"
		}
		hits = append(hits, purityRuleHit{id: "datacenter_range", label: "数据中心机房 IP（非家宽）", source: src, delta: -15})
	}
	if asn, org, ok := matchedPublicVPS(report.Sources); ok {
		hits = append(hits, purityRuleHit{id: "public_vps_asn", label: fmt.Sprintf("高频公共 VPS 网段（%s）", org), source: asn, delta: -8, cap: 78})
	}
	if len(geoCountries) >= 2 {
		hits = append(hits, purityRuleHit{id: "geo_disagreement", label: "多家位置库国家说法不一", source: strings.Join(geoCountries, " / "), delta: -6})
	}
	if rirCountry != "" && consensusCountry != "" && rirCountry != consensusCountry {
		hits = append(hits, purityRuleHit{id: "broadcast_ip", label: fmt.Sprintf("IP 登记地与实际位置跨区（%s → %s）", rirCountry, consensusCountry), source: "RIPEstat + 多库定位", delta: -5})
	}

	validSources := countIndependentEvidenceSources(report)
	hasStrong := slices.ContainsFunc(hits, func(h purityRuleHit) bool { return h.strong })
	report.ScoreModel = PurityScoreModel
	if validSources < 2 && !hasStrong {
		report.Score = nil
		report.ScoreCeiling = 0
		report.Facts = append(report.Facts, NetworkDiagnosticFact{
			Group: "score_bill", Label: "insufficient_sources",
			Value: fmt.Sprintf("sources=%d", validSources), Source: "防误导规则", State: "unknown",
		})
		return
	}

	totalDelta := 0
	ceiling := 100
	for _, h := range hits {
		totalDelta += h.delta
		if h.cap > 0 && h.cap < ceiling {
			ceiling = h.cap
		}
		val := fmt.Sprintf("%d", h.delta)
		if h.cap > 0 {
			val = fmt.Sprintf("%d|cap=%d", h.delta, h.cap)
		}
		report.Facts = append(report.Facts, NetworkDiagnosticFact{
			Group: "score_bill", Label: h.id + "|" + h.label,
			Value: val, Source: h.source, State: "hit",
		})
	}
	raw := 100 + totalDelta
	if raw < 0 {
		raw = 0
	}
	final := min(raw, ceiling)
	report.Score = &final
	report.ScoreCeiling = ceiling
}

func normalizeScoreASN(asn string) string {
	s := strings.ToUpper(strings.TrimSpace(asn))
	if s == "" {
		return ""
	}
	if first, _, ok := strings.Cut(s, " "); ok {
		s = first
	}
	if first, _, ok := strings.Cut(s, "/"); ok {
		s = strings.TrimSpace(first)
	}
	if !strings.HasPrefix(s, "AS") {
		s = "AS" + s
	}
	return s
}

func matchedPublicVPS(sources []NetworkDiagnosticSource) (string, string, bool) {
	for _, s := range sources {
		if org, ok := PublicVPSOrg(s.ASN); ok {
			return normalizeScoreASN(s.ASN), org, true
		}
	}
	return "", "", false
}

func registrationCountry(facts []NetworkDiagnosticFact) string {
	for _, f := range facts {
		if f.Group == "registration" && f.Label == "登记国家" && len(f.Value) == 2 {
			return strings.ToUpper(f.Value)
		}
	}
	return ""
}

func observedGeoCountries(report *NetworkDiagnosticReport) ([]string, string) {
	counts := map[string]int{}
	for _, s := range report.Sources {
		if s.ProviderID == "ripestat" || s.ProviderID == "ripestat-rir" || strings.HasPrefix(s.Name, "RIPEstat") {
			continue
		}
		cc := countryCode(s.Country)
		if cc != "" {
			counts[cc]++
		}
	}
	if len(counts) == 0 {
		if cc := countryCode(report.Country); cc != "" {
			return []string{cc}, cc
		}
		return nil, ""
	}
	keys := make([]string, 0, len(counts))
	bestCC, bestN := "", 0
	for cc, n := range counts {
		keys = append(keys, cc)
		if n > bestN || (n == bestN && cc < bestCC) {
			bestCC, bestN = cc, n
		}
	}
	slices.Sort(keys)
	return keys, bestCC
}

func hitSourcesFor(facts []NetworkDiagnosticFact, labels ...string) []string {
	seen := map[string]bool{}
	var out []string
	for _, f := range facts {
		if (f.Group != "risk" && f.Group != "source_risk") || f.State != "hit" {
			continue
		}
		if !slices.Contains(labels, f.Label) {
			continue
		}
		src := strings.TrimSpace(f.ProviderID)
		if src == "" {
			src = strings.TrimSpace(f.Source)
		}
		if src == "" {
			src = "直查"
		}
		if !seen[src] {
			seen[src] = true
			out = append(out, src)
		}
	}
	slices.Sort(out)
	return out
}

func joinSources(srcs []string) string {
	return strings.Join(srcs, " · ")
}

func countIndependentEvidenceSources(report *NetworkDiagnosticReport) int {
	seen := map[string]bool{}
	for _, p := range report.Providers {
		if p.ID == "internetdb" || p.ID == "ripestat" || p.ID == "ripestat-rir" {
			continue
		}
		if p.State == "observed" || p.State == "partial" {
			seen[p.ID] = true
		}
	}
	if len(seen) > 0 {
		return len(seen)
	}
	for _, s := range report.Sources {
		if s.ProviderID == "ripestat" || s.ProviderID == "ripestat-rir" || strings.HasPrefix(s.Name, "RIPEstat") {
			continue
		}
		key := s.ProviderID
		if key == "" {
			key = s.Name
		}
		if key != "" {
			seen[key] = true
		}
	}
	return len(seen)
}
