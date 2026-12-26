package measurement

import (
	"net/netip"
	"slices"
	"testing"
)

func TestEvaluatePurityVPSScoreWithCapAndBroadcast(t *testing.T) {
	t.Parallel()
	report := NetworkDiagnosticReport{
		IPType:  "hosting",
		Country: "US",
		Providers: []NetworkDiagnosticProvider{
			{ID: "ipquery", State: "observed"},
			{ID: "ipwho.is", State: "observed"},
		},
		Sources: []NetworkDiagnosticSource{
			{Name: "ipquery", Country: "US", ASN: "AS25820", Org: "IT7 Networks", ProviderID: "ipquery"},
			{Name: "ipwho.is", Country: "US", ASN: "AS25820", Org: "IT7 Networks", ProviderID: "ipwho.is"},
		},
		Facts: []NetworkDiagnosticFact{
			{Group: "risk", Label: "机房 IP", State: "hit", ProviderID: "ipquery"},
			{Group: "registration", Label: "登记国家", Value: "CA", State: "information", ProviderID: "ripestat-rir"},
		},
	}
	EvaluatePurity(&report)
	if report.Score == nil || *report.Score != 72 {
		t.Fatalf("expected 72 (100-15-8-5), got %v", report.Score)
	}
	if report.ScoreCeiling != 78 || report.ScoreModel != PurityScoreModel {
		t.Fatalf("ceiling=%d model=%s", report.ScoreCeiling, report.ScoreModel)
	}
	if !slices.ContainsFunc(report.Facts, func(f NetworkDiagnosticFact) bool {
		return f.Group == "registration" && f.Value == "broadcast|CA>US"
	}) {
		t.Fatalf("missing broadcast registration fact: %+v", report.Facts)
	}
}

func TestEvaluatePurityNativeResidentialClean(t *testing.T) {
	t.Parallel()
	report := NetworkDiagnosticReport{
		IPType:  "isp",
		Country: "JP",
		Providers: []NetworkDiagnosticProvider{
			{ID: "ipquery", State: "observed"},
			{ID: "ipwho.is", State: "observed"},
		},
		Sources: []NetworkDiagnosticSource{
			{Name: "ipquery", Country: "JP", ASN: "AS17676", Org: "SoftBank BB", ProviderID: "ipquery"},
			{Name: "ipwho.is", Country: "JP", ASN: "AS17676", Org: "SoftBank BB", ProviderID: "ipwho.is"},
		},
		Facts: []NetworkDiagnosticFact{
			{Group: "registration", Label: "登记国家", Value: "JP", State: "information", ProviderID: "ripestat-rir"},
		},
	}
	EvaluatePurity(&report)
	if report.Score == nil || *report.Score != 100 || report.ScoreCeiling != 100 {
		t.Fatalf("expected clean native residential 100, got score=%v cap=%d", report.Score, report.ScoreCeiling)
	}
	if !slices.ContainsFunc(report.Facts, func(f NetworkDiagnosticFact) bool {
		return f.Group == "registration" && f.Value == "native|JP"
	}) {
		t.Fatalf("missing native registration fact: %+v", report.Facts)
	}
}

func TestEvaluatePurityHardCapOnVPNAndAbuse(t *testing.T) {
	t.Parallel()
	report := NetworkDiagnosticReport{
		IPType:  "hosting",
		Country: "SG",
		Providers: []NetworkDiagnosticProvider{
			{ID: "ipquery", State: "observed"},
			{ID: "proxycheck.io", State: "observed"},
		},
		Sources: []NetworkDiagnosticSource{
			{Name: "ipquery", Country: "SG", ASN: "AS139341", ProviderID: "ipquery"},
			{Name: "proxycheck.io", Country: "US", ASN: "AS139341", ProviderID: "proxycheck.io"},
		},
		Facts: []NetworkDiagnosticFact{
			{Group: "risk", Label: "VPN", State: "hit", ProviderID: "ipquery"},
			{Group: "source_risk", Label: "VPN", State: "hit", ProviderID: "proxycheck.io"},
			{Group: "risk", Label: "滥用标记", State: "hit", ProviderID: "ipapi.is"},
		},
	}
	EvaluatePurity(&report)
	// 100 - 28 (multi VPN, cap 45) - 12 (abuse, cap 55) - 15 (dc) - 6 (geo split) = 39 <= 45
	if report.Score == nil || *report.Score != 39 || report.ScoreCeiling != 45 {
		t.Fatalf("expected 39 capped at 45, got score=%v cap=%d", report.Score, report.ScoreCeiling)
	}
}

func TestEvaluatePurityInsufficientSourcesReturnsNil(t *testing.T) {
	t.Parallel()
	report := NetworkDiagnosticReport{
		Country:   "US",
		Providers: []NetworkDiagnosticProvider{{ID: "ipquery", State: "observed"}},
		Sources:   []NetworkDiagnosticSource{{Name: "ipquery", Country: "US", ProviderID: "ipquery"}},
	}
	EvaluatePurity(&report)
	if report.Score != nil {
		t.Fatalf("insufficient sources must not fabricate score, got %d", *report.Score)
	}
}

func TestParseRIPEstatRIR(t *testing.T) {
	t.Parallel()
	body := []byte(`{"status":"ok","data":{"located_resources":[{"resource":"45.78.96.0/19","location":"CA"}]}}`)
	rep := parseIntelligence("ripestat-rir", body, netip.MustParseAddr("45.78.102.16"))
	if rep.ProviderError != "" || len(rep.Facts) != 1 || rep.Facts[0].Value != "CA" {
		t.Fatalf("unexpected RIPEstat RIR parse: %+v", rep)
	}
}
