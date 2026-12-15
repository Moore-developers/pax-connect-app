package subfetch

import (
	"context"
	"errors"
	"golang.org/x/net/publicsuffix"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

// ErrNoIcon marks a deterministic origin miss (e.g. 404 or non-image) that may be negative-cached.
var ErrNoIcon = errors.New("icon_not_found")

var linkTagRe = regexp.MustCompile(`(?is)<link\b[^>]*>`)
var attrRe = regexp.MustCompile(`(?is)\b(rel|href)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>` + "`" + `]+))`)

// FetchIcon retrieves an anonymous HTTPS favicon for host using a 3-stage probe:
//  1. https://<host>/favicon.ico (allowing same-site eTLD+1 HTTPS redirects)
//  2. apex / www.<eTLD+1>/favicon.ico fallback for subdomains & bare domains
//  3. <head> <link rel="...icon..."> discovery on the apex homepage (first 32 KB only)
//
// No system proxy, cookies, Referer or credentials are ever sent.
func (f *Fetcher) FetchIcon(ctx context.Context, host string) ([]byte, error) {
	if f.options.LoopbackProxy == "" {
		if transport, ok := f.client.Transport.(interface{ CloseIdleConnections() }); ok {
			defer transport.CloseIdleConnections()
		}
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	// Stage 1: direct /favicon.ico on requested host (HTTPS redirects to static CDNs permitted).
	body, err := f.fetchIconURL(ctx, &url.URL{Scheme: "https", Host: host, Path: "/favicon.ico"}, host, false)
	if err == nil {
		return body, nil
	}
	// Preserve hard safety/size errors and transport/timeout failures immediately without
	// multiplying probes across apex, www, and homepage HTML.
	if errors.Is(err, ErrFailed) || errors.Is(err, ErrTooLarge) || errors.Is(err, ErrInvalidURL) || errors.Is(err, ErrRedirects) || errors.Is(err, ErrTarget) || errors.Is(err, ErrDNSPoisoned) {
		return nil, err
	}
	lastErr := err

	// Stage 2: apex and www.<eTLD+1> /favicon.ico fallback.
	apex := registeredDomain(host)
	candidates := make([]string, 0, 2)
	if apex != "" && apex != host {
		candidates = append(candidates, apex)
	}
	if apex != "" && host != "www."+apex {
		candidates = append(candidates, "www."+apex)
	}
	for _, cand := range candidates {
		if ctx.Err() != nil {
			return nil, ErrFailed
		}
		b, e := f.fetchIconURL(ctx, &url.URL{Scheme: "https", Host: cand, Path: "/favicon.ico"}, cand, false)
		if e == nil {
			return b, nil
		}
		if errors.Is(e, ErrTooLarge) {
			return nil, e
		}
		lastErr = e
	}

	// Stage 3: lightweight <head> <link rel="icon"> discovery on apex (first 32 KB).
	if ctx.Err() == nil && apex != "" {
		if iconURL, ok := f.discoverHeadIcon(ctx, apex); ok {
			b, e := f.fetchIconURL(ctx, iconURL, iconURL.Host, false)
			if e == nil {
				return b, nil
			}
			if errors.Is(e, ErrTooLarge) {
				return nil, e
			}
		}
	}

	return nil, lastErr
}

func (f *Fetcher) fetchIconURL(ctx context.Context, target *url.URL, originHost string, sameSiteOnly bool) ([]byte, error) {
	if err := f.checkURL(ctx, target); err != nil {
		return nil, err
	}
	client := *f.client
	client.Timeout = 4 * time.Second
	client.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if len(via) > 4 || req.URL.Scheme != "https" || req.URL.User != nil {
			return ErrRedirects
		}
		if sameSiteOnly && !sameSite(originHost, req.URL.Host) {
			return ErrRedirects
		}
		req.Header.Del("Referer")
		req.Header.Del("Cookie")
		req.Header.Del("Authorization")
		return f.checkURL(ctx, req.URL)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target.String(), nil)
	if err != nil {
		return nil, ErrInvalidURL
	}
	req.Header.Set("User-Agent", UserAgent)
	req.Header.Set("Accept", "image/png,image/x-icon,image/jpeg,image/webp,*/*;q=0.1")
	response, err := client.Do(req)
	if err != nil {
		var urlErr *url.Error
		if errors.As(err, &urlErr) && errors.Is(urlErr.Err, ErrRedirects) {
			return nil, ErrRedirects
		}
		return nil, ErrFailed
	}
	defer func() { _ = response.Body.Close() }()
	if response.StatusCode != http.StatusOK {
		if response.StatusCode == http.StatusNotFound || response.StatusCode == http.StatusGone {
			return nil, ErrNoIcon
		}
		return nil, ErrHTTP
	}
	content := strings.ToLower(response.Header.Get("Content-Type"))
	if strings.Contains(content, "svg") || strings.Contains(content, "text/html") || strings.Contains(content, "text/plain") {
		return nil, ErrNoIcon
	}
	raw, err := io.ReadAll(io.LimitReader(response.Body, (1<<20)+1))
	if err != nil {
		return nil, ErrFailed
	}
	if len(raw) > 1<<20 {
		return nil, ErrTooLarge
	}
	if len(raw) == 0 {
		return nil, ErrNoIcon
	}
	return raw, nil
}

func (f *Fetcher) discoverHeadIcon(ctx context.Context, apex string) (*url.URL, bool) {
	home := &url.URL{Scheme: "https", Host: apex, Path: "/"}
	if err := f.checkURL(ctx, home); err != nil {
		return nil, false
	}
	client := *f.client
	client.Timeout = 3 * time.Second
	client.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if len(via) > 3 || req.URL.Scheme != "https" || req.URL.User != nil || !sameSite(apex, req.URL.Host) {
			return ErrRedirects
		}
		req.Header.Del("Referer")
		req.Header.Del("Cookie")
		req.Header.Del("Authorization")
		return f.checkURL(ctx, req.URL)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, home.String(), nil)
	if err != nil {
		return nil, false
	}
	req.Header.Set("User-Agent", UserAgent)
	req.Header.Set("Accept", "text/html")
	resp, err := client.Do(req)
	if err != nil {
		return nil, false
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return nil, false
	}
	headBytes, err := io.ReadAll(io.LimitReader(resp.Body, 32<<10))
	if err != nil || len(headBytes) == 0 {
		return nil, false
	}
	href := extractBestIconHref(string(headBytes))
	if href == "" {
		return nil, false
	}
	resolved, err := resp.Request.URL.Parse(href)
	if err != nil || resolved.Scheme != "https" || resolved.Host == "" || resolved.User != nil {
		return nil, false
	}
	return resolved, true
}

func extractBestIconHref(html string) string {
	var best string
	bestScore := 0
	for _, tag := range linkTagRe.FindAllString(html, 64) {
		var rel, href string
		for _, m := range attrRe.FindAllStringSubmatch(tag, -1) {
			name := strings.ToLower(m[1])
			val := m[2]
			if val == "" {
				val = m[3]
			}
			if val == "" {
				val = m[4]
			}
			if name == "rel" {
				rel = strings.ToLower(val)
			} else if name == "href" {
				href = strings.TrimSpace(val)
			}
		}
		if href == "" || strings.HasPrefix(href, "data:") {
			continue
		}
		lowerHref := strings.ToLower(href)
		if strings.HasSuffix(lowerHref, ".svg") || strings.Contains(lowerHref, ".svg?") {
			continue
		}
		score := 0
		switch {
		case strings.Contains(rel, "apple-touch-icon"):
			score = 3
		case strings.Contains(rel, "shortcut icon") || rel == "icon" || strings.Contains(rel, " icon"):
			score = 2
		}
		if score > bestScore {
			bestScore = score
			best = href
		}
	}
	return best
}

func registeredDomain(host string) string {
	h := strings.ToLower(strings.TrimSuffix(host, "."))
	if i := strings.IndexByte(h, ':'); i >= 0 {
		h = h[:i]
	}
	etld, err := publicsuffix.EffectiveTLDPlusOne(h)
	if err != nil || etld == "" {
		return h
	}
	return etld
}

func sameSite(a, b string) bool {
	ha := strings.ToLower(strings.TrimSuffix(a, "."))
	hb := strings.ToLower(strings.TrimSuffix(b, "."))
	if i := strings.IndexByte(ha, ':'); i >= 0 {
		ha = ha[:i]
	}
	if i := strings.IndexByte(hb, ':'); i >= 0 {
		hb = hb[:i]
	}
	if ha == hb {
		return true
	}
	ea, errA := publicsuffix.EffectiveTLDPlusOne(ha)
	eb, errB := publicsuffix.EffectiveTLDPlusOne(hb)
	return errA == nil && errB == nil && ea != "" && ea == eb
}
