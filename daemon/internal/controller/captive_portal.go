package controller

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
	"pax-connect/daemon/internal/telemetry"
)

const captivePortalProbeURL = "http://captive.apple.com/hotspot-detect.html"

// detectCaptivePortal probes Apple's captive portal endpoint directly over the
// physical interface (bypassing TUN/proxy). Returns true only on affirmative
// portal interception (3xx redirect or non-Success 200 response).
func detectCaptivePortal(ctx context.Context, physical network.Physical) bool {
	if physical.Name == "" || physical.Index <= 0 {
		return false
	}
	probeCtx, cancel := context.WithTimeout(ctx, 1500*time.Millisecond)
	defer cancel()
	client, cleanup := network.PhysicalClient(physical, "4")
	defer cleanup()
	req, err := http.NewRequestWithContext(probeCtx, http.MethodGet, captivePortalProbeURL, nil)
	if err != nil {
		return false
	}
	req.Header.Set("User-Agent", "CaptiveNetworkSupport/1.0 wispr")
	resp, err := client.Do(req)
	if err != nil {
		return false
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode >= 300 && resp.StatusCode < 400 {
		return true
	}
	if resp.StatusCode == http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return !strings.Contains(string(body), "Success")
	}
	return false
}

func (c *Controller) checkCaptivePortalOnFailure() bool {
	p := c.proxy
	r := c.ensureReconciler()
	if c.physical == nil || r.captiveCheck == nil || r.captiveBypass {
		return false
	}
	sample, _ := c.physical.localSnapshot()
	if !sample.valid || r.captiveCheckedGen == sample.generation {
		return false
	}
	r.captiveCheckedGen = sample.generation
	if !r.captiveCheck(p.lifetime, sample.physical) {
		return false
	}
	// Captive portal detected: temporarily release TUN so the user can complete
	// Wi-Fi web authentication without DNS/TUN deadlock, keeping desired == true.
	if c.coreSession != nil {
		clearCtx, cancel := context.WithTimeout(p.lifetime, 3*time.Second)
		_ = c.coreSession.Clear(clearCtx)
		cancel()
	}
	r.captiveBypass = true
	r.retryAt = time.Time{}
	c.mu.Lock()
	if check := c.current.CurrentPathCheck; check != nil {
		check.State = "waiting_network"
		check.Cause = "captive_portal"
		c.publishCurrentPathLocked()
	}
	c.mu.Unlock()
	telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "captive_portal", Phase: "bypass", Code: "detected", Success: true})
	c.enqueueHistoryEvent(config.HistoryEvent{
		ID: fmt.Sprintf("captive:bypass:%d", time.Now().UnixNano()), At: time.Now(),
		Kind: "captive_portal", Title: "检测到公共网络认证，已临时放行", Source: "Pax", Level: "info",
		System: &config.SystemEvent{
			Type: "runtime.captive_portal", Name: "公共网络认证放行",
			Category: config.EventCategory{Key: "runtime", Name: "网络与后台", Symbol: "network"},
			Result:   "completed",
		},
	})
	return true
}

func (c *Controller) tickCaptivePortalRecovery() {
	p := c.proxy
	r := c.ensureReconciler()
	if !r.captiveBypass || c.physical == nil || r.captiveCheck == nil {
		return
	}
	sample, _ := c.physical.localSnapshot()
	if !sample.valid {
		return
	}
	if r.captiveCheck(p.lifetime, sample.physical) {
		return
	}
	// Portal authentication completed! Immediately re-engage TUN/proxy.
	r.captiveBypass = false
	r.consecutiveFailures = 0
	r.backoffStep = 0
	if c.hotRebuildCurrentRoute() {
		telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "captive_portal", Phase: "restore", Code: "ok", Success: true})
		c.beginPathCheck("", "captive_cleared", false, time.Now())
	} else {
		r.retryAt = time.Now().Add(time.Second)
	}
}
