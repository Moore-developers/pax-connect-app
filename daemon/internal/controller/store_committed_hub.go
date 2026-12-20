package controller

import (
	"encoding/json"
	"fmt"
	"sync"
	"sync/atomic"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/ipc"
)

// storeCommittedHub tracks active engine.sock raw-frame clients and pushes:
//   - 16-byte StoreCommitted frames (401) whenever pax-engine commits a SQLite WAL batch
//     or catalog update, eliminating OS kqueue -wal file-watching overhead on the Swift UI.
//   - compact JSON UserAlert frames (402) for PaxMenuAgent's thin notification relay.
type storeCommittedHub struct {
	mu            sync.Mutex
	conns         map[*ipc.FrameConn]struct{}
	lastRoutesRev atomic.Uint64
}

// UserAlert is the compact JSON payload pushed via DaemonMsgUserAlert (402).
type UserAlert struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	Body  string `json:"body"`
}

func (c *Controller) registerFrameConn(fc *ipc.FrameConn) {
	if c == nil || fc == nil {
		return
	}
	c.frameHub.mu.Lock()
	if c.frameHub.conns == nil {
		c.frameHub.conns = make(map[*ipc.FrameConn]struct{})
	}
	c.frameHub.conns[fc] = struct{}{}
	c.frameHub.mu.Unlock()
}

func (c *Controller) unregisterFrameConn(fc *ipc.FrameConn) {
	if c == nil || fc == nil {
		return
	}
	c.frameHub.mu.Lock()
	delete(c.frameHub.conns, fc)
	c.frameHub.mu.Unlock()
}

func (c *Controller) snapshotFrameConns() []*ipc.FrameConn {
	c.frameHub.mu.Lock()
	n := len(c.frameHub.conns)
	if n == 0 {
		c.frameHub.mu.Unlock()
		return nil
	}
	targets := make([]*ipc.FrameConn, 0, n)
	for fc := range c.frameHub.conns {
		targets = append(targets, fc)
	}
	c.frameHub.mu.Unlock()
	return targets
}

func (c *Controller) hasExplicitHiddenViews() bool {
	if c == nil {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.subscribers) > 0 && c.views != nil && len(c.views) == 0
}

// BroadcastStoreCommitted pushes a 16-byte StoreCommitted frame to all connected
// engine.sock clients. Zero allocations and zero syscalls when no client is connected
// or when the App explicitly reported zero visible views (window closed) for non-route domains.
func (c *Controller) BroadcastStoreCommitted(domainMask uint32, revision uint64) {
	if c == nil || domainMask == 0 {
		return
	}
	if domainMask&ipc.StoreDomainRoutes == 0 && c.hasExplicitHiddenViews() {
		return
	}
	targets := c.snapshotFrameConns()
	if len(targets) == 0 {
		return
	}
	payload := ipc.EncodeStoreCommitted(domainMask, revision)
	for _, fc := range targets {
		_ = fc.SendPush(ipc.DaemonMsgStoreCommitted, payload)
	}
}

// maybeBroadcastRoutesCommitted deduplicates catalog revision changes under c.mu
// and broadcasts StoreDomainRoutes without holding c.mu during socket writes.
func (c *Controller) maybeBroadcastRoutesCommitted(revision uint64) {
	if c == nil || revision == 0 {
		return
	}
	for {
		prev := c.frameHub.lastRoutesRev.Load()
		if revision <= prev {
			return
		}
		if c.frameHub.lastRoutesRev.CompareAndSwap(prev, revision) {
			break
		}
	}
	targets := c.snapshotFrameConns()
	if len(targets) == 0 {
		return
	}
	payload := ipc.EncodeStoreCommitted(ipc.StoreDomainRoutes, revision)
	go func() {
		for _, fc := range targets {
			_ = fc.SendPush(ipc.DaemonMsgStoreCommitted, payload)
		}
	}()
}

// BroadcastLiveTrafficWake sends a 0-byte edge-wake frame (DaemonMsgLiveTrafficWake = 403)
// when live proxy bytes resume after an idle-parked 0 B/s period so MenuBarController can
// wake its live speed renderer without 1 Hz polling while idle.
func (c *Controller) BroadcastLiveTrafficWake() {
	if c == nil {
		return
	}
	targets := c.snapshotFrameConns()
	if len(targets) == 0 {
		return
	}
	for _, fc := range targets {
		_ = fc.SendPush(ipc.DaemonMsgLiveTrafficWake, nil)
	}
}

// BroadcastUserAlert pushes a compact JSON notification frame (DaemonMsgUserAlert = 402)
// to connected engine.sock clients (such as PaxMenuAgent) for native macOS delivery.
func (c *Controller) BroadcastUserAlert(id, title, body string) {
	if c == nil || id == "" || title == "" {
		return
	}
	targets := c.snapshotFrameConns()
	if len(targets) == 0 {
		return
	}
	payload, err := json.Marshal(UserAlert{ID: id, Title: title, Body: body})
	if err != nil {
		return
	}
	for _, fc := range targets {
		_ = fc.SendPush(ipc.DaemonMsgUserAlert, payload)
	}
}

func (c *Controller) broadcastTrafficAlertNotice(n config.TrafficAlertNotice) {
	dir := "下载"
	if n.Direction == "upload" {
		dir = "上传"
	}
	src := n.Source
	if src == "" {
		src = "全局流量"
	}
	body := fmt.Sprintf("%s %s流量已达 %s（阈值 %s）", src, dir, formatAlertBytes(n.Bytes), formatAlertBytes(n.Threshold))
	c.BroadcastUserAlert("pax.traffic."+n.ID, "Pax Connect · 流量告警", body)
}

func formatAlertBytes(b uint64) string {
	const (
		kb = 1024.0
		mb = 1024.0 * kb
		gb = 1024.0 * mb
	)
	v := float64(b)
	switch {
	case v >= gb:
		return fmt.Sprintf("%.2f GB", v/gb)
	case v >= mb:
		return fmt.Sprintf("%.1f MB", v/mb)
	case v >= kb:
		return fmt.Sprintf("%.0f KB", v/kb)
	default:
		return fmt.Sprintf("%d B", b)
	}
}
