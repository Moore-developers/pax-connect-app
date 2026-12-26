package singbox

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"math/big"
	"net"
	"net/http"
	"syscall"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/ws"
	"pax-connect/daemon/internal/measurement"
)

type failingExitOutbound struct {
	adapter.Outbound
	failure error
}

func (o failingExitOutbound) DialContext(context.Context, string, M.Socksaddr) (net.Conn, error) {
	return nil, o.failure
}

func TestExitNativeDialRetainsSanitizedNodeStage(t *testing.T) {
	for _, fixture := range []struct {
		failure error
		code    string
	}{
		{syscall.ECONNRESET, "node_connection_reset"},
		{ws.StatusError(403), "node_ws_handshake_failed"},
	} {
		value, code, _ := measureExit(context.Background(), failingExitOutbound{failure: fixture.failure}, measurement.NewExitLookup(), "fixture")
		if value != nil || code != fixture.code {
			t.Fatal("native node failure became exit service error", code, fixture.code)
		}
	}
}

func TestParseTraceResponseAndDualStackSelfLoopGuard(t *testing.T) {
	ip, loc := parseTraceResponse([]byte("fl=123\nip=203.0.113.10\nloc=us\n"))
	if ip != "203.0.113.10" || loc != "US" {
		t.Fatalf("unexpected trace parse: ip=%q loc=%q", ip, loc)
	}
	for _, body := range []string{"ip=192.168.1.1\nloc=US\n", "ip=203.0.113.10\nloc=XX\n", "ip=203.0.113.10\nloc=T1\n"} {
		ip, loc = parseTraceResponse([]byte(body))
		if body == "ip=192.168.1.1\nloc=US\n" && ip != "" {
			t.Fatalf("expected private IP rejected, got %q", ip)
		}
		if body != "ip=192.168.1.1\nloc=US\n" && loc != "" {
			t.Fatalf("expected reserved country rejected, got %q", loc)
		}
	}
	v4, v6, ip, loc := probeDualStackTrace(context.Background(), failingExitOutbound{failure: syscall.ECONNREFUSED})
	if v4 != "" || v6 != "" || ip != "" || loc != "" {
		t.Fatalf("expected self-loop guard to clear both families, got v4=%q v6=%q ip=%q loc=%q", v4, v6, ip, loc)
	}
}

type pipeExitOutbound struct {
	adapter.Outbound
	dial func() net.Conn
}

func (o pipeExitOutbound) DialContext(context.Context, string, M.Socksaddr) (net.Conn, error) {
	return o.dial(), nil
}

func TestProbeFamilyTraceOmitsSNIAndEnforcesEchoedFamily(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses:  []net.IP{net.ParseIP("1.1.1.1"), net.ParseIP("2606:4700:4700::1111")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AddCert(cert)

	for _, tc := range []struct {
		name        string
		literalAddr string
		body        string
		wantSupport string
	}{
		{"v6 literal echoing v4 is unsupported", familyProbeV6Addr, "ip=203.0.113.10\nloc=US\n", "unsupported"},
		{"v6 literal echoing v6 is supported", familyProbeV6Addr, "ip=2606:4700:4700::abcd\nloc=US\n", "supported"},
		{"v4 literal echoing v4 is supported", familyProbeV4Addr, "ip=203.0.113.10\nloc=US\n", "supported"},
		{"v4 literal echoing v6 is unsupported", familyProbeV4Addr, "ip=2606:4700:4700::abcd\nloc=US\n", "unsupported"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var gotSNI string
			var gotHost string
			tlsCfg := &tls.Config{
				Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}},
				GetConfigForClient: func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
					gotSNI = hello.ServerName
					return nil, nil
				},
			}
			ln, err := net.Listen("tcp", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			defer ln.Close()
			srv := &http.Server{
				Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					gotHost = r.Host
					w.WriteHeader(http.StatusOK)
					_, _ = w.Write([]byte(tc.body))
				}),
			}
			go func() { _ = srv.Serve(tls.NewListener(ln, tlsCfg)) }()
			defer srv.Close()

			out := pipeExitOutbound{dial: func() net.Conn {
				c, err := net.Dial("tcp", ln.Addr().String())
				if err != nil {
					t.Error(err)
				}
				return c
			}}
			support, _, _ := probeFamilyTraceWithRoots(context.Background(), out, tc.literalAddr, roots)
			if support != tc.wantSupport {
				t.Fatalf("got support=%q want %q", support, tc.wantSupport)
			}
			if gotSNI != "" {
				t.Fatalf("expected empty TLS SNI for IP-literal probe, got %q", gotSNI)
			}
			if gotHost != familyProbeHost {
				t.Fatalf("expected HTTP Host %q, got %q", familyProbeHost, gotHost)
			}
		})
	}
}
