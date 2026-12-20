package controller

import (
	"context"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/emptypb"

	paxv1 "pax-connect/daemon/gen/proto/paxv1"
)

// viewIDs are the App pages a Watch subscriber may report as visible (protocol.md §4.2 R7).
var viewIDs = map[string]bool{"dashboard": true, "routes": true, "traffic": true, "logs": true, "ai_sessions": true, "ai_overview": true, "ai_logs": true, "ai_profiles": true}

// SetViewVisibility replaces the reported visible page set. With no Watch subscriber the set
// is treated as empty; the last subscriber leaving clears it. The AI usage cadence reads it
// (ai_usage_push.go); other producers follow with ticket 104.
func (c *Controller) SetViewVisibility(_ context.Context, req *paxv1.ViewVisibility) (*emptypb.Empty, error) {
	next := make(map[string]bool, len(req.GetViews()))
	for _, id := range req.GetViews() {
		if !viewIDs[id] {
			return nil, status.Errorf(codes.InvalidArgument, "unknown view %q", id)
		}
		next[id] = true
	}
	c.mu.Lock()
	hasSubscribers := len(c.subscribers) > 0
	prevAny := len(c.views) > 0
	prevDashboard := c.views["dashboard"]
	prevTraffic := prevDashboard || c.views["traffic"] || c.views["routes"]
	prevTrafficPage := c.views["traffic"]
	prevLogs := c.views["logs"]
	c.views = next
	nextAny := len(next) > 0
	nextDashboard := next["dashboard"]
	nextTraffic := nextDashboard || next["traffic"] || next["routes"]
	nextTrafficPage := next["traffic"]
	nextLogs := next["logs"]
	c.mu.Unlock()
	if hasSubscribers && ((nextDashboard && !prevDashboard) || (nextAny && !prevAny)) {
		c.triggerAutoLatencySample("switch")
	}
	if hasSubscribers && ((nextDashboard && !prevDashboard) || (nextTrafficPage && !prevTrafficPage)) {
		if c.dashModel != nil {
			if d, changed := c.dashModel.FlushDirty(); changed && d != nil {
				c.publishDashboardDigest(d, true)
			} else if cur := c.dashModel.current(); cur != nil {
				c.publishDashboardDigest(cur, true)
			}
		}
	}
	if hasSubscribers && nextLogs && !prevLogs {
		if c.logsModel != nil {
			if cur := c.logsModel.current(); cur != nil {
				c.publishLogsDigest(cur, true)
			}
			if c.logsModel.isDirty() {
				c.logsModel.poke()
			}
		}
	}
	if nextTraffic && !prevTraffic {
		if t := c.trafficJob(); t != nil {
			t.poke()
		}
		select {
		case c.logsChanged <- struct{}{}:
		default:
		}
	}
	return &emptypb.Empty{}, nil
}

// ViewVisible reports whether the App declared the page visible on a live Watch.
func (c *Controller) ViewVisible(id string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.subscribers) > 0 && c.views[id]
}
