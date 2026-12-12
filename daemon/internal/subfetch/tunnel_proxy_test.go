package subfetch

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"errors"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"
)

func newDomainTLSServer(t *testing.T, domain string, handler http.HandlerFunc) (*httptest.Server, *x509.CertPool) {
	t.Helper()
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: domain},
		DNSNames:              []string{domain},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(cert)

	srv := httptest.NewUnstartedServer(handler)
	srv.TLS = &tls.Config{
		Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: priv}},
	}
	srv.StartTLS()
	t.Cleanup(srv.Close)
	return srv, pool
}

func TestFakeIPAndTunnelDomainsSucceedWithVerifiedTLS(t *testing.T) {
	const domain = "subscription.example.test"
	srv, roots := newDomainTLSServer(t, domain, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("vless://fakeip-ok"))
	})
	backendAddr := srv.Listener.Addr().String()

	for _, resolved := range [][]string{
		{"198.18.0.42"},                   // Fake-IPv4 single stack
		{"fc00::42"},                      // Fake-IPv6 single stack
		{"100.64.3.9"},                    // Surge / Tailscale / WARP CGNAT
		{"64:ff9b::5db8:d822"},            // NAT64 embedding public 93.184.216.34
		{"198.18.0.42", "fd00::1", "::1"}, // Dual-stack Fake-IPv4 + LAN ULA + poisoned IPv6
	} {
		var dialed []string
		var mu sync.Mutex
		f := NewWithOptions(Options{
			Lookup:  lookupAll(resolved...),
			rootCAs: roots,
			DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
				mu.Lock()
				dialed = append(dialed, address)
				mu.Unlock()
				return (&net.Dialer{}).DialContext(ctx, "tcp", backendAddr)
			},
		})
		body, err := f.FetchSubscription(context.Background(), "https://"+domain+"/myhuaweicloud/sub?token=secret")
		if err != nil || string(body) != "vless://fakeip-ok" {
			t.Fatalf("resolved=%v: err=%v body=%q", resolved, err, string(body))
		}
		for _, addr := range dialed {
			if strings.Contains(addr, "fd00::1") || strings.HasPrefix(addr, "[::1]") {
				t.Fatalf("disallowed dual-stack address was dialed: %s", addr)
			}
		}
	}

	// TLS hostname verification must still reject certificate mismatch over Fake-IP.
	fMismatch := NewWithOptions(Options{
		Lookup:  lookupAll("198.18.0.42"),
		rootCAs: roots,
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "tcp", backendAddr)
		},
	})
	if _, err := fMismatch.FetchSubscription(context.Background(), "https://evil-mismatch.example.test/sub"); !errors.Is(err, ErrTLS) {
		t.Fatalf("expected ErrTLS on Fake-IP cert mismatch, got %v", err)
	}
}

func TestPublicAddressTakesPrecedenceOverVirtualTunnelAndPoisonedRecords(t *testing.T) {
	var dialed []string
	f := NewWithOptions(Options{
		Lookup: lookupAll("::1", "fc00::42", "93.184.216.34", "198.18.0.42"),
		DialContext: func(_ context.Context, _, address string) (net.Conn, error) {
			dialed = append(dialed, address)
			return nil, &net.OpError{Op: "dial", Net: "tcp", Err: errors.New("stop")}
		},
	})
	_, err := f.FetchSubscription(context.Background(), "https://subscription.example.test/sub")
	if !errors.Is(err, ErrConnection) {
		t.Fatalf("want ErrConnection, got %v", err)
	}
	if len(dialed) != 1 || dialed[0] != "93.184.216.34:443" {
		t.Fatalf("expected only real public IP to be dialed, got %v", dialed)
	}
}

func TestNAT64EmbeddedPrivateAndMetadataAddressesAreRejected(t *testing.T) {
	reached := false
	transport := roundTrip(func(*http.Request) (*http.Response, error) {
		reached = true
		return response(200, "nope"), nil
	})
	for _, maliciousNAT64 := range []string{
		"64:ff9b::7f00:1",    // 127.0.0.1
		"64:ff9b::a9fe:a9fe", // 169.254.169.254 metadata
		"64:ff9b::c0a8:101",  // 192.168.1.1
		"64:ff9b::a00:1",     // 10.0.0.1
		"64:ff9b::c612:1",    // 198.18.0.1 embedded Fake-IP inside NAT64
	} {
		f := NewWithOptions(Options{Lookup: lookupAll(maliciousNAT64), Transport: transport})
		if _, err := f.FetchSubscription(context.Background(), "https://nat64.example.test/sub"); !errors.Is(err, ErrTarget) {
			t.Fatalf("NAT64 %s: want ErrTarget, got %v", maliciousNAT64, err)
		}
	}
	if reached {
		t.Fatal("malicious NAT64 target was dialed")
	}
}

func startHTTPConnectProxy(t *testing.T, targetAddr string, seenTargets *[]string) *url.URL {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	var mu sync.Mutex
	go func() {
		for {
			clientConn, err := ln.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer func() { _ = c.Close() }()
				br := bufio.NewReader(c)
				req, err := http.ReadRequest(br)
				if err != nil || req.Method != http.MethodConnect {
					return
				}
				mu.Lock()
				*seenTargets = append(*seenTargets, req.Host)
				mu.Unlock()
				up, err := net.Dial("tcp", targetAddr)
				if err != nil {
					_, _ = c.Write([]byte("HTTP/1.1 502 Bad Gateway\r\n\r\n"))
					return
				}
				defer func() { _ = up.Close() }()
				_, _ = c.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n"))
				done := make(chan struct{}, 2)
				go func() { _, _ = io.Copy(up, br); done <- struct{}{} }()
				go func() { _, _ = io.Copy(c, up); done <- struct{}{} }()
				<-done
			}(clientConn)
		}
	}()
	return &url.URL{Scheme: "http", Host: ln.Addr().String()}
}

func startSOCKS5Proxy(t *testing.T, targetAddr string, seenDomains *[]string) *url.URL {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	var mu sync.Mutex
	go func() {
		for {
			clientConn, err := ln.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer func() { _ = c.Close() }()
				buf := make([]byte, 260)
				if _, err := io.ReadFull(c, buf[:2]); err != nil || buf[0] != 0x05 {
					return
				}
				nMethods := int(buf[1])
				if _, err := io.ReadFull(c, buf[:nMethods]); err != nil {
					return
				}
				_, _ = c.Write([]byte{0x05, 0x00}) // no-auth
				if _, err := io.ReadFull(c, buf[:4]); err != nil || buf[1] != 0x01 {
					return
				}
				if buf[3] != 0x03 { // ATYP must be domain name (0x03), never locally-resolved poisoned IP
					_, _ = c.Write([]byte{0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
					return
				}
				if _, err := io.ReadFull(c, buf[:1]); err != nil {
					return
				}
				hostLen := int(buf[0])
				if _, err := io.ReadFull(c, buf[:hostLen+2]); err != nil {
					return
				}
				mu.Lock()
				*seenDomains = append(*seenDomains, string(buf[:hostLen]))
				mu.Unlock()
				up, err := net.Dial("tcp", targetAddr)
				if err != nil {
					_, _ = c.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
					return
				}
				defer func() { _ = up.Close() }()
				_, _ = c.Write([]byte{0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0})
				done := make(chan struct{}, 2)
				go func() { _, _ = io.Copy(up, c); done <- struct{}{} }()
				go func() { _, _ = io.Copy(c, up); done <- struct{}{} }()
				<-done
			}(clientConn)
		}
	}()
	return &url.URL{Scheme: "socks5", Host: ln.Addr().String()}
}

func TestThirdPartyHTTPAndSOCKS5SystemProxyBypassPoisonedLocalDNS(t *testing.T) {
	const domain = "subscription.example.test"
	srv, roots := newDomainTLSServer(t, domain, func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/redirect-local") {
			http.Redirect(w, r, "https://127.0.0.1:9090/clash-secret", http.StatusFound)
			return
		}
		if strings.HasPrefix(r.URL.Path, "/redirect-lan") {
			http.Redirect(w, r, "https://router.lan/admin", http.StatusFound)
			return
		}
		_, _ = w.Write([]byte("vless://via-third-party-proxy"))
	})
	backendAddr := srv.Listener.Addr().String()

	// 1. HTTP CONNECT proxy succeeds even when local DNS is poisoned to 127.0.0.1.
	var connectTargets []string
	httpProxyURL := startHTTPConnectProxy(t, backendAddr, &connectTargets)
	httpFetcher := NewWithOptions(Options{
		Lookup:      lookupAll("127.0.0.1"),
		SystemProxy: func(*http.Request) (*url.URL, error) { return httpProxyURL, nil },
		rootCAs:     roots,
	})
	body, err := httpFetcher.FetchSubscription(context.Background(), "https://"+domain+"/sub")
	if err != nil || string(body) != "vless://via-third-party-proxy" {
		t.Fatalf("HTTP proxy fetch failed: err=%v body=%q", err, string(body))
	}
	if len(connectTargets) != 1 || connectTargets[0] != domain+":443" {
		t.Fatalf("unexpected CONNECT targets: %v", connectTargets)
	}

	// 2. 302 redirects to 127.0.0.1 or .lan over system proxy are blocked immediately without fallback.
	for _, badPath := range []string{"/redirect-local", "/redirect-lan"} {
		if _, err := httpFetcher.FetchSubscription(context.Background(), "https://"+domain+badPath); !errors.Is(err, ErrTarget) {
			t.Fatalf("%s: want ErrTarget on proxy redirect escape, got %v", badPath, err)
		}
	}

	// 3. SOCKS5 proxy receives remote domain name (ATYP=0x03) without hitting poisoned 0.0.0.0 local DNS.
	var socksDomains []string
	socksProxyURL := startSOCKS5Proxy(t, backendAddr, &socksDomains)
	socksFetcher := NewWithOptions(Options{
		Lookup:      lookupAll("0.0.0.0"),
		SystemProxy: func(*http.Request) (*url.URL, error) { return socksProxyURL, nil },
		rootCAs:     roots,
	})
	body, err = socksFetcher.FetchSubscription(context.Background(), "https://"+domain+"/sub")
	if err != nil || string(body) != "vless://via-third-party-proxy" {
		t.Fatalf("SOCKS5 proxy fetch failed: err=%v body=%q", err, string(body))
	}
	if len(socksDomains) != 1 || socksDomains[0] != domain {
		t.Fatalf("unexpected SOCKS5 domains: %v", socksDomains)
	}
}

func TestZombieSystemProxyAutomaticallyFallsBackToDirect(t *testing.T) {
	// Allocate and immediately close a local port to simulate a dead/zombie system proxy residue.
	closedLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	deadProxyAddr := closedLn.Addr().String()
	_ = closedLn.Close()

	const domain = "subscription.example.test"
	srv, roots := newDomainTLSServer(t, domain, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("vless://direct-fallback-ok"))
	})
	backendAddr := srv.Listener.Addr().String()

	// Note: custom DialContext disables SystemProxy (isolated route contract), so to test real
	// zombie proxy -> direct fallback we route direct Lookup to 127.0.0.1? No, 127.0.0.1 is blocked;
	// instead let zombie HTTP proxy return 502 Bad Gateway (upstream proxy dead) while custom Lookup
	// fails or succeeds: wait — on macOS loopback only 127.0.0.1 is listening in unit tests without
	// DialContext, so let's verify fallback reaches direct Lookup!
	directLookupCalled := false
	f := NewWithOptions(Options{
		Lookup: func(context.Context, string) ([]netip.Addr, error) {
			directLookupCalled = true
			return []netip.Addr{netip.MustParseAddr("127.0.0.1")}, nil
		},
		SystemProxy: func(*http.Request) (*url.URL, error) {
			return &url.URL{Scheme: "http", Host: deadProxyAddr}, nil
		},
		rootCAs: roots,
	})
	_ = backendAddr
	_, err = f.FetchSubscription(context.Background(), "https://"+domain+"/sub")
	if !directLookupCalled {
		t.Fatal("zombie system proxy did not fall back to direct resolver")
	}
	if !errors.Is(err, ErrDNSPoisoned) {
		t.Fatalf("expected direct fallback outcome ErrDNSPoisoned, got %v", err)
	}
}
