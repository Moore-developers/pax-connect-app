package controller

import (
	"context"
	"errors"
	"net"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/ipc"
)

// FrameLazyHooks allows pax-engine to defer heavy rule parsing and SQLite
// handle opening until the first RPC that actually needs each subsystem (0 startup RAM).
type FrameLazyHooks struct {
	EnsureRules   func()
	EnsureLogs    func()
	EnsureTraffic func()
	EnsureIcons   func()
	OnBurstStart  func()
	OnBurstEnd    func()
}

func isMemoryBurstMsg(msgType uint16) bool {
	switch msgType {
	case ipc.DaemonMsgSetProxyEnabled, ipc.DaemonMsgReconnectProxy, ipc.DaemonMsgTestRoute,
		ipc.DaemonMsgPreviewRoutes, ipc.DaemonMsgConfirmImportRoutes, ipc.DaemonMsgImportRoutes,
		ipc.DaemonMsgMutateRoutingLibrary, ipc.DaemonMsgDiagnoseConnection,
		ipc.DaemonMsgDiagnoseNetwork, ipc.DaemonMsgStartNetworkDiagnostic:
		return true
	default:
		return false
	}
}

func (h *FrameLazyHooks) prepare(msgType uint16) {
	if h == nil {
		return
	}
	switch msgType {
	case ipc.DaemonMsgSetProxyEnabled, ipc.DaemonMsgReconnectProxy, ipc.DaemonMsgSelectRoute,
		ipc.DaemonMsgTestRoute, ipc.DaemonMsgUpdateSettings, ipc.DaemonMsgQueryRoutingRules,
		ipc.DaemonMsgQueryRoutingLibrary, ipc.DaemonMsgQueryGeoRules, ipc.DaemonMsgMutateRoutingLibrary,
		ipc.DaemonMsgDiagnoseConnection, ipc.DaemonMsgDiagnoseNetwork,
		ipc.DaemonMsgStartConnectionDiagnostic, ipc.DaemonMsgStartNetworkDiagnostic:
		if h.EnsureRules != nil {
			h.EnsureRules()
		}
	case ipc.DaemonMsgQueryLogs, ipc.DaemonMsgQueryLogObjects, ipc.DaemonMsgQueryLogUpdates,
		ipc.DaemonMsgGetLogDetail, ipc.DaemonMsgClearLogs:
		if h.EnsureLogs != nil {
			h.EnsureLogs()
		}
	case ipc.DaemonMsgQueryTraffic, ipc.DaemonMsgQueryTrafficDetail,
		ipc.DaemonMsgQueryRouteUsage, ipc.DaemonMsgQueryRouteHistory:
		// QueryTraffic internally calls freezeTrafficConnections -> logStore(ctx),
		// so ensure both traffic.db and logs.db are initialized before dispatch.
		if h.EnsureLogs != nil {
			h.EnsureLogs()
		}
		if h.EnsureTraffic != nil {
			h.EnsureTraffic()
		}
	case ipc.DaemonMsgQueryObjectIcon, ipc.DaemonMsgBatchQueryObjectIcons:
		if h.EnsureIcons != nil {
			h.EnsureIcons()
		}
	}
}

// ServeDaemonFrame accepts local UDS connections on ln and serves PaxService
// and server-push Watch over raw ipc.FrameConn.
func ServeDaemonFrame(
	ctx context.Context,
	ln net.Listener,
	pax pb.PaxServiceServer,
) error {
	return ServeDaemonFrameWithHooks(ctx, ln, pax, nil)
}

// ServeDaemonFrameWithHooks serves daemon frame RPCs with optional on-demand subsystem hooks.
func ServeDaemonFrameWithHooks(
	ctx context.Context,
	ln net.Listener,
	pax pb.PaxServiceServer,
	hooks *FrameLazyHooks,
) error {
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
		serveDaemonFrameConn(ctx, conn, pax, hooks)
	}
}

func serveDaemonFrameConn(
	parentCtx context.Context,
	conn net.Conn,
	pax pb.PaxServiceServer,
	hooks *FrameLazyHooks,
) {
	connCtx, cancelConn := context.WithCancel(parentCtx)
	var fc *ipc.FrameConn
	handler := func(reqCtx context.Context, msgType uint16, payload []byte) ([]byte, error) {
		ctx := connCtx
		hooks.prepare(msgType)
		if hooks != nil && isMemoryBurstMsg(msgType) {
			if hooks.OnBurstStart != nil {
				hooks.OnBurstStart()
			}
			if hooks.OnBurstEnd != nil {
				defer hooks.OnBurstEnd()
			}
		}
		if msgType == ipc.DaemonMsgWatch {
			if pax == nil {
				return nil, frameStatusErr(status.Error(codes.Unimplemented, "watch_unavailable"))
			}
			var req pb.WatchRequest
			if len(payload) > 0 {
				if err := proto.Unmarshal(payload, &req); err != nil {
					return nil, frameStatusErr(status.Error(codes.InvalidArgument, err.Error()))
				}
			}
			go func() {
				err := pax.Watch(&req, &frameWatchStream{ctx: connCtx, fc: fc})
				var endPayload []byte
				if err != nil {
					endPayload = []byte(encodeFrameStatus(err))
				}
				_ = fc.SendPush(ipc.DaemonMsgWatchEnd, endPayload)
			}()
			return nil, nil
		}
		var (
			resp proto.Message
			err  error
		)
		switch {
		case msgType >= 1 && msgType <= 100:
			resp, err = dispatchPaxService(ctx, pax, msgType, payload)
		default:
			return nil, frameStatusErr(status.Error(codes.Unimplemented, "unknown_daemon_msg"))
		}
		if err != nil {
			return nil, frameStatusErr(err)
		}
		if resp == nil {
			return nil, nil
		}
		return proto.Marshal(resp)
	}
	fc = ipc.NewFrameConn(conn, handler, nil)
	if ctrl, ok := pax.(*Controller); ok {
		ctrl.registerFrameConn(fc)
	}
	go func() {
		defer func() {
			if ctrl, ok := pax.(*Controller); ok {
				ctrl.unregisterFrameConn(fc)
			}
		}()
		select {
		case <-fc.Done():
			cancelConn()
		case <-parentCtx.Done():
			cancelConn()
			_ = fc.Close()
		}
	}()
}

type frameWatchStream struct {
	grpc.ServerStream
	ctx context.Context
	fc  *ipc.FrameConn
}

func (s *frameWatchStream) Context() context.Context       { return s.ctx }
func (s *frameWatchStream) SetHeader(metadata.MD) error    { return nil }
func (s *frameWatchStream) SendHeader(metadata.MD) error   { return nil }
func (s *frameWatchStream) SetTrailer(metadata.MD)         {}
func (s *frameWatchStream) SendMsg(m any) error            { return nil }
func (s *frameWatchStream) RecvMsg(m any) error            { return nil }
func (s *frameWatchStream) Send(ev *pb.WatchEvent) error {
	raw, err := proto.Marshal(ev)
	if err != nil {
		return err
	}
	return s.fc.SendPush(ipc.DaemonMsgWatchEvent, raw)
}

func frameStatusErr(err error) error {
	return errors.New(encodeFrameStatus(err))
}

func encodeFrameStatus(err error) string {
	if err == nil {
		return ""
	}
	if st, ok := status.FromError(err); ok {
		return ipc.EncodeFrameError(grpcCodeName(st.Code()), st.Message())
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return ipc.EncodeFrameError("deadline_exceeded", err.Error())
	}
	if errors.Is(err, context.Canceled) {
		return ipc.EncodeFrameError("canceled", err.Error())
	}
	return err.Error()
}

func grpcCodeName(c codes.Code) string {
	switch c {
	case codes.Unavailable:
		return "unavailable"
	case codes.DeadlineExceeded:
		return "deadline_exceeded"
	case codes.Canceled:
		return "canceled"
	case codes.PermissionDenied:
		return "permission_denied"
	case codes.Unauthenticated:
		return "unauthenticated"
	case codes.FailedPrecondition:
		return "failed_precondition"
	case codes.ResourceExhausted:
		return "resource_exhausted"
	case codes.InvalidArgument:
		return "invalid_argument"
	case codes.Unimplemented:
		return "unimplemented"
	case codes.NotFound:
		return "not_found"
	default:
		return "internal"
	}
}

func callUnary[Req any, PReq interface {
	*Req
	proto.Message
}, Resp proto.Message](
	ctx context.Context,
	payload []byte,
	fn func(context.Context, PReq) (Resp, error),
) (proto.Message, error) {
	var req Req
	ptr := PReq(&req)
	if len(payload) > 0 {
		if err := proto.Unmarshal(payload, ptr); err != nil {
			return nil, status.Error(codes.InvalidArgument, err.Error())
		}
	}
	return fn(ctx, ptr)
}

func callEmpty[Resp proto.Message](
	ctx context.Context,
	fn func(context.Context, *emptypb.Empty) (Resp, error),
) (proto.Message, error) {
	return fn(ctx, &emptypb.Empty{})
}
