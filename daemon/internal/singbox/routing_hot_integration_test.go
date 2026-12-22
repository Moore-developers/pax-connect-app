//go:build integration

package singbox

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

// Loopback only: no TUN, root, public network, system proxy or user configuration.
func TestRoutingHotUpdateKeepsExistingTCPAndRejectsNewMatch(t *testing.T) {
	echo, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = echo.Close() }()
	echoed := make(chan struct{})
	go func() {
		defer close(echoed)
		conn, err := echo.Accept()
		if err != nil {
			return
		}
		defer func() { _ = conn.Close() }()
		_, _ = io.Copy(conn, conn)
	}()
	portLease, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := portLease.Addr().(*net.TCPAddr).Port
	_ = portLease.Close()
	r := NewCoreRuntime(context.Background())
	defer r.Close()
	doc := map[string]any{
		"log":          map[string]any{"disabled": true},
		"experimental": map[string]any{"cache_file": map[string]any{"enabled": true, "path": filepath.Join(t.TempDir(), "cache.db")}},
		"outbounds":    []any{map[string]any{"type": "direct", "tag": "direct"}},
		"inbounds":     []any{map[string]any{"type": "mixed", "tag": "test-mixed", "listen": "127.0.0.1", "listen_port": port}},
		"route":        map[string]any{"final": "direct", "find_process": true, "rules": []any{}},
	}
	raw, _ := json.Marshal(doc)
	if err := r.Apply(string(raw)); err != nil {
		t.Fatal(err)
	}
	tunnel := func() (net.Conn, error) {
		conn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)), time.Second)
		if err != nil {
			return nil, err
		}
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err = fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", echo.Addr(), echo.Addr()); err != nil {
			_ = conn.Close()
			return nil, err
		}
		response, err := http.ReadResponse(bufio.NewReader(conn), &http.Request{Method: "CONNECT"})
		if err != nil {
			_ = conn.Close()
			return nil, err
		}
		if response.StatusCode != http.StatusOK {
			_ = conn.Close()
			return nil, fmt.Errorf("tunnel rejected: %d", response.StatusCode)
		}
		return conn, nil
	}
	conn, err := tunnel()
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = conn.Close() }()
	exchange := func(text string) {
		t.Helper()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err := io.WriteString(conn, text); err != nil {
			t.Fatal(err)
		}
		got := make([]byte, len(text))
		if _, err := io.ReadFull(conn, got); err != nil || string(got) != text {
			t.Fatal("existing stream interrupted", string(got), err)
		}
	}
	exchange("before")
	instance := r.current().Instance()
	doc["route"].(map[string]any)["rules"] = []any{map[string]any{"ip_cidr": []string{"127.0.0.1/32"}, "action": "reject"}}
	raw, _ = json.Marshal(doc)
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	if r.current().Instance() != instance {
		t.Fatal("instance restarted")
	}
	exchange("after")
	if blocked, err := tunnel(); err == nil {
		// mixed may acknowledge CONNECT before routing. Actual echoed payload, rather
		// than HTTP 200, is the evidence of a working destination connection.
		_ = blocked.SetDeadline(time.Now().Add(2 * time.Second))
		_, writeErr := io.WriteString(blocked, "blocked")
		got := make([]byte, 7)
		_, readErr := io.ReadFull(blocked, got)
		_ = blocked.Close()
		if writeErr == nil && readErr == nil && string(got) == "blocked" {
			t.Fatal("new connection bypassed updated reject rule")
		}
	}
	_ = conn.Close()
	select {
	case <-echoed:
	case <-time.After(time.Second):
		t.Fatal("echo worker did not drain")
	}
}

func TestRoutingHotUpdateClosesRemovedFixedRouteConnectionsWithoutDisruptingOthers(t *testing.T) {
	startEcho := func() (net.Listener, int) {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = ln.Close() })
		go func() {
			for {
				conn, err := ln.Accept()
				if err != nil {
					return
				}
				go func(c net.Conn) {
					defer func() { _ = c.Close() }()
					_, _ = io.Copy(c, c)
				}(conn)
			}
		}()
		return ln, ln.Addr().(*net.TCPAddr).Port
	}
	echoA1, portA1 := startEcho()
	echoA2, portA2 := startEcho()
	echoDirect, _ := startEcho()

	portLease, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	mixedPort := portLease.Addr().(*net.TCPAddr).Port
	_ = portLease.Close()

	labelA1 := `{"Package":"优先规则","Method":"domain","Target":"a1.fixed.test","FixedRouteName":"Fixed A"}`
	labelA2 := `{"Package":"优先规则","Method":"domain","Target":"a2.fixed.test","FixedRouteName":"Fixed A"}`
	ruleA1 := map[string]any{"port": []int{portA1}, "outbound": "fixed-a"}
	ruleA2 := map[string]any{"port": []int{portA2}, "outbound": "fixed-a"}

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	doc := map[string]any{
		"log":          map[string]any{"disabled": true},
		"experimental": map[string]any{"cache_file": map[string]any{"enabled": true, "path": filepath.Join(t.TempDir(), "cache.db")}},
		"outbounds": []any{
			map[string]any{"type": "direct", "tag": "direct"},
			map[string]any{"type": "direct", "tag": "fixed-a"},
		},
		"inbounds": []any{map[string]any{"type": "mixed", "tag": "test-mixed", "listen": "127.0.0.1", "listen_port": mixedPort}},
		"route":    map[string]any{"final": "direct", "find_process": true, "rules": []any{ruleA1, ruleA2}},
	}
	raw, _ := json.Marshal(doc)
	r.SetRoutingSources([]string{labelA1, labelA2})
	if err := r.Apply(string(raw)); err != nil {
		t.Fatal(err)
	}

	dialTunnel := func(addr net.Addr) net.Conn {
		t.Helper()
		conn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(mixedPort)), time.Second)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = conn.Close() })
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err = fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", addr, addr); err != nil {
			t.Fatal(err)
		}
		resp, err := http.ReadResponse(bufio.NewReader(conn), &http.Request{Method: "CONNECT"})
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("tunnel %s failed: resp=%v err=%v", addr, resp, err)
		}
		return conn
	}
	assertEcho := func(name string, conn net.Conn, text string) {
		t.Helper()
		_ = conn.SetDeadline(time.Now().Add(time.Second))
		if _, err := io.WriteString(conn, text); err != nil {
			t.Fatalf("%s write failed: %v", name, err)
		}
		got := make([]byte, len(text))
		if _, err := io.ReadFull(conn, got); err != nil || string(got) != text {
			t.Fatalf("%s echo failed: got=%q err=%v", name, got, err)
		}
	}
	assertClosed := func(name string, conn net.Conn) {
		t.Helper()
		_ = conn.SetDeadline(time.Now().Add(time.Second))
		buf := make([]byte, 1)
		n, err := conn.Read(buf)
		if err == nil || n > 0 {
			t.Fatalf("%s expected closed connection, read n=%d err=%v", name, n, err)
		}
		if ne, ok := err.(net.Error); ok && ne.Timeout() {
			t.Fatalf("%s connection was not closed (timed out waiting for EOF): %v", name, err)
		}
	}

	connA1 := dialTunnel(echoA1.Addr())
	connA2 := dialTunnel(echoA2.Addr())
	connDirect := dialTunnel(echoDirect.Addr())
	assertEcho("connA1", connA1, "init")
	assertEcho("connA2", connA2, "init")
	assertEcho("connDirect", connDirect, "init")

	// Hot update 0: renaming FixedRouteName must NOT close active fixed connections.
	renamedA1 := `{"Package":"优先规则","Method":"domain","Target":"a1.fixed.test","FixedRouteName":"Fixed A Renamed"}`
	renamedA2 := `{"Package":"优先规则","Method":"domain","Target":"a2.fixed.test","FixedRouteName":"Fixed A Renamed"}`
	r.SetRoutingSources([]string{renamedA1, renamedA2})
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	assertEcho("connA1", connA1, "renamed")
	assertEcho("connA2", connA2, "renamed")
	assertEcho("connDirect", connDirect, "renamed")

	// Hot update 1: remove ruleA1 only; sibling ruleA2 (same tag) and direct must survive.
	doc["route"].(map[string]any)["rules"] = []any{ruleA2}
	raw, _ = json.Marshal(doc)
	r.SetRoutingSources([]string{renamedA2})
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	assertClosed("connA1", connA1)
	assertEcho("connA2", connA2, "step1")
	assertEcho("connDirect", connDirect, "step1")

	// Hot update 2: remove ruleA2 as well; direct must still survive.
	doc["route"].(map[string]any)["rules"] = []any{}
	raw, _ = json.Marshal(doc)
	r.SetRoutingSources(nil)
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	assertClosed("connA2", connA2)
	assertEcho("connDirect", connDirect, "step2")
}

func TestRoutingHotUpdateAddedFixedRuleClosesOnlyMatchingConnections(t *testing.T) {
	startEcho := func() (net.Listener, int) {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = ln.Close() })
		go func() {
			for {
				conn, err := ln.Accept()
				if err != nil {
					return
				}
				go func(c net.Conn) {
					defer func() { _ = c.Close() }()
					_, _ = io.Copy(c, c)
				}(conn)
			}
		}()
		return ln, ln.Addr().(*net.TCPAddr).Port
	}
	echoTarget, portTarget := startEcho()
	echoOther, _ := startEcho()

	portLease, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	mixedPort := portLease.Addr().(*net.TCPAddr).Port
	_ = portLease.Close()

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	doc := map[string]any{
		"log":          map[string]any{"disabled": true},
		"experimental": map[string]any{"cache_file": map[string]any{"enabled": true, "path": filepath.Join(t.TempDir(), "cache.db")}},
		"outbounds": []any{
			map[string]any{"type": "direct", "tag": "direct"},
			map[string]any{"type": "direct", "tag": "fixed-a"},
		},
		"inbounds": []any{map[string]any{"type": "mixed", "tag": "test-mixed", "listen": "127.0.0.1", "listen_port": mixedPort}},
		"route":    map[string]any{"final": "direct", "find_process": true, "rules": []any{}},
	}
	raw, _ := json.Marshal(doc)
	if err := r.Apply(string(raw)); err != nil {
		t.Fatal(err)
	}

	dialTunnel := func(addr net.Addr) net.Conn {
		t.Helper()
		conn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(mixedPort)), time.Second)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = conn.Close() })
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err = fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", addr, addr); err != nil {
			t.Fatal(err)
		}
		resp, err := http.ReadResponse(bufio.NewReader(conn), &http.Request{Method: "CONNECT"})
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("tunnel %s failed: resp=%v err=%v", addr, resp, err)
		}
		return conn
	}
	assertEcho := func(name string, conn net.Conn, text string) {
		t.Helper()
		_ = conn.SetDeadline(time.Now().Add(time.Second))
		if _, err := io.WriteString(conn, text); err != nil {
			t.Fatalf("%s write failed: %v", name, err)
		}
		got := make([]byte, len(text))
		if _, err := io.ReadFull(conn, got); err != nil || string(got) != text {
			t.Fatalf("%s echo failed: got=%q err=%v", name, got, err)
		}
	}
	assertClosed := func(name string, conn net.Conn) {
		t.Helper()
		_ = conn.SetDeadline(time.Now().Add(time.Second))
		buf := make([]byte, 1)
		n, err := conn.Read(buf)
		if err == nil || n > 0 {
			t.Fatalf("%s expected closed connection, read n=%d err=%v", name, n, err)
		}
		if ne, ok := err.(net.Error); ok && ne.Timeout() {
			t.Fatalf("%s connection was not closed (timed out waiting for EOF): %v", name, err)
		}
	}

	connTarget := dialTunnel(echoTarget.Addr())
	connOther := dialTunnel(echoOther.Addr())
	assertEcho("connTarget", connTarget, "init")
	assertEcho("connOther", connOther, "init")

	doc["route"].(map[string]any)["rules"] = []any{map[string]any{"port": []int{portTarget}, "outbound": "fixed-a"}}
	raw, _ = json.Marshal(doc)
	r.SetRoutingSources([]string{`{"Package":"优先规则","Method":"port","Target":"target","FixedRouteName":"Fixed A"}`})
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	assertClosed("connTarget", connTarget)
	assertEcho("connOther", connOther, "after-add")
}

func TestRoutingHotUpdateUserBlockAndDirectRulesCloseMatchingConnections(t *testing.T) {
	startEcho := func() (net.Listener, int) {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = ln.Close() })
		go func() {
			for {
				conn, err := ln.Accept()
				if err != nil {
					return
				}
				go func(c net.Conn) {
					defer func() { _ = c.Close() }()
					_, _ = io.Copy(c, c)
				}(conn)
			}
		}()
		return ln, ln.Addr().(*net.TCPAddr).Port
	}
	echoTarget, portTarget := startEcho()
	echoOther, _ := startEcho()

	portLease, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	mixedPort := portLease.Addr().(*net.TCPAddr).Port
	_ = portLease.Close()

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	doc := map[string]any{
		"log":          map[string]any{"disabled": true},
		"experimental": map[string]any{"cache_file": map[string]any{"enabled": true, "path": filepath.Join(t.TempDir(), "cache.db")}},
		"outbounds":    []any{map[string]any{"type": "direct", "tag": "direct"}},
		"inbounds":     []any{map[string]any{"type": "mixed", "tag": "test-mixed", "listen": "127.0.0.1", "listen_port": mixedPort}},
		"route":        map[string]any{"final": "direct", "find_process": true, "rules": []any{}},
	}
	raw, _ := json.Marshal(doc)
	if err := r.Apply(string(raw)); err != nil {
		t.Fatal(err)
	}

	dialTunnel := func(addr net.Addr) net.Conn {
		t.Helper()
		conn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(mixedPort)), time.Second)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = conn.Close() })
		_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err = fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", addr, addr); err != nil {
			t.Fatal(err)
		}
		resp, err := http.ReadResponse(bufio.NewReader(conn), &http.Request{Method: "CONNECT"})
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("tunnel %s failed: resp=%v err=%v", addr, resp, err)
		}
		return conn
	}
	assertEcho := func(name string, conn net.Conn, text string) {
		t.Helper()
		_ = conn.SetDeadline(time.Now().Add(time.Second))
		if _, err := io.WriteString(conn, text); err != nil {
			t.Fatalf("%s write failed: %v", name, err)
		}
		got := make([]byte, len(text))
		if _, err := io.ReadFull(conn, got); err != nil || string(got) != text {
			t.Fatalf("%s echo failed: got=%q err=%v", name, got, err)
		}
	}
	assertClosed := func(name string, conn net.Conn) {
		t.Helper()
		_ = conn.SetDeadline(time.Now().Add(time.Second))
		buf := make([]byte, 1)
		n, err := conn.Read(buf)
		if err == nil || n > 0 {
			t.Fatalf("%s expected closed connection, read n=%d err=%v", name, n, err)
		}
		if ne, ok := err.(net.Error); ok && ne.Timeout() {
			t.Fatalf("%s connection was not closed (timed out waiting for EOF): %v", name, err)
		}
	}

	userLabel := `{"Package":"优先规则","Method":"application","Target":"com.example.target"}`

	// Scenario 1: direct (default) -> user block rule.
	connTarget := dialTunnel(echoTarget.Addr())
	connOther := dialTunnel(echoOther.Addr())
	assertEcho("connTarget", connTarget, "init")
	assertEcho("connOther", connOther, "init")

	doc["route"].(map[string]any)["rules"] = []any{map[string]any{"port": []int{portTarget}, "action": "reject"}}
	raw, _ = json.Marshal(doc)
	r.SetRoutingSources([]string{userLabel})
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	assertClosed("connTarget", connTarget)
	assertEcho("connOther", connOther, "after-block")

	// Scenario 2: user direct rule -> changed to user block rule.
	doc["route"].(map[string]any)["rules"] = []any{map[string]any{"port": []int{portTarget}, "outbound": "direct"}}
	raw, _ = json.Marshal(doc)
	r.SetRoutingSources([]string{userLabel})
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	connDirectTarget := dialTunnel(echoTarget.Addr())
	assertEcho("connDirectTarget", connDirectTarget, "direct")
	assertEcho("connOther", connOther, "still-open")

	doc["route"].(map[string]any)["rules"] = []any{map[string]any{"port": []int{portTarget}, "action": "reject"}}
	raw, _ = json.Marshal(doc)
	r.SetRoutingSources([]string{userLabel})
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	assertClosed("connDirectTarget", connDirectTarget)
	assertEcho("connOther", connOther, "after-direct-to-block")

	// Scenario 3: user direct rule removed.
	doc["route"].(map[string]any)["rules"] = []any{map[string]any{"port": []int{portTarget}, "outbound": "direct"}}
	raw, _ = json.Marshal(doc)
	r.SetRoutingSources([]string{userLabel})
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	connDirectTarget2 := dialTunnel(echoTarget.Addr())
	assertEcho("connDirectTarget2", connDirectTarget2, "direct2")

	doc["route"].(map[string]any)["rules"] = []any{}
	raw, _ = json.Marshal(doc)
	r.SetRoutingSources(nil)
	if err := r.UpdateRouting(context.Background(), string(raw)); err != nil {
		t.Fatal(err)
	}
	assertClosed("connDirectTarget2", connDirectTarget2)
	assertEcho("connOther", connOther, "after-remove-direct")
}
