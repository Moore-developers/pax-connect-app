package core

import (
	"context"
	"encoding/json"
	"time"

	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/ipc"
)

// RouteByteCounter carries per-outbound cumulative bytes in 1Hz LiveTickFrame
// so the UI can animate both the primary route and all active rule-matched routes.
type RouteByteCounter struct {
	Up   uint64 `json:"up"`
	Down uint64 `json:"down"`
}

// LiveTickFrame is pushed at 1Hz over core-frame.sock (FrameMsgLiveTick=101)
// to subscribers with LiveMaskTick set. Zero allocation when no subscriber is connected.
type LiveTickFrame struct {
	AtMs              int64                       `json:"at_ms"`
	Session           string                      `json:"session,omitempty"`
	ServiceStatus     string                      `json:"status"`
	SelectedTag       string                      `json:"selected_tag,omitempty"`
	UploadTotal       uint64                      `json:"up_total"`
	DownloadTotal     uint64                      `json:"down_total"`
	ProxyUpload       uint64                      `json:"proxy_up,omitempty"`
	ProxyDownload     uint64                      `json:"proxy_down,omitempty"`
	DirectUpload      uint64                      `json:"direct_up,omitempty"`
	DirectDownload    uint64                      `json:"direct_down,omitempty"`
	UploadBps         uint64                      `json:"up_bps"`
	DownloadBps       uint64                      `json:"down_bps"`
	ActiveConnections uint64                      `json:"active_conns"`
	ConnectionsKnown  bool                        `json:"conns_known"`
	Routes            map[string]RouteByteCounter `json:"routes,omitempty"`
}

// LiveObservationItem is a compact real-time connection/log event pushed directly
// from pax-core to Swift PaxLiveHub (250ms coalesced batch).
type LiveObservationItem struct {
	Session      string `json:"session,omitempty"`
	Seq          uint64 `json:"seq"`
	AtNs         int64  `json:"at_ns"`
	Kind         string `json:"kind"`
	Level        string `json:"level,omitempty"`
	Code         string `json:"code,omitempty"`
	FlowKey      string `json:"flow_key,omitempty"`
	AppID        string `json:"app_id,omitempty"`
	App          string `json:"app,omitempty"`
	Process      string `json:"process,omitempty"`
	Domain       string `json:"domain,omitempty"`
	IP           string `json:"ip,omitempty"`
	Port         uint32 `json:"port,omitempty"`
	Transport    string `json:"transport,omitempty"`
	RouteID      string `json:"route_id,omitempty"`
	RouteName    string `json:"route_name,omitempty"`
	Direction    string `json:"direction,omitempty"`
	Rule         string `json:"rule,omitempty"`
	RuleSource   string `json:"rule_source,omitempty"`
	Purpose      string `json:"purpose,omitempty"`
	Upload       uint64 `json:"up,omitempty"`
	Download     uint64 `json:"down,omitempty"`
	LatencyMs    uint64 `json:"lat_ms,omitempty"`
	LatencyKnown bool   `json:"lat_known,omitempty"`
	Failure      string `json:"failure,omitempty"`
	Raw          string `json:"raw,omitempty"`
}

// LiveObservationBatchFrame is pushed over core-frame.sock (FrameMsgLiveObservations=102).
type LiveObservationBatchFrame struct {
	Session   string                `json:"session,omitempty"`
	HighWater uint64                `json:"high_water"`
	Items     []LiveObservationItem `json:"items"`
}

func (h *FrameHub) subscriberCounts() (ticks int, obs int) {
	if h == nil {
		return 0, 0
	}
	h.mu.Lock()
	ticks, obs = h.tickSubs, h.obsSubs
	h.mu.Unlock()
	return ticks, obs
}

func (h *FrameHub) broadcastMasked(mask uint8, msgType uint16, payload []byte) {
	if h == nil || len(payload) == 0 {
		return
	}
	h.mu.Lock()
	var targets []*ipc.FrameConn
	for fc, m := range h.conns {
		if m&mask != 0 {
			targets = append(targets, fc)
		}
	}
	h.mu.Unlock()
	for _, fc := range targets {
		_ = fc.SendPush(msgType, payload)
	}
}

func (h *FrameHub) pushSingleTick(ctx context.Context, srv pb.PaxCoreServer, fc *ipc.FrameConn) {
	if h == nil || srv == nil || fc == nil {
		return
	}
	tick := buildLiveTick(ctx, srv, nil, nil, time.Time{})
	raw, err := json.Marshal(tick)
	if err != nil {
		return
	}
	_ = fc.SendPush(FrameMsgLiveTick, raw)
}

type liveByteTotalsRuntime interface {
	LiveByteTotals() (up, down uint64)
}

func buildLiveTick(
	ctx context.Context,
	srv pb.PaxCoreServer,
	prevUp, prevDown *uint64,
	prevAt time.Time,
) LiveTickFrame {
	now := time.Now()
	out := LiveTickFrame{AtMs: now.UnixMilli()}
	if hello, err := srv.Hello(ctx, &emptypb.Empty{}); err == nil && hello != nil {
		out.ServiceStatus = hello.ServiceStatus
		out.SelectedTag = hello.SelectedTag
	}
	var up, down uint64
	haveTotals := false
	if usage, err := srv.ReadUsage(ctx, &emptypb.Empty{}); err == nil && usage != nil {
		out.Session = usage.Session
		var conns uint64
		var proxyUp, proxyDown, directUp, directDown uint64
		var routes map[string]RouteByteCounter
		for _, c := range usage.Counters {
			up += c.Upload
			down += c.Download
			conns += c.Connections
			if c.Tag == "direct" {
				directUp += c.Upload
				directDown += c.Download
			} else if c.Tag != "" && c.Tag != "blocked" && c.Tag != "unattributed" {
				proxyUp += c.Upload
				proxyDown += c.Download
				if c.Upload > 0 || c.Download > 0 {
					if routes == nil {
						routes = make(map[string]RouteByteCounter, len(usage.Counters))
					}
					prev := routes[c.Tag]
					prev.Up += c.Upload
					prev.Down += c.Download
					routes[c.Tag] = prev
				}
			}
		}
		out.ProxyUpload = proxyUp
		out.ProxyDownload = proxyDown
		out.DirectUpload = directUp
		out.DirectDownload = directDown
		out.ActiveConnections = conns
		out.ConnectionsKnown = usage.ConnectionsKnown
		out.Routes = routes
		haveTotals = true
	}
	// Prefer lock-free strictly monotonic atomic totals from CoreRuntime when available so
	// concurrent flow flush/close transitions never produce a false negative delta / 0 bps dip.
	if s, ok := srv.(*server); ok {
		if rt, ok := s.runtime.(liveByteTotalsRuntime); ok {
			liveUp, liveDown := rt.LiveByteTotals()
			if liveUp > up {
				up = liveUp
			}
			if liveDown > down {
				down = liveDown
			}
			haveTotals = true
		}
	}
	if haveTotals {
		out.UploadTotal = up
		out.DownloadTotal = down
		if prevUp != nil && prevDown != nil && !prevAt.IsZero() {
			dt := now.Sub(prevAt).Seconds()
			if dt >= 0.2 {
				if up >= *prevUp {
					out.UploadBps = uint64(float64(up-*prevUp) / dt)
				}
				if down >= *prevDown {
					out.DownloadBps = uint64(float64(down-*prevDown) / dt)
				}
			}
		}
		if prevUp != nil && (prevAt.IsZero() || up >= *prevUp) {
			*prevUp = up
		}
		if prevDown != nil && (prevAt.IsZero() || down >= *prevDown) {
			*prevDown = down
		}
	}
	return out
}

// StartLivePump runs demand-driven 1Hz LiveTick and 250ms coalesced LiveObservations push loops.
// When zero clients are subscribed, it blocks on wakeCh with 0 timers and 0 allocations.
func (h *FrameHub) StartLivePump(ctx context.Context, s *server) {
	if h == nil || s == nil {
		return
	}
	go h.runTickPump(ctx, s)
	go h.runObservationPump(ctx, s)
}

func (h *FrameHub) runTickPump(ctx context.Context, s *server) {
	var (
		prevUp   uint64
		prevDown uint64
		prevAt   time.Time
	)
	for {
		ticks, _ := h.subscriberCounts()
		if ticks == 0 {
			prevAt = time.Time{}
			select {
			case <-ctx.Done():
				return
			case <-h.wakeCh:
				continue
			}
		}
		// Seed baseline immediately when first subscriber joins so the very first 1s tick
		// already carries real upload/download bps instead of an extra blank 0/0 tick.
		if prevAt.IsZero() {
			_ = buildLiveTick(ctx, s, &prevUp, &prevDown, time.Time{})
			prevAt = time.Now()
		}
		timer := time.NewTimer(time.Second)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
		}
		ticks, _ = h.subscriberCounts()
		if ticks == 0 {
			prevAt = time.Time{}
			continue
		}
		tick := buildLiveTick(ctx, s, &prevUp, &prevDown, prevAt)
		prevAt = time.Now()
		if raw, err := json.Marshal(tick); err == nil {
			h.broadcastMasked(LiveMaskTick, FrameMsgLiveTick, raw)
		}
	}
}

func (h *FrameHub) runObservationPump(ctx context.Context, s *server) {
	runtime, ok := s.runtime.(observationRuntime)
	if !ok {
		return
	}
	var notify <-chan struct{}
	if n, ok := s.runtime.(observationNotifier); ok {
		notify = n.ObservationNotify()
	}
	var (
		session  string
		afterSeq uint64
	)
	for {
		_, obs := h.subscriberCounts()
		if obs == 0 {
			select {
			case <-ctx.Done():
				return
			case <-h.wakeCh:
				continue
			}
		}
		// Coalesce burst observations over a 250ms window before pushing to Swift.
		if notify != nil {
			timer := time.NewTimer(250 * time.Millisecond)
			select {
			case <-ctx.Done():
				timer.Stop()
				return
			case <-notify:
				timer.Stop()
				coalesce := time.NewTimer(250 * time.Millisecond)
				select {
				case <-ctx.Done():
					coalesce.Stop()
					return
				case <-coalesce.C:
				}
			case <-timer.C:
			}
		} else {
			timer := time.NewTimer(250 * time.Millisecond)
			select {
			case <-ctx.Done():
				timer.Stop()
				return
			case <-timer.C:
			}
		}
		_, obs = h.subscriberCounts()
		if obs == 0 {
			continue
		}
		batch := runtime.ReadObservationPage(ctx, config.ObservationRead{
			Session: session,
			After:   afterSeq,
			Limit:   128,
		})
		if batch.Session != "" && batch.Session != session {
			session = batch.Session
			afterSeq = 0
		}
		if batch.HighWater > afterSeq {
			afterSeq = batch.HighWater
		}
		if len(batch.Records) == 0 {
			continue
		}
		frame := LiveObservationBatchFrame{
			Session:   batch.Session,
			HighWater: batch.HighWater,
			Items:     make([]LiveObservationItem, 0, len(batch.Records)),
		}
		for _, r := range batch.Records {
			item := LiveObservationItem{
				Session:  r.Session,
				Seq:      r.Sequence,
				AtNs:     r.At.UnixNano(),
				Kind:     r.Kind,
				Level:    r.Level,
				Code:     r.Code,
				Upload:   r.Upload,
				Download: r.Download,
				Raw:      r.Raw,
			}
			if r.Flow != nil {
				f := r.Flow
				item.FlowKey = f.Key
				item.AppID = f.ApplicationID
				item.App = f.Application
				item.Process = f.Process
				item.Domain = f.Domain
				item.IP = f.IP
				item.Port = uint32(f.Port)
				item.Transport = f.Transport
				item.RouteID = f.RouteID
				item.RouteName = f.RouteName
				item.Direction = f.Direction
				item.Rule = f.Rule
				item.RuleSource = f.RuleSource
				item.Purpose = f.Purpose
				item.LatencyMs = f.ResponseMS
				item.LatencyKnown = f.ResponseKnown
				item.Failure = f.Failure
			}
			frame.Items = append(frame.Items, item)
		}
		if raw, err := json.Marshal(frame); err == nil {
			h.broadcastMasked(LiveMaskObservations, FrameMsgLiveObservations, raw)
		}
	}
}
