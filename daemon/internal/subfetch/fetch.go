// Package subfetch 负责一次有界的 HTTPS 订阅取数。
//
// 负责什么：按产品策略校验目标、限制跳转与大小、在总 deadline 内返回响应正文；
// 下载失败一律返回产品错误码，不回显 URL、凭据或响应正文。
// 不负责什么：不解码、不解析分享链接（由 importers 负责），不写 catalog，不接触内核。
// 谁依赖它：controller 通过 SubscriptionFetcher 边界注入；测试用替身替换。
package subfetch

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"time"
)

const (
	// UserAgent identifies Pax Connect while advertising modern full-protocol capability
	// (Clash.Meta / Mihomo / sing-box) so subscription panels emit Reality, Hysteria2, TUIC, and AnyTLS nodes.
	UserAgent = "Pax-Connect/0.1 (Clash.Meta; Mihomo/1.19; sing-box/1.14)"
	// FallbackUserAgent requests universal Base64 share-link output when a panel rejects structured UAs.
	FallbackUserAgent = "v2rayN/7.0 (Pax-Connect/0.1)"
	// SingboxUserAgent is preferred when a subscription URL explicitly carries flag=sing-box.
	SingboxUserAgent = "sing-box/1.14 (Pax-Connect/0.1)"
	// Deadline 是一次订阅下载的总上限，含 DNS、跳转与正文读取。
	Deadline     = 25 * time.Second
	maxRedirects = 3
	maxBodyBytes = 2 * 1024 * 1024
)

// 产品错误码：UI 用 code 渲染文案，不拼接触底错误。
var (
	ErrDNS         = errors.New("fetch_dns_failed")
	ErrDNSPoisoned = errors.New("fetch_dns_poisoned")
	ErrTLS         = errors.New("fetch_tls_failed")
	ErrTimeout     = errors.New("fetch_timeout")
	ErrForbidden   = errors.New("fetch_forbidden")
	ErrHTTP        = errors.New("fetch_http_failed")
	ErrConnection  = errors.New("fetch_connection_failed")
	ErrScheme      = errors.New("fetch_scheme_unsupported")
	ErrTarget      = errors.New("fetch_target_disallowed")
	ErrRedirects   = errors.New("fetch_redirect_limit")
	ErrTooLarge    = errors.New("fetch_too_large")
	ErrFailed      = errors.New("fetch_failed")
	ErrCancelled   = errors.New("operation_cancelled")
	ErrInvalidURL  = errors.New("fetch_url_invalid")
)

// Options allows substitutes in tests; the production constructor uses the system resolver.
type Options struct {
	Lookup    func(context.Context, string) ([]netip.Addr, error)
	Transport http.RoundTripper
	// DialContext receives only validated destinations. It can be
	// bound to an isolated proxy route without importing that route's types.
	DialContext func(context.Context, string, string) (net.Conn, error)
	// LoopbackProxy optionally routes icon fetches through the running pax-core loopback
	// mixed-port (e.g. "http://127.0.0.1:17890") so active routes & split rules are honored
	// without spawning a temporary sing-box kernel per request.
	LoopbackProxy string
	// SystemProxy optionally supplies an external HTTP/HTTPS/SOCKS5 proxy URL for
	// subscription downloads. When non-nil, HTTPS domain requests are tried via the
	// proxy with strict URL/redirect host guards, falling back once to direct fetching
	// if the proxy connection itself fails.
	SystemProxy func(*http.Request) (*url.URL, error)
	rootCAs     *x509.CertPool
}

// Fetcher downloads one subscription body under the bounded product policy.
type Fetcher struct {
	lookup  func(context.Context, string) ([]netip.Addr, error)
	client  *http.Client
	options Options
}

func New() *Fetcher { return NewWithOptions(Options{}) }

func NewWithOptions(options Options) *Fetcher {
	f := &Fetcher{lookup: options.Lookup, options: options}
	if f.lookup == nil {
		f.lookup = func(ctx context.Context, host string) ([]netip.Addr, error) {
			return net.DefaultResolver.LookupNetIP(ctx, "ip", host)
		}
	}
	transport := options.Transport
	if transport == nil {
		if options.LoopbackProxy != "" {
			if proxyURL, err := url.Parse(options.LoopbackProxy); err == nil && (proxyURL.Hostname() == "127.0.0.1" || proxyURL.Hostname() == "::1") {
				transport = &http.Transport{
					Proxy:                 http.ProxyURL(proxyURL),
					TLSHandshakeTimeout:   5 * time.Second,
					ResponseHeaderTimeout: 6 * time.Second,
					MaxIdleConns:          16,
					MaxIdleConnsPerHost:   4,
					IdleConnTimeout:       30 * time.Second,
				}
			}
		}
	}
	if transport == nil {
		dial := options.DialContext
		if dial == nil {
			dial = (&net.Dialer{Timeout: 10 * time.Second, KeepAlive: 15 * time.Second}).DialContext
		}
		transport = &http.Transport{
			Proxy:                 nil,
			TLSClientConfig:       tlsConfig(options.rootCAs),
			TLSHandshakeTimeout:   5 * time.Second,
			ResponseHeaderTimeout: 10 * time.Second,
			DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
				host, port, err := net.SplitHostPort(address)
				if err != nil {
					return nil, ErrTarget
				}
				addresses, _, err := f.resolveHost(ctx, host)
				if err != nil {
					return nil, err
				}
				return dialAddresses(ctx, dial, network, port, addresses)
			},
		}
	}
	f.client = &http.Client{
		Transport: transport,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= maxRedirects {
				return ErrRedirects
			}
			return f.checkURL(req.Context(), req.URL)
		},
	}
	return f
}

// FetchSubscription returns the bounded body of one HTTPS source.
func (f *Fetcher) FetchSubscription(ctx context.Context, raw string) ([]byte, error) {
	body, _, err := f.FetchSubscriptionRequest(ctx, raw, "")
	return body, err
}

func (f *Fetcher) fetch(ctx context.Context, raw, agent string, observe func(string, int, time.Duration), onHeaders func(http.Header)) ([]byte, error) {
	if len(agent) > 256 || strings.ContainsAny(agent, "\r\n") {
		return nil, ErrInvalidURL
	}
	parsed, err := url.Parse(raw)
	if err != nil || len(raw) > 2048 {
		return nil, ErrInvalidURL
	}
	if agent == "" {
		agent = UserAgent
	}
	bounded, cancel := context.WithTimeout(ctx, Deadline)
	defer cancel()

	_, isLiteral, blockClass, err := checkURLSyntax(parsed)
	if err != nil {
		if blockClass != "" {
			slog.Info("subscription fetch blocked", "block_class", blockClass)
		}
		return nil, err
	}

	if !isLiteral && f.canTrySystemProxy() {
		probeReq, reqErr := http.NewRequestWithContext(bounded, http.MethodGet, parsed.String(), nil)
		if reqErr == nil {
			if proxyURL, proxyErr := f.options.SystemProxy(probeReq); proxyErr == nil && proxyURL != nil {
				body, fallback, pErr := f.fetchViaSystemProxy(ctx, bounded, parsed, agent, proxyURL, observe, onHeaders)
				if pErr == nil || !fallback {
					return body, pErr
				}
				slog.Info("subscription system proxy failed; falling back to direct", "reason", pErr.Error())
			}
		}
	}

	if err := f.checkURL(bounded, parsed); err != nil {
		if ctx.Err() != nil {
			return nil, ErrCancelled
		}
		if bounded.Err() != nil {
			return nil, ErrTimeout
		}
		return nil, err
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	return f.doClientGet(ctx, bounded, f.client, parsed, agent, observe, onHeaders)
}

func tlsConfig(roots *x509.CertPool) *tls.Config {
	if roots == nil {
		return nil
	}
	return &tls.Config{RootCAs: roots}
}

func (f *Fetcher) canTrySystemProxy() bool {
	return f.options.SystemProxy != nil &&
		f.options.Transport == nil &&
		f.options.DialContext == nil &&
		f.options.LoopbackProxy == ""
}

func (f *Fetcher) fetchViaSystemProxy(ctx, bounded context.Context, parsed *url.URL, agent string, proxyURL *url.URL, observe func(string, int, time.Duration), onHeaders func(http.Header)) ([]byte, bool, error) {
	proxyTransport := &http.Transport{
		Proxy:                 http.ProxyURL(proxyURL),
		DialContext:           (&net.Dialer{Timeout: 4 * time.Second, KeepAlive: 15 * time.Second}).DialContext,
		TLSClientConfig:       tlsConfig(f.options.rootCAs),
		TLSHandshakeTimeout:   5 * time.Second,
		ResponseHeaderTimeout: 8 * time.Second,
	}
	defer proxyTransport.CloseIdleConnections()

	proxyClient := &http.Client{
		Transport: proxyTransport,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= maxRedirects {
				return ErrRedirects
			}
			if req.URL.User != nil {
				return ErrInvalidURL
			}
			_, _, blockClass, err := checkURLSyntax(req.URL)
			if err != nil {
				if blockClass != "" {
					slog.Info("subscription redirect blocked", "block_class", "redirect_"+blockClass)
				}
				return err
			}
			return nil
		},
	}

	request, err := http.NewRequestWithContext(bounded, http.MethodGet, parsed.String(), nil)
	if err != nil {
		return nil, false, ErrInvalidURL
	}
	request.Header.Set("User-Agent", agent)
	response, err := proxyClient.Do(request)
	if err != nil {
		failure := classify(ctx, bounded, err)
		if errors.Is(failure, ErrRedirects) || errors.Is(failure, ErrTarget) ||
			errors.Is(failure, ErrScheme) || errors.Is(failure, ErrInvalidURL) ||
			errors.Is(failure, ErrTLS) || ctx.Err() != nil || bounded.Err() != nil {
			slog.Info("subscription fetch failed", "channel", "system_proxy", "reason", failure.Error())
			return nil, false, failure
		}
		return nil, true, failure
	}
	body, readErr := readBoundedSubscriptionBody(ctx, bounded, response, observe, onHeaders)
	return body, false, readErr
}

func (f *Fetcher) doClientGet(ctx, bounded context.Context, client *http.Client, parsed *url.URL, agent string, observe func(string, int, time.Duration), onHeaders func(http.Header)) ([]byte, error) {
	request, err := http.NewRequestWithContext(bounded, http.MethodGet, parsed.String(), nil)
	if err != nil {
		return nil, ErrInvalidURL
	}
	request.Header.Set("User-Agent", agent)
	response, err := client.Do(request)
	if err != nil {
		failure := classify(ctx, bounded, err)
		slog.Info("subscription fetch failed", "reason", failure.Error())
		return nil, failure
	}
	return readBoundedSubscriptionBody(ctx, bounded, response, observe, onHeaders)
}

func readBoundedSubscriptionBody(ctx, bounded context.Context, response *http.Response, observe func(string, int, time.Duration), onHeaders func(http.Header)) ([]byte, error) {
	defer func() { _ = response.Body.Close() }()
	observe("response", response.StatusCode, 0)
	if response.StatusCode >= 200 && response.StatusCode <= 299 && onHeaders != nil {
		onHeaders(response.Header)
	}
	if response.StatusCode < 200 || response.StatusCode > 299 {
		slog.Info("subscription fetch rejected", "reason", "http_status", "status", response.StatusCode)
		if response.StatusCode == http.StatusForbidden {
			return nil, ErrForbidden
		}
		return nil, ErrHTTP
	}
	if response.ContentLength > maxBodyBytes {
		return nil, ErrTooLarge
	}
	observe("body", 0, 0)
	bodyStarted := time.Now()
	body, err := io.ReadAll(io.LimitReader(response.Body, maxBodyBytes+1))
	observe("body", 0, time.Since(bodyStarted))
	if err != nil {
		failure := classify(ctx, bounded, err)
		slog.Info("subscription fetch failed", "reason", failure.Error())
		return nil, failure
	}
	if len(body) > maxBodyBytes {
		return nil, ErrTooLarge
	}
	if len(body) == 0 {
		return nil, ErrFailed
	}
	return body, nil
}

// checkURL enforces HTTPS and a non-local, non-metadata destination before any connection.
func (f *Fetcher) checkURL(ctx context.Context, parsed *url.URL) error {
	host, isLiteral, blockClass, err := checkURLSyntax(parsed)
	if err != nil {
		if blockClass != "" {
			slog.Info("subscription fetch blocked", "block_class", blockClass)
		}
		return err
	}
	if isLiteral {
		return nil
	}
	_, blockClass, err = f.resolveHost(ctx, host)
	if err != nil && blockClass != "" {
		slog.Info("subscription fetch blocked", "block_class", blockClass)
	}
	return err
}

func (f *Fetcher) resolveHost(ctx context.Context, host string) ([]netip.Addr, string, error) {
	if literal, err := netip.ParseAddr(host); err == nil {
		if !allowedLiteralAddr(literal) {
			return nil, "literal_disallowed", ErrTarget
		}
		return []netip.Addr{literal.Unmap()}, "", nil
	}
	if isLocalHostname(host) {
		return nil, "local_hostname", ErrTarget
	}
	addresses, err := f.lookup(ctx, host)
	if err != nil {
		return nil, "", ErrDNS
	}
	return filterResolvedAddrs(addresses)
}

func classify(parent, bounded context.Context, err error) error {
	if errors.Is(err, ErrRedirects) {
		return ErrRedirects
	}
	if errors.Is(err, ErrTarget) {
		return ErrTarget
	}
	if errors.Is(err, ErrDNSPoisoned) {
		return ErrDNSPoisoned
	}
	if errors.Is(err, ErrScheme) {
		return ErrScheme
	}
	if errors.Is(err, ErrInvalidURL) {
		return ErrInvalidURL
	}
	if parent.Err() != nil {
		return parent.Err()
	}
	if errors.Is(err, context.DeadlineExceeded) || bounded.Err() != nil {
		return ErrTimeout
	}
	var invalid x509.CertificateInvalidError
	var unknown x509.UnknownAuthorityError
	var hostname x509.HostnameError
	if errors.As(err, &invalid) || errors.As(err, &unknown) || errors.As(err, &hostname) {
		return ErrTLS
	}
	var dnsError *net.DNSError
	if errors.As(err, &dnsError) {
		return ErrDNS
	}
	var operation *net.OpError
	if errors.As(err, &operation) {
		if operation.Timeout() {
			return ErrTimeout
		}
		return ErrConnection
	}
	if err != nil {
		var urlError *url.Error
		if errors.As(err, &urlError) {
			return ErrFailed
		}
	}
	return ErrFailed
}
