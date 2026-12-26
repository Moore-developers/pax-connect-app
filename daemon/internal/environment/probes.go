// Package environment samples the current host and a real browser. It owns only
// bounded read-only probes and a token-scoped loopback page, never network policy.
package environment

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"pax-connect/daemon/internal/measurement"
)

// Resolver is a resolver actually observed by the DNS test authority.
type Resolver struct {
	IP           string `json:"ip"`
	Country      string `json:"country"`
	Organization string `json:"organization"`
}

// Sample is one independently sampled execution environment.
type Sample struct {
	IPv4         string                              `json:"ipv4"`
	IPv6         string                              `json:"ipv6"`
	Complete     bool                                `json:"complete"`
	Resolvers    []Resolver                          `json:"resolvers"`
	DNSError     string                              `json:"dnsError"`
	Languages    []string                            `json:"languages"`
	Region       string                              `json:"region"`
	Timezone     string                              `json:"timezone"`
	Browser      string                              `json:"browser"`
	RTCAddresses []string                            `json:"rtcAddresses"`
	RTCState     string                              `json:"rtcState"`
	IPError      string                              `json:"ipError"`
	Checks       []Check                             `json:"checks"`
	Intelligence measurement.NetworkDiagnosticReport `json:"-"`
}

func publicIP(value string) string {
	ip, err := netip.ParseAddr(value)
	if err != nil || !ip.IsGlobalUnicast() || ip.IsPrivate() {
		return ""
	}
	return ip.Unmap().String()
}

func readBody(ctx context.Context, client measurement.Client, url string) ([]byte, error) {
	bounded, cancel := context.WithTimeout(ctx, 7*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(bounded, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "PaxConnect/1.0")
	response, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer func() { _ = response.Body.Close() }()
	if response.StatusCode != http.StatusOK {
		return nil, errors.New("probe_http_" + strconv.Itoa(response.StatusCode))
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, 65537))
	if len(data) > 65536 {
		return nil, errors.New("probe_response_too_large")
	}
	return data, err
}

var countryPattern = regexp.MustCompile(`^[a-zA-Z]{2}$`)
var dnsIDPattern = regexp.MustCompile(`^[a-zA-Z0-9]{8,64}$`)

func dnsID(ctx context.Context, client measurement.Client) (string, error) {
	body, err := readBody(ctx, client, "https://bash.ws/id")
	if err != nil {
		code := probeError(err)
		if (code == "target_connection_reset" || code == "target_connection_closed" || code == "probe_timeout" || code == "target_connection_timeout") && ctx.Err() == nil {
			timer := time.NewTimer(200 * time.Millisecond)
			select {
			case <-ctx.Done():
				timer.Stop()
				return "", ctx.Err()
			case <-timer.C:
			}
			body, err = readBody(ctx, client, "https://bash.ws/id")
		}
	}
	id := strings.TrimSpace(string(body))
	if err != nil {
		return "", err
	}
	if !dnsIDPattern.MatchString(id) {
		return "", errors.New("dns_session_invalid")
	}
	return id, nil
}
func dnsResults(ctx context.Context, client measurement.Client, id string) ([]Resolver, error) {
	data, err := readBody(ctx, client, "https://bash.ws/dnsleak/test/"+id+"?json=2")
	if err != nil {
		return nil, err
	}
	return parseResolvers(data)
}
func parseResolvers(data []byte) ([]Resolver, error) {
	var rows []struct{ IP, Country, ASN, Org, Type string }
	if json.Unmarshal(data, &rows) != nil || len(rows) > 128 {
		return nil, errors.New("dns_response_invalid")
	}
	result := []Resolver{}
	seen := map[string]bool{}
	for _, row := range rows {
		ip := publicIP(row.IP)
		if row.Type != "dns" || ip == "" || seen[ip] {
			continue
		}
		if !countryPattern.MatchString(row.Country) || len(row.Org) > 180 || len(row.ASN) > 180 {
			return nil, errors.New("dns_response_invalid")
		}
		seen[ip] = true
		organization := row.Org
		if organization == "" {
			organization = row.ASN
		}
		result = append(result, Resolver{ip, strings.ToUpper(row.Country), organization})
	}
	if len(result) == 0 {
		return nil, errors.New("dns_no_results")
	}
	return result, nil
}
func macSample(ctx context.Context, client measurement.Client, provider EvidenceProvider, onIPv6Route func(Check)) Sample {
	var sample Sample
	var v4, v6, route, udpStun, geminiAPI Check
	var steady []Check
	var dnsChecks []Check
	var workers sync.WaitGroup
	workers.Add(6)
	go func() { defer workers.Done(); sample.IPv4, v4 = ipCheck(ctx, client, false) }()
	go func() { defer workers.Done(); sample.IPv6, v6 = ipCheck(ctx, client, true) }()
	go func() {
		defer workers.Done()
		route = ipv6RouteCheck(ctx)
		onIPv6Route(route)
	}()
	go func() { defer workers.Done(); udpStun = udpStunCheck(ctx) }()
	go func() { defer workers.Done(); steady = steadyChecks(ctx, client) }()
	go func() { defer workers.Done(); geminiAPI = geminiAPICheck(ctx, client) }()
	go func() {
		defer workers.Done()
		session := Check{Kind: "dns_session", Target: "bash.ws", At: time.Now(), State: "failed"}
		started := time.Now()
		id, err := dnsID(ctx, client)
		session.DurationMS = uint64(time.Since(started).Milliseconds())
		session.ErrorCode = probeError(err)
		if err != nil {
			sample.DNSError = session.ErrorCode
			dnsChecks = append(dnsChecks, session)
			return
		}
		session.State = "observed"
		dnsChecks = append(dnsChecks, session)
		var queries sync.WaitGroup
		query := Check{Kind: "dns_query", Target: "bash.ws", At: time.Now(), State: "attempted", Value: "12 randomized names"}
		started = time.Now()
		names := dnsProbeNames(id)
		for _, name := range names {
			queries.Add(1)
			go func() {
				defer queries.Done()
				probeMacDNSName(ctx, name)
			}()
		}
		queries.Wait()
		query.DurationMS = uint64(time.Since(started).Milliseconds())
		dnsChecks = append(dnsChecks, query)
		timer := time.NewTimer(300 * time.Millisecond)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			sample.DNSError = probeError(ctx.Err())
			return
		case <-timer.C:
		}
		var result Check
		sample.Resolvers, result = dnsResultCheckWithRetry(ctx, client, id)
		sample.DNSError = result.ErrorCode
		dnsChecks = append(dnsChecks, result)
		dnsChecks = append(dnsChecks, collectDNSPath(ctx, provider, names, query.At, time.Now())...)
	}()
	workers.Wait()
	checks := []Check{v4, v6, route, udpStun}
	checks = append(checks, steady...)
	for _, sc := range steady {
		if sc.Kind == "steady_gemini" {
			gw := sc
			gw.Kind = "gemini_web"
			gw.Value = ""
			checks = append(checks, gw)
			break
		}
	}
	checks = append(checks, geminiAPI)
	sample.Checks = append(checks, dnsChecks...)
	if sample.IPv4 == "" && sample.IPv6 == "" {
		sample.IPError = v4.ErrorCode
	}
	sample.Complete = true
	return sample
}

func (s *Session) enrich(ctx context.Context, sample *Sample) {
	ip := sample.IPv4
	if ip == "" {
		ip = sample.IPv6
	}
	if ip == "" {
		if sample.IPError == "" {
			sample.IPError = "ip_unavailable"
		}
		return
	}
	started := time.Now()
	sample.Intelligence = s.intelligence(ctx, ip)
	check := Check{Kind: "intelligence", Target: "ip-intelligence", State: "observed", At: started, DurationMS: uint64(time.Since(started).Milliseconds()), ErrorCode: sample.Intelligence.ProviderError}
	if check.ErrorCode != "" {
		check.State = "failed"
	}
	sample.Checks = append(append([]Check(nil), sample.Checks...), check)
}
func randomToken() string {
	value := make([]byte, 24)
	if _, err := rand.Read(value); err != nil {
		panic("crypto/rand unavailable")
	}
	return hex.EncodeToString(value)
}

// IsFakeIP reports whether addr belongs to Pax TUN's synthetic FakeIP ranges
// (198.18.0.0/15 for IPv4, fc00::/18 for IPv6).
func IsFakeIP(addr netip.Addr) bool {
	addr = addr.Unmap()
	if addr.Is4() {
		b := addr.As4()
		return b[0] == 198 && (b[1] == 18 || b[1] == 19)
	}
	if addr.Is6() {
		b := addr.As16()
		return b[0] == 0xfc && (b[1]&0xc0) == 0
	}
	return false
}

// IsFakeIPString parses a raw IP string and checks whether it is a Pax FakeIP.
func IsFakeIPString(raw string) bool {
	addr, err := netip.ParseAddr(strings.TrimSpace(raw))
	return err == nil && IsFakeIP(addr)
}

// probeMacDNSName resolves name via the system resolver; when TUN FakeIP answers
// locally without contacting an upstream resolver, it performs a bounded TLS
// ClientHello to that FakeIP on port 443 so the proxy node resolves the domain
// remotely and emits both authoritative resolver and remote_proxy evidence.
func probeMacDNSName(ctx context.Context, name string) {
	lookupCtx, cancelLookup := context.WithTimeout(ctx, 3*time.Second)
	addrs, err := net.DefaultResolver.LookupIPAddr(lookupCtx, name)
	cancelLookup()
	if err != nil {
		return
	}
	var fakeAddr netip.Addr
	for _, item := range addrs {
		if parsed, ok := netip.AddrFromSlice(item.IP); ok && IsFakeIP(parsed) {
			fakeAddr = parsed.Unmap()
			break
		}
	}
	if !fakeAddr.IsValid() {
		return
	}
	dialCtx, cancelDial := context.WithTimeout(ctx, 2500*time.Millisecond)
	defer cancelDial()
	conn, err := (&net.Dialer{}).DialContext(dialCtx, "tcp", net.JoinHostPort(fakeAddr.String(), "443"))
	if err != nil {
		return
	}
	defer func() { _ = conn.Close() }()
	// Send a standard TLS ClientHello (SNI=name) so lazy-dial proxy protocols
	// transmit the FQDN to the remote exit; cert verification failure on random
	// subdomains happens after ServerHello and safely tears down the probe socket.
	tlsConn := tls.Client(conn, &tls.Config{ServerName: name, MinVersion: tls.VersionTLS12})
	_ = tlsConn.HandshakeContext(dialCtx)
}

func geminiWebCheck(ctx context.Context, client measurement.Client) Check {
	started := time.Now()
	check := Check{Kind: "gemini_web", Target: "gemini.google.com", State: "failed", At: started}
	bounded, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(bounded, http.MethodHead, "https://gemini.google.com/", nil)
	if err != nil {
		check.ErrorCode = probeError(err)
		return check
	}
	req.Header.Set("User-Agent", "PaxConnect/1.0")
	resp, err := client.Do(req)
	check.DurationMS = uint64(time.Since(started).Milliseconds())
	if err != nil {
		check.ErrorCode = probeError(err)
		if check.ErrorCode == "probe_timeout" || check.ErrorCode == "target_connection_timeout" {
			check.State = "timeout"
		}
		return check
	}
	defer func() { _ = resp.Body.Close() }()
	check.HTTPStatus = uint32(resp.StatusCode)
	if resp.StatusCode >= 300 && resp.StatusCode < 400 {
		loc := strings.ToLower(resp.Header.Get("Location"))
		if strings.Contains(loc, "unsupported") || strings.Contains(loc, "unavailable") || strings.Contains(loc, "/faq") {
			check.ErrorCode = "target_region_blocked"
			return check
		}
	}
	if resp.StatusCode >= 200 && resp.StatusCode < 400 {
		check.State = "observed"
		return check
	}
	if resp.StatusCode == http.StatusForbidden {
		check.ErrorCode = "target_region_blocked"
		return check
	}
	check.ErrorCode = "probe_http_" + strconv.Itoa(resp.StatusCode)
	return check
}

func geminiAPICheck(ctx context.Context, client measurement.Client) Check {
	started := time.Now()
	check := Check{Kind: "gemini_api", Target: "generativelanguage.googleapis.com", State: "failed", At: started}
	bounded, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(bounded, http.MethodGet, "https://generativelanguage.googleapis.com/v1beta/models", nil)
	if err != nil {
		check.ErrorCode = probeError(err)
		return check
	}
	req.Header.Set("User-Agent", "PaxConnect/1.0")
	resp, err := client.Do(req)
	check.DurationMS = uint64(time.Since(started).Milliseconds())
	if err != nil {
		check.ErrorCode = probeError(err)
		if check.ErrorCode == "probe_timeout" || check.ErrorCode == "target_connection_timeout" {
			check.State = "timeout"
		}
		return check
	}
	defer func() { _ = resp.Body.Close() }()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	check.HTTPStatus = uint32(resp.StatusCode)
	if resp.StatusCode == http.StatusForbidden {
		lower := strings.ToLower(string(body))
		if strings.Contains(lower, "location is not supported") || strings.Contains(lower, "failed_precondition") {
			check.ErrorCode = "target_region_blocked"
			return check
		}
		if strings.Contains(lower, "permission_denied") || strings.Contains(lower, "access_denied") || strings.Contains(lower, "api_key") || strings.Contains(lower, "unregistered") {
			check.State = "observed"
			check.ErrorCode = "target_api_auth_required"
			return check
		}
	}
	if resp.StatusCode == http.StatusUnauthorized || (resp.StatusCode >= 200 && resp.StatusCode < 400) {
		check.State = "observed"
		return check
	}
	check.ErrorCode = "probe_http_" + strconv.Itoa(resp.StatusCode)
	return check
}
