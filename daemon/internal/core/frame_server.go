package core

import (
	"context"
	"errors"
	"net"
	"path/filepath"
	"sync"

	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/ipc"
)

// FrameSocketPath returns the sibling raw-frame UDS path for a given core socket path.
func FrameSocketPath(coreSocket string) string {
	return filepath.Join(filepath.Dir(coreSocket), "core-frame.sock")
}

// CoreFrameMsgType identifies each PaxCore unary RPC over raw UDS FrameConn (M3).
const (
	FrameMsgHello             uint16 = 1
	FrameMsgApplyProfile      uint16 = 2
	FrameMsgUpdateRouting     uint16 = 3
	FrameMsgClearProfile      uint16 = 4
	FrameMsgSelectRoute       uint16 = 5
	FrameMsgSetPaused         uint16 = 6
	FrameMsgShutdown          uint16 = 7
	FrameMsgReadUsage         uint16 = 8
	FrameMsgReadObservations  uint16 = 9
	FrameMsgVerifyCurrentPath uint16 = 10
	FrameMsgIdentifyTUNOwner  uint16 = 11
	FrameMsgSubscribeLive     uint16 = 12  // Client sets live push subscription bitmask (1B: bit0=LiveTick 1Hz, bit1=LiveObservations 250ms)
	FrameMsgSetBypassGuard    uint16 = 13
	FrameMsgCoreEvent         uint16 = 100 // Server-initiated push (ReqID == 0): serialized HelloResponse status update
	FrameMsgLiveTick          uint16 = 101 // Server-initiated push (ReqID == 0): 1Hz JSON LiveTickFrame
	FrameMsgLiveObservations  uint16 = 102 // Server-initiated push (ReqID == 0): 250ms coalesced JSON LiveObservationBatchFrame
)

const (
	LiveMaskTick         uint8 = 1 << 0
	LiveMaskObservations uint8 = 1 << 1
)

// FrameHub tracks connected raw UDS frame clients so pax-core can push lightweight
// status, network-change, power, live speed, and live observation events directly
// without polling or pax-connectd relay (Pax Connect 2.0 M2/M4).
type FrameHub struct {
	mu       sync.Mutex
	conns    map[*ipc.FrameConn]uint8
	tickSubs int
	obsSubs  int
	wakeCh   chan struct{}
}

func NewFrameHub() *FrameHub {
	return &FrameHub{
		conns:  make(map[*ipc.FrameConn]uint8),
		wakeCh: make(chan struct{}, 1),
	}
}

func (h *FrameHub) add(fc *ipc.FrameConn) {
	if h == nil || fc == nil {
		return
	}
	h.mu.Lock()
	h.conns[fc] = 0
	h.mu.Unlock()
	go func() {
		<-fc.Done()
		h.mu.Lock()
		if old, ok := h.conns[fc]; ok {
			if old&LiveMaskTick != 0 {
				h.tickSubs--
			}
			if old&LiveMaskObservations != 0 {
				h.obsSubs--
			}
			delete(h.conns, fc)
		}
		h.mu.Unlock()
		h.signalWake()
	}()
}

func (h *FrameHub) setMask(fc *ipc.FrameConn, mask uint8) {
	if h == nil || fc == nil {
		return
	}
	h.mu.Lock()
	old := h.conns[fc]
	if old&LiveMaskTick != 0 {
		h.tickSubs--
	}
	if old&LiveMaskObservations != 0 {
		h.obsSubs--
	}
	h.conns[fc] = mask
	if mask&LiveMaskTick != 0 {
		h.tickSubs++
	}
	if mask&LiveMaskObservations != 0 {
		h.obsSubs++
	}
	h.mu.Unlock()
	h.signalWake()
}

func (h *FrameHub) signalWake() {
	if h == nil {
		return
	}
	select {
	case h.wakeCh <- struct{}{}:
	default:
	}
}

// BroadcastStatus pushes the latest HelloResponse snapshot to all connected frame clients.
func (h *FrameHub) BroadcastStatus(resp *pb.HelloResponse) {
	if h == nil || resp == nil {
		return
	}
	raw, err := proto.Marshal(resp)
	if err != nil {
		return
	}
	h.mu.Lock()
	targets := make([]*ipc.FrameConn, 0, len(h.conns))
	for fc := range h.conns {
		targets = append(targets, fc)
	}
	h.mu.Unlock()
	for _, fc := range targets {
		_ = fc.SendPush(FrameMsgCoreEvent, raw)
	}
}

// NewFrameHandler adapts any pb.PaxCoreServer onto ipc.FrameConn with zero gRPC/HTTP2 overhead.
func NewFrameHandler(srv pb.PaxCoreServer) ipc.FrameHandler {
	return func(ctx context.Context, msgType uint16, payload []byte) ([]byte, error) {
		var (
			resp proto.Message
			err  error
		)
		switch msgType {
		case FrameMsgHello:
			resp, err = srv.Hello(ctx, &emptypb.Empty{})
		case FrameMsgApplyProfile:
			var req pb.ApplyProfileRequest
			if err = proto.Unmarshal(payload, &req); err == nil {
				resp, err = srv.ApplyProfile(ctx, &req)
			}
		case FrameMsgUpdateRouting:
			var req pb.ApplyProfileRequest
			if err = proto.Unmarshal(payload, &req); err == nil {
				resp, err = srv.UpdateRouting(ctx, &req)
			}
		case FrameMsgClearProfile:
			resp, err = srv.ClearProfile(ctx, &emptypb.Empty{})
		case FrameMsgSelectRoute:
			var req pb.SelectRouteRequest
			if err = proto.Unmarshal(payload, &req); err == nil {
				resp, err = srv.SelectRoute(ctx, &req)
			}
		case FrameMsgSetPaused:
			var req pb.SetPausedRequest
			if err = proto.Unmarshal(payload, &req); err == nil {
				resp, err = srv.SetPaused(ctx, &req)
			}
		case FrameMsgSetBypassGuard:
			var req pb.SetBypassGuardRequest
			if err = proto.Unmarshal(payload, &req); err == nil {
				resp, err = srv.SetBypassGuard(ctx, &req)
			}
		case FrameMsgShutdown:
			resp, err = srv.Shutdown(ctx, &emptypb.Empty{})
		case FrameMsgReadUsage:
			resp, err = srv.ReadUsage(ctx, &emptypb.Empty{})
		case FrameMsgReadObservations:
			var req pb.ObservationRequest
			if err = proto.Unmarshal(payload, &req); err == nil {
				resp, err = srv.ReadObservations(ctx, &req)
			}
		case FrameMsgVerifyCurrentPath:
			var req pb.CurrentPathRequest
			if err = proto.Unmarshal(payload, &req); err == nil {
				resp, err = srv.VerifyCurrentPath(ctx, &req)
			}
		case FrameMsgIdentifyTUNOwner:
			var req pb.IdentifyTUNOwnerRequest
			if err = proto.Unmarshal(payload, &req); err == nil {
				resp, err = srv.IdentifyTUNOwner(ctx, &req)
			}
		default:
			return nil, errors.New("unknown_core_msg")
		}
		if err != nil {
			if st, ok := status.FromError(err); ok && st.Message() != "" {
				if st.Message() == "tun_conflict_other" {
					for _, detail := range st.Details() {
						if info, ok := detail.(*errdetails.ErrorInfo); ok && info.Domain == "pax.core" && info.Reason == "tun_conflict_other" {
							return nil, errors.New("tun_conflict_other\x00" + info.Metadata["name"] + "\x00" + info.Metadata["kind"] + "\x00" + info.Metadata["interface"])
						}
					}
				}
				return nil, errors.New(st.Message())
			}
			return nil, err
		}
		if resp == nil {
			return nil, nil
		}
		return proto.Marshal(resp)
	}
}

// ServeFrameListener accepts UDS connections on ln and dispatches PaxCore RPCs over ipc.FrameConn.
func ServeFrameListener(ctx context.Context, ln net.Listener, srv pb.PaxCoreServer) error {
	return ServeFrameListenerWithHub(ctx, ln, srv, nil)
}

// ServeFrameListenerWithHub serves PaxCore RPCs and registers each connection with hub for event pushes.
func ServeFrameListenerWithHub(ctx context.Context, ln net.Listener, srv pb.PaxCoreServer, hub *FrameHub) error {
	handler := NewFrameHandler(srv)
	go func() {
		<-ctx.Done()
		_ = ln.Close()
	}()
	for {
		conn, err := ln.Accept()
		if err != nil {
			if ctx.Err() != nil || errors.Is(err, net.ErrClosed) {
				return nil
			}
			return err
		}
		var fc *ipc.FrameConn
		connHandler := func(callCtx context.Context, msgType uint16, payload []byte) ([]byte, error) {
			if msgType == FrameMsgSubscribeLive {
				var mask uint8
				if len(payload) > 0 {
					mask = payload[0]
				}
				hub.setMask(fc, mask)
				if mask&LiveMaskTick != 0 {
					hub.pushSingleTick(callCtx, srv, fc)
				}
				return nil, nil
			}
			return handler(callCtx, msgType, payload)
		}
		fc = ipc.NewFrameConn(conn, connHandler, nil)
		hub.add(fc)
	}
}
