package subfetch

import (
	"net/netip"
	"net/url"
	"strings"
)

var (
	cgnatPrefix     = netip.MustParsePrefix("100.64.0.0/10") // CGNAT / Surge / Tailscale / WARP
	fakeIPv4Prefix  = netip.MustParsePrefix("198.18.0.0/15") // RFC 2544 benchmarking / Fake-IPv4
	fakeIPv6Prefix  = netip.MustParsePrefix("fc00::/18")     // Fake-IPv6 standard pool (excludes fd00::/8 LAN ULA)
	nat64Prefix     = netip.MustParsePrefix("64:ff9b::/96")  // RFC 6052 Well-Known NAT64
	discardV6Prefix = netip.MustParsePrefix("100::/64")      // RFC 6666 Discard-Only
	specialPrefixes = []netip.Prefix{
		cgnatPrefix,
		netip.MustParsePrefix("192.0.0.0/24"), // IETF protocol assignments
		netip.MustParsePrefix("192.0.2.0/24"), // TEST-NET-1 documentation
		fakeIPv4Prefix,
		netip.MustParsePrefix("198.51.100.0/24"), // TEST-NET-2 documentation
		netip.MustParsePrefix("203.0.113.0/24"),  // TEST-NET-3 documentation
		netip.MustParsePrefix("240.0.0.0/4"),     // reserved
		netip.MustParsePrefix("2001:db8::/32"),   // documentation
		nat64Prefix,
		discardV6Prefix,
	}
	localHostnameSuffixes = []string{
		".localhost",
		".local",
		".lan",
		".internal",
		".home.arpa",
		".localdomain",
		".intranet",
		".corp",
		".home",
	}
)

type addrVerdict uint8

const (
	verdictPublic addrVerdict = iota + 1
	verdictTunnel
	verdictPoisonLoopback
	verdictDisallowedPrivate
)

// checkURLSyntax validates HTTPS scheme, non-empty host, literal IP safety, and non-local hostnames
// before any DNS lookup or external proxy forwarding.
func checkURLSyntax(parsed *url.URL) (host string, isLiteral bool, blockClass string, err error) {
	if parsed.Scheme != "https" {
		return "", false, "", ErrScheme
	}
	host = parsed.Hostname()
	if host == "" {
		return "", false, "", ErrInvalidURL
	}
	if literal, parseErr := netip.ParseAddr(host); parseErr == nil {
		if !allowedLiteralAddr(literal) {
			return "", true, "literal_disallowed", ErrTarget
		}
		return host, true, "", nil
	}
	if isLocalHostname(host) {
		return "", false, "local_hostname", ErrTarget
	}
	return host, false, "", nil
}

// isLocalHostname rejects single-label intranet names, localhost, and reserved LAN suffixes
// so neither direct fetches nor HTTP/SOCKS proxies can target local services.
func isLocalHostname(host string) bool {
	clean := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if clean == "" || !strings.Contains(clean, ".") {
		return true
	}
	for _, suffix := range localHostnameSuffixes {
		if strings.HasSuffix(clean, suffix) {
			return true
		}
	}
	return false
}

// allowedLiteralAddr enforces the strictest public-unicast check for literal IP URLs
// and embedded NAT64 destinations, rejecting all private, loopback, metadata, Fake-IP,
// CGNAT, and NAT64 ranges.
func allowedLiteralAddr(address netip.Addr) bool {
	if !address.IsValid() {
		return false
	}
	address = address.Unmap()
	if address.IsLoopback() || address.IsPrivate() || address.IsLinkLocalUnicast() ||
		address.IsLinkLocalMulticast() || address.IsMulticast() || address.IsUnspecified() ||
		address.IsInterfaceLocalMulticast() {
		return false
	}
	for _, prefix := range specialPrefixes {
		if prefix.Contains(address) {
			return false
		}
	}
	return true
}

// classifyResolvedAddr classifies one DNS-resolved IP for an HTTPS domain target
// (whose server identity is still verified end-to-end against system root CAs).
func classifyResolvedAddr(address netip.Addr) addrVerdict {
	if !address.IsValid() {
		return verdictDisallowedPrivate
	}
	address = address.Unmap()
	if address.IsLoopback() || address.IsUnspecified() || discardV6Prefix.Contains(address) {
		return verdictPoisonLoopback
	}
	if allowedLiteralAddr(address) {
		return verdictPublic
	}
	if fakeIPv4Prefix.Contains(address) || fakeIPv6Prefix.Contains(address) || cgnatPrefix.Contains(address) {
		return verdictTunnel
	}
	if nat64Prefix.Contains(address) {
		raw := address.As16()
		embedded := netip.AddrFrom4([4]byte{raw[12], raw[13], raw[14], raw[15]})
		if allowedLiteralAddr(embedded) {
			return verdictTunnel
		}
	}
	return verdictDisallowedPrivate
}

// filterResolvedAddrs retains usable addresses from a domain's A/AAAA set instead of
// letting one poisoned or virtual record veto the entire request. When real public IPs
// exist they take strict precedence over virtual tunnel ranges.
func filterResolvedAddrs(addresses []netip.Addr) (allowed []netip.Addr, blockClass string, err error) {
	if len(addresses) == 0 {
		return nil, "", ErrDNS
	}
	var publicAddrs []netip.Addr
	var tunnelAddrs []netip.Addr
	poisonCount := 0
	for _, ip := range addresses {
		switch classifyResolvedAddr(ip) {
		case verdictPublic:
			publicAddrs = append(publicAddrs, ip.Unmap())
		case verdictTunnel:
			tunnelAddrs = append(tunnelAddrs, ip.Unmap())
		case verdictPoisonLoopback:
			poisonCount++
		}
	}
	if len(publicAddrs) > 0 {
		return publicAddrs, "", nil
	}
	if len(tunnelAddrs) > 0 {
		return tunnelAddrs, "", nil
	}
	if poisonCount == len(addresses) {
		return nil, "dns_loopback_or_zero", ErrDNSPoisoned
	}
	return nil, "dns_private_or_reserved", ErrTarget
}
