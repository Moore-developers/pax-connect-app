package singbox

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/measurement"
	"pax-connect/daemon/internal/telemetry"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
)

const (
	familyProbeTimeout = 3500 * time.Millisecond
	familyProbeHost    = "one.one.one.one"
	familyProbeV4Addr  = "1.1.1.1:443"
	familyProbeV6Addr  = "[2606:4700:4700::1111]:443"
)

func measureExit(ctx context.Context, outbound adapter.Outbound, lookup *measurement.ExitLookup, scope string) (*config.ExitLocation, string, string) {
	transport := measurementHTTPTransport(outbound)
	defer transport.CloseIdleConnections()
	ctx = measurement.WithExitObserver(ctx, func(v measurement.ExitAttempt) {
		if v.Event != "attempt_complete" {
			return
		}
		telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "exit_provider", Phase: v.Provider, Code: v.Code, Reason: strconv.Itoa(v.HTTPStatus), DurationMS: v.Duration.Milliseconds(), Success: v.Code == ""})
	})
	started := time.Now()
	result, code, reason := lookup.QueryDetail(ctx, &http.Client{Transport: transport, Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}, measurement.ExitQuery{Scope: scope, Purpose: "route_exit"})
	telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "exit_stage", Route: telemetry.RouteToken(scope), Code: code, DurationMS: time.Since(started).Milliseconds(), Success: code == ""})
	if code != "" {
		return nil, code, reason
	}
	return &config.ExitLocation{IP: result.IP, CountryCode: result.CountryCode, Country: result.Country, Region: result.Region, City: result.City, ISP: result.ISP, ASN: result.ASN, Source: result.Source, GeoSource: result.GeoSource, GeoError: result.GeoError, At: result.At, GeoAt: result.GeoAt}, "", ""
}

func parseTraceResponse(body []byte) (ip, loc string) {
	for _, line := range strings.Split(string(body), "\n") {
		line = strings.TrimSpace(line)
		if after, ok := strings.CutPrefix(line, "ip="); ok {
			addr, err := netip.ParseAddr(strings.TrimSpace(after))
			if err == nil && addr.IsGlobalUnicast() && !addr.IsPrivate() {
				ip = addr.Unmap().String()
			}
		} else if after, ok := strings.CutPrefix(line, "loc="); ok {
			code := strings.ToUpper(strings.TrimSpace(after))
			if len(code) == 2 && code[0] >= 'A' && code[0] <= 'Z' && code[1] >= 'A' && code[1] <= 'Z' && code != "XX" && code != "T1" {
				loc = code
			}
		}
	}
	return ip, loc
}

// probeFamilyTrace dials a literal IPv4 or IPv6 destination directly over
// the route outbound (bypassing DNS) with an IP-literal TLS ServerName so Go
// omits SNI (preventing remote proxy SNI sniffing from rewriting an IPv6 probe
// back to IPv4) while validating Cloudflare's IP SAN, and verifies the echoed
// trace IP matches the requested address family.
func probeFamilyTrace(ctx context.Context, outbound adapter.Outbound, literalAddr string) (support, ip, loc string) {
	return probeFamilyTraceWithRoots(ctx, outbound, literalAddr, nil)
}

func probeFamilyTraceWithRoots(ctx context.Context, outbound adapter.Outbound, literalAddr string, rootCAs *x509.CertPool) (support, ip, loc string) {
	host, _, err := net.SplitHostPort(literalAddr)
	if err != nil {
		return "", "", ""
	}
	targetAddr, err := netip.ParseAddr(host)
	if err != nil {
		return "", "", ""
	}
	wantV6 := targetAddr.Is6()
	probeCtx, cancel := context.WithTimeout(ctx, familyProbeTimeout)
	defer cancel()
	transport := &http.Transport{
		Proxy: nil,
		TLSClientConfig: &tls.Config{
			ServerName: host,
			RootCAs:    rootCAs,
			MinVersion: tls.VersionTLS12,
		},
		DialContext: func(dctx context.Context, kind, _ string) (net.Conn, error) {
			return outbound.DialContext(dctx, kind, M.ParseSocksaddr(literalAddr))
		},
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{
		Transport:     transport,
		Timeout:       familyProbeTimeout,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	req, err := http.NewRequestWithContext(probeCtx, http.MethodGet, "https://"+literalAddr+"/cdn-cgi/trace", nil)
	if err != nil {
		return "", "", ""
	}
	req.Host = familyProbeHost
	resp, err := client.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return "", "", ""
		}
		return "unsupported", "", ""
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return "", "", ""
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if err != nil {
		if ctx.Err() != nil {
			return "", "", ""
		}
		return "unsupported", "", ""
	}
	parsedIP, parsedLoc := parseTraceResponse(body)
	if parsedIP == "" {
		return "", "", ""
	}
	echoedAddr, err := netip.ParseAddr(parsedIP)
	if err != nil || echoedAddr.Unmap().Is6() != wantV6 {
		return "unsupported", "", ""
	}
	return "supported", parsedIP, parsedLoc
}

func probeFamilyReachable(ctx context.Context, outbound adapter.Outbound, literalAddr string) string {
	support, _, _ := probeFamilyTrace(ctx, outbound, literalAddr)
	return support
}

func probeDualStackTrace(ctx context.Context, outbound adapter.Outbound) (ipv4Support, ipv6Support, exitIP, countryCode string) {
	var v4Support, v4IP, v4Loc string
	var v6Support, v6IP, v6Loc string
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		v4Support, v4IP, v4Loc = probeFamilyTrace(ctx, outbound, familyProbeV4Addr)
	}()
	go func() {
		defer wg.Done()
		v6Support, v6IP, v6Loc = probeFamilyTrace(ctx, outbound, familyProbeV6Addr)
	}()
	wg.Wait()
	// CF self-loop guard: if neither literal endpoint succeeded, keep both indeterminate
	// so Cloudflare-backed nodes that block CF-to-CF trace do not show false badges.
	if v4Support == "unsupported" && v6Support == "unsupported" {
		return "", "", "", ""
	}
	ipv4Support, ipv6Support = v4Support, v6Support
	if v4IP != "" {
		exitIP = v4IP
	} else {
		exitIP = v6IP
	}
	if v4Loc != "" {
		countryCode = v4Loc
	} else {
		countryCode = v6Loc
	}
	return ipv4Support, ipv6Support, exitIP, countryCode
}

// EnrichExitIP resolves full City/Region/ISP/ASN metadata for a known exit IP.
// Cached entries return immediately without spinning up a measurement outbound.
func (r *Runtime) EnrichExitIP(ctx context.Context, p config.RouteConfig, ip string) (*config.ExitLocation, error) {
	ip = strings.TrimSpace(ip)
	if r.exits == nil || ip == "" {
		return nil, nil
	}
	if cached, ok := r.exits.CachedGeo(ip); ok {
		return &config.ExitLocation{IP: cached.IP, CountryCode: cached.CountryCode, Country: cached.Country, Region: cached.Region, City: cached.City, ISP: cached.ISP, ASN: cached.ASN, Source: cached.Source, GeoSource: cached.GeoSource, At: cached.At, GeoAt: cached.GeoAt}, nil
	}
	var located *config.ExitLocation
	err := r.withMeasurementOutbound(ctx, p, func(ctx context.Context, outbound adapter.Outbound) error {
		transport := measurementHTTPTransport(outbound)
		defer transport.CloseIdleConnections()
		client := &http.Client{Transport: transport, Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
		res, code := r.exits.Locate(ctx, client, ip, measurement.ExitQuery{Scope: config.RuntimeTag(p) + "/" + p.MeasurementNetwork, Purpose: "route_exit_geo"})
		if code != "" {
			return errors.New(code)
		}
		located = &config.ExitLocation{IP: res.IP, CountryCode: res.CountryCode, Country: res.Country, Region: res.Region, City: res.City, ISP: res.ISP, ASN: res.ASN, Source: res.Source, GeoSource: res.GeoSource, At: res.At, GeoAt: res.GeoAt}
		return nil
	})
	return located, err
}

func probeExitFamilySupport(ctx context.Context, outbound adapter.Outbound, primaryIP string) (ipv4Support, ipv6Support string) {
	addr, err := netip.ParseAddr(strings.TrimSpace(primaryIP))
	if err == nil {
		addr = addr.Unmap()
		if addr.Is4() {
			ipv4Support = "supported"
		} else if addr.Is6() {
			ipv6Support = "supported"
		}
	}
	if ctx.Err() != nil {
		return ipv4Support, ipv6Support
	}
	if ipv4Support == "" {
		ipv4Support = probeFamilyReachable(ctx, outbound, familyProbeV4Addr)
	}
	if ipv6Support == "" && ctx.Err() == nil {
		ipv6Support = probeFamilyReachable(ctx, outbound, familyProbeV6Addr)
	}
	return ipv4Support, ipv6Support
}

// LookupRouteExit queries the proxy exit directly without a latency preflight.
func (r *Runtime) LookupRouteExit(ctx context.Context, p config.RouteConfig) (config.RouteMeasurement, error) {
	var value config.RouteMeasurement
	var reason string
	err := r.withMeasurementOutbound(ctx, p, func(ctx context.Context, outbound adapter.Outbound) error {
		value.ExitLocation, value.ExitError, reason = measureExit(ctx, outbound, r.exits, config.RuntimeTag(p)+"/"+p.MeasurementNetwork)
		if value.ExitLocation != nil {
			value.ExitIP = value.ExitLocation.IP
		}
		if value.ExitError != "" {
			return &measurement.Failure{Code: value.ExitError, Stage: "exit_lookup", Reason: reason}
		}
		if value.ExitIP != "" && ctx.Err() == nil {
			value.IPv4Support, value.IPv6Support = probeExitFamilySupport(ctx, outbound, value.ExitIP)
		}
		return ctx.Err()
	})
	return value, err
}
