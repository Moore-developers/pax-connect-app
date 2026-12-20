package main

import (
	"bufio"
	"context"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	paxOwnMixedPort = 17890
	scutilCacheTTL  = 2 * time.Second
)

var (
	scutilCacheMu  sync.Mutex
	scutilCacheRaw string
	scutilCacheAt  time.Time
)

func cachedScutilProxyOutput(ctx context.Context) (string, error) {
	scutilCacheMu.Lock()
	if !scutilCacheAt.IsZero() && time.Since(scutilCacheAt) < scutilCacheTTL {
		raw := scutilCacheRaw
		scutilCacheMu.Unlock()
		return raw, nil
	}
	scutilCacheMu.Unlock()

	qctx, cancel := context.WithTimeout(ctx, 1500*time.Millisecond)
	defer cancel()
	out, err := exec.CommandContext(qctx, "/usr/sbin/scutil", "--proxy").Output()
	if err != nil {
		return "", err
	}
	raw := string(out)
	scutilCacheMu.Lock()
	scutilCacheRaw = raw
	scutilCacheAt = time.Now()
	scutilCacheMu.Unlock()
	return raw, nil
}

// thirdPartySystemProxy resolves an active non-Pax HTTP/HTTPS/SOCKS5 proxy from the
// process environment or macOS system proxy settings (scutil --proxy). Loopback
// endpoints pointing to Pax's own mixed-port (17890) are always excluded so the
// subscription "system" channel never loops back into Pax itself.
func thirdPartySystemProxy(req *http.Request) (*url.URL, error) {
	if req == nil || req.URL == nil {
		return nil, nil
	}
	host := req.URL.Hostname()
	if host == "" || isLoopbackProxyHost(host) {
		return nil, nil
	}
	if fromEnv, err := http.ProxyFromEnvironment(req); err == nil && fromEnv != nil {
		if sanitized := usableThirdPartyProxyURL(fromEnv, paxOwnMixedPort); sanitized != nil {
			return sanitized, nil
		}
	}
	raw, err := cachedScutilProxyOutput(req.Context())
	if err != nil {
		return nil, nil
	}
	return parseThirdPartyScutilProxy(raw, host, paxOwnMixedPort), nil
}

func parseThirdPartyScutilProxy(raw, targetHost string, ownLoopbackPort int) *url.URL {
	values := map[string]string{}
	var exceptions []string
	inExceptions := false
	depth := 0

	scanner := bufio.NewScanner(strings.NewReader(raw))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		opens := strings.Count(line, "{")
		closes := strings.Count(line, "}")
		if depth == 1 && strings.HasPrefix(line, "ExceptionsList ") && opens > 0 {
			inExceptions = true
		} else if depth == 1 && opens == 0 && closes == 0 {
			if k, v, ok := strings.Cut(line, " : "); ok {
				values[strings.TrimSpace(k)] = strings.TrimSpace(v)
			}
		} else if depth == 2 && inExceptions && opens == 0 && closes == 0 {
			if _, v, ok := strings.Cut(line, " : "); ok {
				if entry := strings.TrimSpace(v); entry != "" {
					exceptions = append(exceptions, entry)
				}
			}
		}
		depth += opens - closes
		if inExceptions && depth < 2 {
			inExceptions = false
		}
	}

	if matchesProxyException(targetHost, exceptions) {
		return nil
	}

	type candidate struct {
		prefix string
		scheme string
	}
	for _, c := range []candidate{
		{prefix: "HTTPS", scheme: "http"},
		{prefix: "SOCKS", scheme: "socks5"},
		{prefix: "HTTP", scheme: "http"},
	} {
		if values[c.prefix+"Enable"] != "1" {
			continue
		}
		proxyHost := values[c.prefix+"Proxy"]
		port, err := strconv.Atoi(values[c.prefix+"Port"])
		if err != nil || port < 1 || port > 65535 || !validSystemProxyHost(proxyHost) {
			continue
		}
		if port == ownLoopbackPort && isLoopbackProxyHost(proxyHost) {
			continue
		}
		return &url.URL{
			Scheme: c.scheme,
			Host:   net.JoinHostPort(proxyHost, strconv.Itoa(port)),
		}
	}
	return nil
}

func usableThirdPartyProxyURL(u *url.URL, ownLoopbackPort int) *url.URL {
	if u == nil {
		return nil
	}
	scheme := strings.ToLower(u.Scheme)
	switch scheme {
	case "http", "https", "socks5", "socks5h":
	default:
		return nil
	}
	host := u.Hostname()
	port, err := strconv.Atoi(u.Port())
	if err != nil || port < 1 || port > 65535 || !validSystemProxyHost(host) {
		return nil
	}
	if port == ownLoopbackPort && isLoopbackProxyHost(host) {
		return nil
	}
	return &url.URL{
		Scheme: scheme,
		User:   u.User,
		Host:   net.JoinHostPort(host, strconv.Itoa(port)),
	}
}

func isLoopbackProxyHost(host string) bool {
	clean := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if clean == "localhost" {
		return true
	}
	if ip, err := netip.ParseAddr(clean); err == nil {
		return ip.Unmap().IsLoopback()
	}
	return false
}

func validSystemProxyHost(host string) bool {
	if host == "" || len(host) > 253 {
		return false
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return true
	}
	for _, ch := range host {
		if ch != '.' && ch != '-' && (ch < 'a' || ch > 'z') && (ch < 'A' || ch > 'Z') && (ch < '0' || ch > '9') {
			return false
		}
	}
	return true
}

func matchesProxyException(targetHost string, exceptions []string) bool {
	host := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(targetHost), "."))
	if host == "" {
		return false
	}
	hostIP, ipErr := netip.ParseAddr(host)
	isIP := ipErr == nil
	for _, raw := range exceptions {
		pattern := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(raw), "."))
		if pattern == "" {
			continue
		}
		if isIP {
			if prefix, err := netip.ParsePrefix(pattern); err == nil && prefix.Contains(hostIP.Unmap()) {
				return true
			}
			if ip, err := netip.ParseAddr(pattern); err == nil && ip.Unmap() == hostIP.Unmap() {
				return true
			}
			continue
		}
		if pattern == host {
			return true
		}
		if strings.HasPrefix(pattern, "*.") {
			suffix := pattern[1:] // ".example.com"
			if strings.HasSuffix(host, suffix) || host == pattern[2:] {
				return true
			}
		} else if strings.HasPrefix(pattern, ".") {
			if strings.HasSuffix(host, pattern) || host == pattern[1:] {
				return true
			}
		}
	}
	return false
}
