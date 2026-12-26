package singbox

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	"net"
	"net/http"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/measurement"
	"time"
)

var ErrProbe = errors.New("proxy probe failed")

// Never put a Cloudflare-hosted target (like cp.cloudflare.com) first: CF Workers /
// CF CDN proxy nodes block or hang on CF-to-CF self-looping outbound requests.
var latencyTargets = []string{"http://www.gstatic.com/generate_204", "http://www.google.com/generate_204"}
var fastVerifyTargets = []string{"http://www.gstatic.com/generate_204", "http://www.google.com/generate_204"}

// FastVerifyRoute performs a single-round concurrent HTTP 204 race inside the
// encrypted proxy tunnel (0 inner TLS handshake) for sub-second CF verification.
func (r *Runtime) FastVerifyRoute(ctx context.Context, p config.DebugProfile) (time.Duration, error) {
	var duration time.Duration
	err := r.withMeasurementOutbound(ctx, p, func(ctx context.Context, outbound adapter.Outbound) error {
		probe, cancel := context.WithTimeout(ctx, 2500*time.Millisecond)
		defer cancel()
		client, cleanup := latencyClient(outbound)
		defer cleanup()
		d, err := measurement.FastVerifyLatency(probe, client, fastVerifyTargets)
		if err != nil {
			if probe.Err() == context.DeadlineExceeded && ctx.Err() == nil {
				return &measurement.Failure{Code: "latency_timeout", Stage: "target_https"}
			}
			var failure *measurement.Failure
			if errors.As(err, &failure) && failure.Code == "tls_certificate_invalid" {
				return &CertificateError{Reason: failure.Reason}
			}
			return errors.Join(ErrProbe, err)
		}
		duration = d
		return nil
	})
	return duration, err
}

// TestRoute runs one bounded real connection through a temporary no-TUN instance and measures
// dial-to-first-response. The caller bounds the context; classification matches Probe.
func (r *Runtime) TestRoute(ctx context.Context, p config.DebugProfile) (time.Duration, error) {
	value, err := r.measureRoute(ctx, p, nil)
	return value.Duration, err
}

// MeasureRoute measures latency only. Exit lookup is a separate user task.
func (r *Runtime) MeasureRoute(ctx context.Context, p config.DebugProfile, report func(config.RouteMeasurement)) (config.RouteMeasurement, error) {
	return r.measureRoute(ctx, p, report)
}

func measureOutboundLatency(ctx context.Context, outbound adapter.Outbound) (config.RouteMeasurement, error) {
	probe, cancel := context.WithTimeout(ctx, measurement.LatencyTimeout)
	defer cancel()
	client, cleanup := latencyClient(outbound)
	defer cleanup()
	sample, err := measurement.SessionLatency(probe, client, latencyTargets)
	duration := sample.Stable
	if duration == 0 {
		duration = sample.Cold
	} // Legacy consumers use successful reachability, not a warm claim.
	target := "gstatic"
	if len(latencyTargets) > 1 && sample.Target == latencyTargets[1] {
		target = "google"
	}
	value := config.RouteMeasurement{Duration: duration, Cold: sample.Cold, Stable: sample.Stable, StableSamples: sample.StableSamples, StableError: sample.StableError, TestTarget: target, Method: measurement.SessionLatencyMethod, FirstError: sample.FirstError}
	if err != nil {
		if probe.Err() == context.DeadlineExceeded && ctx.Err() == nil {
			return value, &measurement.Failure{Code: "latency_timeout", Stage: "target_https"}
		}
		var failure *measurement.Failure
		if errors.As(err, &failure) && failure.Code == "tls_certificate_invalid" {
			return value, &CertificateError{Reason: failure.Reason}
		}
		return value, errors.Join(ErrProbe, err)
	}
	return value, nil
}

func (r *Runtime) measureRoute(ctx context.Context, p config.DebugProfile, report func(config.RouteMeasurement)) (config.RouteMeasurement, error) {
	var value config.RouteMeasurement
	err := r.withMeasurementOutbound(ctx, p, func(ctx context.Context, outbound adapter.Outbound) error {
		var err error
		value, err = measureOutboundLatency(ctx, outbound)
		if err != nil {
			return err
		}
		if report != nil {
			report(value)
		}
		if errors.Is(ctx.Err(), context.Canceled) || (ctx.Err() != nil && value.Cold <= 0) {
			return ctx.Err()
		}
		return nil
	})
	return value, err
}

// CheckRoute runs Stage 1 latency and, on success when runExitTrace is true,
// reuses the same outbound for parallel Stage 2 dual-stack trace probing.
func (r *Runtime) CheckRoute(ctx context.Context, p config.RouteConfig, runExitTrace bool, report func(config.RouteMeasurement)) (config.RouteMeasurement, error) {
	var value config.RouteMeasurement
	err := r.withMeasurementOutbound(ctx, p, func(ctx context.Context, outbound adapter.Outbound) error {
		var err error
		value, err = measureOutboundLatency(ctx, outbound)
		if err != nil {
			return err
		}
		if report != nil {
			report(value)
		}
		if errors.Is(ctx.Err(), context.Canceled) || (ctx.Err() != nil && value.Cold <= 0) {
			return ctx.Err()
		}
		if runExitTrace && ctx.Err() == nil {
			v4, v6, ip, loc := probeDualStackTrace(ctx, outbound)
			value.IPv4Support = v4
			value.IPv6Support = v6
			value.ExitIP = ip
			if ip != "" {
				exitLoc := &config.ExitLocation{IP: ip, CountryCode: loc, Source: "cloudflare", At: time.Now()}
				if r.exits != nil {
					if cached, ok := r.exits.CachedGeo(ip); ok {
						exitLoc.Country = cached.Country
						if cached.CountryCode != "" {
							exitLoc.CountryCode = cached.CountryCode
						}
						exitLoc.Region = cached.Region
						exitLoc.City = cached.City
						exitLoc.ISP = cached.ISP
						exitLoc.ASN = cached.ASN
						exitLoc.GeoSource = cached.GeoSource
						exitLoc.GeoAt = cached.GeoAt
					}
				}
				value.ExitLocation = exitLoc
			}
		}
		if errors.Is(ctx.Err(), context.Canceled) {
			return ctx.Err()
		}
		return nil
	})
	return value, err
}

// CertificateError retains a sanitized classification from the node TLS dial phase.
type CertificateError struct{ Reason string }

func (e *CertificateError) Error() string { return "tls_certificate_invalid:" + e.Reason }
func classifyCertificate(err error) *CertificateError {
	var verification *tls.CertificateVerificationError
	var expired x509.CertificateInvalidError
	var untrusted x509.UnknownAuthorityError
	var hostname x509.HostnameError
	if errors.As(err, &hostname) {
		return &CertificateError{Reason: "hostname_mismatch"}
	}
	if errors.As(err, &untrusted) {
		return &CertificateError{Reason: "untrusted"}
	}
	if errors.As(err, &expired) {
		if expired.Reason == x509.Expired {
			return &CertificateError{Reason: "expired"}
		}
		return &CertificateError{Reason: "noncompliant"}
	}
	if errors.As(err, &verification) {
		return &CertificateError{Reason: "noncompliant"}
	}
	return nil
}
func latencyClient(outbound adapter.Outbound) (*http.Client, func()) {
	transport := &http.Transport{Proxy: nil, DialContext: func(ctx context.Context, networkName, address string) (net.Conn, error) {
		conn, err := outbound.DialContext(ctx, networkName, M.ParseSocksaddr(address))
		if err != nil {
			return nil, nodeMeasurementFailure(err)
		}
		return conn, nil
	}, TLSHandshakeTimeout: measurement.LatencyTimeout}
	client := &http.Client{Transport: transport, Timeout: measurement.LatencyTimeout, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	return client, transport.CloseIdleConnections
}
