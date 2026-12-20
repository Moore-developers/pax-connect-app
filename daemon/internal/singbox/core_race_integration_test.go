//go:build integration && with_clash_api

package singbox

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	"pax-connect/daemon/internal/config"
)

// httpForwardSocksNode runs a minimal SOCKS5 server that forwards TCP traffic
// to the requested destination after an optional startup delay.
func httpForwardSocksNode(t *testing.T, delay time.Duration) string {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	var conns sync.Map
	wg.Add(1)
	go func() {
		defer wg.Done()
		for {
			c, err := listener.Accept()
			if err != nil {
				return
			}
			conns.Store(c, true)
			wg.Add(1)
			go func() {
				defer wg.Done()
				defer conns.Delete(c)
				defer func() { _ = c.Close() }()
				_ = c.SetDeadline(time.Now().Add(5 * time.Second))
				if delay > 0 {
					time.Sleep(delay)
				}
				hdr := make([]byte, 2)
				if _, err := io.ReadFull(c, hdr); err != nil {
					return
				}
				methods := make([]byte, int(hdr[1]))
				if _, err := io.ReadFull(c, methods); err != nil {
					return
				}
				if _, err := c.Write([]byte{5, 0}); err != nil {
					return
				}
				req := make([]byte, 4)
				if _, err := io.ReadFull(c, req); err != nil {
					return
				}
				var host string
				switch req[3] {
				case 1:
					addr := make([]byte, 4)
					if _, err := io.ReadFull(c, addr); err != nil {
						return
					}
					host = net.IP(addr).String()
				case 3:
					var l [1]byte
					if _, err := io.ReadFull(c, l[:]); err != nil {
						return
					}
					name := make([]byte, int(l[0]))
					if _, err := io.ReadFull(c, name); err != nil {
						return
					}
					host = string(name)
				default:
					return
				}
				var pb [2]byte
				if _, err := io.ReadFull(c, pb[:]); err != nil {
					return
				}
				port := int(pb[0])<<8 | int(pb[1])
				up, err := net.DialTimeout("tcp", fmt.Sprintf("%s:%d", host, port), time.Second)
				if err != nil {
					return
				}
				defer func() { _ = up.Close() }()
				if _, err := c.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, 0, 0}); err != nil {
					return
				}
				go func() {
					_, _ = io.Copy(up, c)
					_ = up.Close()
				}()
				_, _ = io.Copy(c, up)
			}()
		}
	}()
	t.Cleanup(func() {
		_ = listener.Close()
		conns.Range(func(k, _ any) bool { _ = k.(net.Conn).Close(); return true })
		wg.Wait()
	})
	return listener.Addr().String()
}

func TestCoreRaceCandidatesFirstHealthyWinsAndCancelsLosers(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer srv.Close()

	deadPort := freeLoopbackPort(t) // nothing listening -> immediate ECONNREFUSED
	slowAddr := httpForwardSocksNode(t, 600*time.Millisecond)
	fastAddr := httpForwardSocksNode(t, 0)
	in := freeLoopbackPort(t)

	profile := fmt.Sprintf(`{"experimental":{"clash_api":{},"cache_file":{"path":%q}},"inbounds":[{"type":"mixed","tag":"mixed","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"selector","tag":"proxy","outbounds":["dead","slow","fast"],"default":"dead"},{"type":"socks","tag":"dead","server":"127.0.0.1","server_port":%d},{"type":"socks","tag":"slow","server":"127.0.0.1","server_port":%s},{"type":"socks","tag":"fast","server":"127.0.0.1","server_port":%s},{"type":"direct","tag":"direct"}],"route":{"final":"proxy"}}`,
		filepath.Join(t.TempDir(), "cache.db"), in, deadPort, mustNodePort(t, slowAddr), mustNodePort(t, fastAddr))

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	r.pathTarget = srv.URL
	if err := r.Apply(profile); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = r.Clear() }()

	started := time.Now()
	res, err := r.RaceCandidates(context.Background(), []string{"dead", "slow", "fast"})
	elapsed := time.Since(started)
	if err != nil {
		t.Fatalf("RaceCandidates error: %v", err)
	}
	if res.WinningTag != "fast" {
		t.Fatalf("WinningTag=%q, want fast (failed=%v errors=%v)", res.WinningTag, res.FailedTags, res.PerTagError)
	}
	if res.Probed != 3 {
		t.Fatalf("Probed=%d, want 3", res.Probed)
	}
	if elapsed >= 450*time.Millisecond {
		t.Fatalf("RaceCandidates took %v, expected First-Healthy-Wins < 450ms (slow node is 600ms)", elapsed)
	}
}

type stubResetTransport struct {
	adapter.DNSTransport
	resets atomic.Int32
}

func (s *stubResetTransport) Reset() { s.resets.Add(1) }
func (s *stubResetTransport) Exchange(context.Context, *dns.Msg) (*dns.Msg, error) {
	return nil, nil
}

func TestCoreSelectRouteResetsOnlyProxyDNSPools(t *testing.T) {
	nodeA, nodeB := selectorNode(t, "A"), selectorNode(t, "B")
	in := freeLoopbackPort(t)
	profile := fmt.Sprintf(`{"experimental":{"clash_api":{},"cache_file":{"path":%q}},"inbounds":[{"type":"mixed","tag":"mixed","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"selector","tag":"proxy","outbounds":["A","B"],"default":"A"},{"type":"socks","tag":"A","server":"127.0.0.1","server_port":%s},{"type":"socks","tag":"B","server":"127.0.0.1","server_port":%s},{"type":"direct","tag":"direct"}],"route":{"final":"proxy"}}`,
		filepath.Join(t.TempDir(), "cache.db"), in, mustNodePort(t, nodeA), mustNodePort(t, nodeB))

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	if err := r.Apply(profile); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = r.Clear() }()

	proxyPrimary, proxyBackup := &stubResetTransport{}, &stubResetTransport{}
	overseas := &encryptedPool{pool: "overseas", outbound: "proxy", primary: proxyPrimary, backup: proxyBackup, primaryRetry: time.Now().Add(time.Minute)}
	r.proxyDNS.add(overseas)

	domPrimary, domBackup := &stubResetTransport{}, &stubResetTransport{}
	domestic := &encryptedPool{pool: "domestic", outbound: "direct", primary: domPrimary, backup: domBackup, primaryRetry: time.Now().Add(time.Minute)}
	r.proxyDNS.add(domestic)

	envBefore := overseas.Environment()
	if _, _, err := r.SelectRoute(context.Background(), "A", "B"); err != nil {
		t.Fatal(err)
	}
	if proxyPrimary.resets.Load() != 1 || proxyBackup.resets.Load() != 1 {
		t.Fatalf("overseas proxy DNS pool not reset on SelectRoute: primary=%d backup=%d", proxyPrimary.resets.Load(), proxyBackup.resets.Load())
	}
	if domPrimary.resets.Load() != 0 || domBackup.resets.Load() != 0 {
		t.Fatalf("domestic direct DNS pool must NOT be reset on SelectRoute")
	}
	if envAfter := overseas.Environment(); envAfter[1] == envBefore[1] {
		t.Fatalf("overseas pool environment did not advance: %v -> %v", envBefore, envAfter)
	}
	overseas.mu.Lock()
	retryCleared := overseas.primaryRetry.IsZero()
	overseas.mu.Unlock()
	if !retryCleared {
		t.Fatal("overseas pool primaryRetry cooldown was not cleared on SelectRoute")
	}

	// ResetNetworkState (e.g. Wi-Fi reconnect) MUST reset BOTH domestic and overseas pools.
	if err := r.ResetNetworkState(context.Background(), "network_return", true); err != nil {
		t.Fatal(err)
	}
	if domPrimary.resets.Load() != 1 || domBackup.resets.Load() != 1 {
		t.Fatalf("domestic DNS pool not reset on ResetNetworkState: primary=%d backup=%d", domPrimary.resets.Load(), domBackup.resets.Load())
	}
	domestic.mu.Lock()
	domRetryCleared := domestic.primaryRetry.IsZero()
	domestic.mu.Unlock()
	if !domRetryCleared {
		t.Fatal("domestic pool primaryRetry cooldown was not cleared on ResetNetworkState")
	}
}

func TestCoreCurrentPathClassifiesProxy502AsDialFailure(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer srv.Close()

	deadPort := freeLoopbackPort(t) // nothing listening -> mixed HTTP proxy returns 502 Bad Gateway
	in := freeLoopbackPort(t)
	profile := fmt.Sprintf(`{"experimental":{"clash_api":{},"cache_file":{"path":%q}},"inbounds":[{"type":"mixed","tag":"mixed","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"selector","tag":"proxy","outbounds":["dead"],"default":"dead"},{"type":"socks","tag":"dead","server":"127.0.0.1","server_port":%d},{"type":"direct","tag":"direct"}],"route":{"final":"proxy"}}`,
		filepath.Join(t.TempDir(), "cache.db"), in, deadPort)

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	r.pathTarget = srv.URL
	if err := r.Apply(profile); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = r.Clear() }()

	sess, ver := r.CurrentPathIdentity()
	run, err := r.PrepareCurrentPath(context.Background(), config.CurrentPathRequest{
		CheckID:         "c-502",
		ExpectedTag:     "dead",
		ExpectedSession: sess,
		ExpectedVersion: ver,
	})
	if err != nil {
		t.Fatal(err)
	}
	res := run(context.Background())
	if res.State != "failed" || res.Cause != "proxy_dial_failed" {
		t.Fatalf("got state=%q cause=%q, want failed/proxy_dial_failed (not inconclusive/target_http_unexpected)", res.State, res.Cause)
	}
}

func TestCoreBlackholeDirectHealthyEscalatesWithoutNukingProbe(t *testing.T) {
	nodeA := selectorNode(t, "A")
	in := freeLoopbackPort(t)
	profile := fmt.Sprintf(`{"experimental":{"clash_api":{},"cache_file":{"path":%q}},"inbounds":[{"type":"mixed","tag":"mixed","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"selector","tag":"proxy","outbounds":["A"],"default":"A"},{"type":"socks","tag":"A","server":"127.0.0.1","server_port":%s},{"type":"direct","tag":"direct"}],"route":{"final":"proxy"}}`,
		filepath.Join(t.TempDir(), "cache.db"), in, mustNodePort(t, nodeA))

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	if err := r.Apply(profile); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = r.Clear() }()

	type bhEvent struct {
		tag           string
		directHealthy bool
	}
	got := make(chan bhEvent, 1)
	r.SetBlackholeHandler(func(tag string, directHealthy bool) {
		got <- bhEvent{tag: tag, directHealthy: directHealthy}
	})

	// Simulate healthy direct traffic + 3 rapid proxy dial failures.
	r.observations.lastDirectSuccessNS.Store(time.Now().UnixNano())
	now := time.Now()
	r.blackhole.recordFailure(now)
	r.blackhole.recordFailure(now.Add(10 * time.Millisecond))
	r.blackhole.recordFailure(now.Add(20 * time.Millisecond))

	resetsBefore := r.RecoveryResetCount()
	pathVerBefore := r.pathVersion.Load()
	r.Maintain(context.Background())

	select {
	case ev := <-got:
		if ev.tag != "A" || !ev.directHealthy {
			t.Fatalf("got blackhole event %+v, want {tag:A directHealthy:true}", ev)
		}
	case <-time.After(time.Second):
		t.Fatal("timed out waiting for decoupled blackhole callback")
	}
	if r.RecoveryResetCount() != resetsBefore {
		t.Fatalf("proxy-only blackhole executed full ResetNetworkState (%d -> %d)", resetsBefore, r.RecoveryResetCount())
	}
	if r.pathVersion.Load() != pathVerBefore {
		t.Fatalf("proxy-only blackhole bumped pathVersion and killed in-flight probes (%d -> %d)", pathVerBefore, r.pathVersion.Load())
	}
}
