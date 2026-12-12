package main

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"pax-connect/daemon/internal/cfoptimizer"
	"pax-connect/daemon/internal/measurement"
	"pax-connect/daemon/internal/network"
	"time"
)

func cfPhysicalProbe(p network.Physical, exits *measurement.ExitLookup) cfoptimizer.Probe {
	trace := func(ctx context.Context, ip string) (time.Duration, cfoptimizer.Location, error) {
		return cfDirectTrace(ctx, p, ip)
	}
	return cfoptimizer.Probe{
		Trace: trace,
		Locate: func(ctx context.Context, ip string) (cfoptimizer.Location, error) {
			// Primary: direct Anycast edge /cdn-cgi/trace -> O(1) IATA colo lookup (0 DNS, 0 rate limit).
			traceCtx, cancel := context.WithTimeout(ctx, 1800*time.Millisecond)
			_, loc, err := trace(traceCtx, ip)
			cancel()
			if err == nil && !loc.At.IsZero() {
				return loc, nil
			}
			if exits == nil {
				return cfoptimizer.Location{}, errors.New("exit_location_unavailable")
			}
			// Fallback for non-edge or HTTP-blocked targets.
			client, closeIdle := network.PhysicalClient(p, "")
			defer closeIdle()
			value, code := exits.Locate(ctx, client, ip, measurement.ExitQuery{Scope: "physical:" + p.Epoch, Purpose: "cf_region"})
			if code != "" {
				return cfoptimizer.Location{}, errors.New(code)
			}
			return cfoptimizer.Location{CountryCode: value.CountryCode, Country: value.Country, Region: value.Region, City: value.City, Source: value.GeoSource, At: value.GeoAt}, nil
		},
		Validate: func(ctx context.Context) error {
			if err := network.ValidatePhysicalBinding(ctx, p); err != nil {
				return cfoptimizer.ErrEnvironment
			}
			return nil
		},
		TCP: func(ctx context.Context, ip string) (time.Duration, error) {
			started := time.Now()
			conn, err := network.DialPhysical(ctx, p, "tcp", net.JoinHostPort(ip, "443"))
			if err != nil {
				if errors.Is(err, network.ErrPhysicalBinding) || errors.Is(err, network.ErrIPv6Unavailable) {
					return 0, cfoptimizer.ErrEnvironment
				}
				return 0, err
			}
			_ = conn.Close()
			return time.Since(started), nil
		},
		TCPBatch: func(ctx context.Context, ips []string, adaptiveCutoff bool, emit func(ip string, rtt time.Duration, err error)) error {
			return cfoptimizer.ProbeTCPKqueue(ctx, ips, cfoptimizer.KqueueOptions{
				InterfaceIndex: p.Index,
				Port:           443,
				Concurrency:    1024,
				MaxSYNPerSec:   6000,
				InitialTimeout: 800 * time.Millisecond,
				AdaptiveCutoff: adaptiveCutoff,
				MinCutoff:      180 * time.Millisecond,
				MaxCutoff:      450 * time.Millisecond,
			}, emit)
		},
		Download: func(ctx context.Context, ip string) (float64, error) {
			client, closeIdle := network.PhysicalClient(p, "")
			defer closeIdle()
			client.Timeout = measurement.DownloadTimeout
			transport, ok := client.Transport.(*http.Transport)
			if !ok {
				return 0, errors.New("cf_transport_unavailable")
			}
			transport.DisableKeepAlives = false
			transport.DialContext = func(ctx context.Context, kind, _ string) (net.Conn, error) {
				return network.DialPhysical(ctx, p, kind, net.JoinHostPort(ip, "443"))
			}
			return cfDownloadSample(ctx, client)
		},
	}
}

// cfDirectTrace queries the target Cloudflare edge IP directly on port 80 (with 443 HTTPS
// fallback) for /cdn-cgi/trace with zero DNS queries to discover its real Anycast colo.
func cfDirectTrace(ctx context.Context, p network.Physical, ip string) (time.Duration, cfoptimizer.Location, error) {
	started := time.Now()
	loc, err := cfTraceOnce(ctx, p, ip, "http", "80")
	if err == nil {
		return time.Since(started), loc, nil
	}
	if errors.Is(err, cfoptimizer.ErrEnvironment) || ctx.Err() != nil {
		return 0, cfoptimizer.Location{}, err
	}
	started = time.Now()
	loc, err = cfTraceOnce(ctx, p, ip, "https", "443")
	if err != nil {
		return 0, cfoptimizer.Location{}, err
	}
	return time.Since(started), loc, nil
}

func cfTraceOnce(ctx context.Context, p network.Physical, ip, scheme, port string) (cfoptimizer.Location, error) {
	transport := &http.Transport{
		Proxy:               nil,
		DisableKeepAlives:   true,
		TLSHandshakeTimeout: 900 * time.Millisecond,
		DialContext: func(ctx context.Context, kind, _ string) (net.Conn, error) {
			conn, err := network.DialPhysical(ctx, p, kind, net.JoinHostPort(ip, port))
			if err != nil && (errors.Is(err, network.ErrPhysicalBinding) || errors.Is(err, network.ErrIPv6Unavailable)) {
				return nil, cfoptimizer.ErrEnvironment
			}
			return conn, err
		},
	}
	defer transport.CloseIdleConnections()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, scheme+"://speed.cloudflare.com/cdn-cgi/trace", nil)
	if err != nil {
		return cfoptimizer.Location{}, err
	}
	req.Header.Set("User-Agent", "PaxConnect/1.0")
	resp, err := (&http.Client{Transport: transport, Timeout: 1200 * time.Millisecond}).Do(req)
	if err != nil {
		return cfoptimizer.Location{}, err
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return cfoptimizer.Location{}, errors.New("cf_trace_http_failed")
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if err != nil {
		return cfoptimizer.Location{}, err
	}
	_, loc, ok := cfoptimizer.ParseTrace(body, time.Now())
	if !ok {
		return cfoptimizer.Location{}, errors.New("cf_trace_invalid")
	}
	return loc, nil
}

// The HTTP sampler is shared with route measurements; only the injected client
// chooses a physical CF address instead of a sing-box route outbound.
func cfDownloadSample(ctx context.Context, client measurement.Client) (float64, error) {
	bounded, cancel := context.WithTimeout(ctx, measurement.DownloadTimeout)
	defer cancel()
	value, err := measurement.DownloadFast(bounded, client, measurement.DownloadBudget)
	if err != nil {
		if errors.Is(err, network.ErrPhysicalBinding) || errors.Is(err, network.ErrIPv6Unavailable) {
			return 0, cfoptimizer.ErrEnvironment
		}
		return 0, err
	}
	return value.BytesPerSecond, nil
}
