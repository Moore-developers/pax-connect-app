package siteicon

import (
	"golang.org/x/net/publicsuffix"
	"strings"
	"sync"
)

// brandSuffixAliases maps known CDN / static-asset / telemetry / DNS infrastructure suffixes
// to their canonical origin apex domain. Checked BEFORE publicsuffix so private suffixes
// like googleapis.com or .apple are cleanly canonicalized.
var brandSuffixAliases = []struct {
	suffix string
	target string
}{
	// Exact/sub-brand overrides first (longest match priority)
	{"weixin.qq.com", "weixin.qq.com"},
	{"weixinbridge.com", "weixin.qq.com"},
	{"wx.qlogo.cn", "weixin.qq.com"},
	{"icloud-content.com", "icloud.com"},
	{"icloud.com.cn", "icloud.com"},
	{"icloud.com", "icloud.com"},
	// Tencent / QQ ecosystem
	{"gtimg.com", "qq.com"},
	{"gtimg.cn", "qq.com"},
	{"qpic.cn", "qq.com"},
	{"qlogo.cn", "qq.com"},
	{"smtcdns.com", "qq.com"},
	{"qq.com.cn", "qq.com"},
	{"qq.com", "qq.com"},
	// Microsoft / Visual Studio ecosystem
	{"vscode-cdn.net", "visualstudio.com"},
	{"vsassets.io", "visualstudio.com"},
	{"exp-tas.com", "visualstudio.com"},
	{"visualstudio.com", "visualstudio.com"},
	// Google ecosystem
	{"googleusercontent.com", "google.com"},
	{"googlevideo.com", "google.com"},
	{"googleapis.com", "google.com"},
	{"gstatic.com", "google.com"},
	{"gstatic.cn", "google.com"},
	{"ggpht.com", "google.com"},
	{"gvt1.com", "google.com"},
	{"gvt2.com", "google.com"},
	{"1e100.net", "google.com"},
	{"doubleclick.net", "google.com"},
	{"googletagmanager.com", "google.com"},
	{"google-analytics.com", "google.com"},
	{"googleadservices.com", "google.com"},
	{"googlesyndication.com", "google.com"},
	{"googlezip.net", "google.com"},
	{"run.app", "google.com"},
	{"google.cn", "google.com"},
	{"google.ru", "google.com"},
	// GitHub ecosystem
	{"githubusercontent.com", "github.com"},
	{"githubassets.com", "github.com"},
	{"githubcopilot.com", "github.com"},
	{"github.io", "github.com"},
	// Apple ecosystem
	{"apple-cloudkit.com", "apple.com"},
	{"apple-dns.net", "apple.com"},
	{"cdn-apple.com", "apple.com"},
	{"mzstatic.com", "apple.com"},
	{"aaplimg.com", "apple.com"},
	{"apple.com", "apple.com"},
	// OpenAI ecosystem
	{"oaiusercontent.com", "openai.com"},
	{"oaistatic.com", "openai.com"},
	{"chatgpt.com", "openai.com"},
	// Cloudflare ecosystem
	{"cloudflare-ech.com", "cloudflare.com"},
	{"cloudflare-dns.com", "cloudflare.com"},
	{"cloudflareinsights.com", "cloudflare.com"},
	{"cloudflareclient.com", "cloudflare.com"},
	{"pages.dev", "cloudflare.com"},
	{"workers.dev", "cloudflare.com"},
	// ByteDance / Doubao ecosystem
	{"zijieapi.com", "doubao.com"},
	{"byteimg.com", "doubao.com"},
	{"ibytedtos.com", "doubao.com"},
	// X / Twitter, Sogou, Neo & Stripe
	{"twimg.com", "x.com"},
	{"twitter.com", "x.com"},
	{"sogoucdn.com", "sogou.com"},
	{"in-neo.cn", "in-neo.com"},
	{"stripe.network", "stripe.com"},
}

// multiTenantSuffixes preserve one tenant label (e.g. foo.vercel.app) so distinct independent sites
// hosted on the same platform are not collapsed into one shared icon.
var multiTenantSuffixes = []string{
	"vercel.app",
	"netlify.app",
	"myshopify.com",
	"substack.com",
}

var (
	dynamicAliasMu sync.RWMutex
	dynamicAliases = map[string]string{}
)

// RecordRedirectAlias learns that a static CDN apex belongs to originApex within the current
// privacy generation.
func RecordRedirectAlias(cdnHost, originApex string) {
	c, err1 := Host(cdnHost)
	o, err2 := Host(originApex)
	if err1 != nil || err2 != nil || c == o {
		return
	}
	cdnApex, err := publicsuffix.EffectiveTLDPlusOne(c)
	if err != nil || cdnApex == "" || cdnApex == o {
		return
	}
	dynamicAliasMu.Lock()
	if len(dynamicAliases) < 512 {
		dynamicAliases[cdnApex] = o
	}
	dynamicAliasMu.Unlock()
}

// ResetDynamicAliases clears learned redirect aliases on privacy generation invalidation.
func ResetDynamicAliases() {
	dynamicAliasMu.Lock()
	dynamicAliases = map[string]string{}
	dynamicAliasMu.Unlock()
}

// CanonicalHost collapses subdomains and known CDN/infrastructure hosts into their
// single canonical apex domain using the 4-layer pipeline:
//
//	Layer 0: validate public DNS host
//	Layer 1: brand family suffix match (precedes publicsuffix to handle private suffixes)
//	Layer 2: multi-tenant preservation + ICANN eTLD+1 apex extraction
//	Layer 3: learned redirect CDN alias lookup
func CanonicalHost(raw string) (string, error) {
	host, err := Host(raw)
	if err != nil {
		return "", err
	}
	// Layer 1: brand family suffix match (handles *.googleapis.com, *.apple, etc.)
	for _, rule := range brandSuffixAliases {
		if host == rule.suffix || strings.HasSuffix(host, "."+rule.suffix) {
			return rule.target, nil
		}
	}
	if strings.HasSuffix(host, ".apple") {
		return "apple.com", nil
	}

	// Layer 2: preserve distinct tenants on multi-tenant hosting platforms
	for _, mt := range multiTenantSuffixes {
		if strings.HasSuffix(host, "."+mt) {
			prefix := strings.TrimSuffix(host, "."+mt)
			if i := strings.LastIndexByte(prefix, '.'); i >= 0 {
				return prefix[i+1:] + "." + mt, nil
			}
			return host, nil
		}
	}

	apex, err := publicsuffix.EffectiveTLDPlusOne(host)
	if err != nil || apex == "" {
		apex = host
	}

	// Layer 3: dynamic redirect-learned CDN attribution
	dynamicAliasMu.RLock()
	if mapped, ok := dynamicAliases[apex]; ok {
		dynamicAliasMu.RUnlock()
		return mapped, nil
	}
	dynamicAliasMu.RUnlock()

	return apex, nil
}
