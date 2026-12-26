package coreclient

import (
	"context"
	"errors"
	"strings"

	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/core"
	"pax-connect/daemon/internal/ipc"
)

// frameCoreClient implements pb.PaxCoreClient over raw UDS ipc.FrameConn (M3),
// eliminating HTTP/2 framing and gRPC overhead for all 11 unary core RPCs.
type frameCoreClient struct {
	fc *ipc.FrameConn
}

// NewFrameCoreClient wraps an established ipc.FrameConn as a pb.PaxCoreClient.
func NewFrameCoreClient(fc *ipc.FrameConn) pb.PaxCoreClient {
	return &frameCoreClient{fc: fc}
}

func (c *frameCoreClient) invoke(ctx context.Context, msgType uint16, req, resp proto.Message) error {
	var rawReq []byte
	var err error
	if req != nil {
		rawReq, err = proto.Marshal(req)
		if err != nil {
			return err
		}
	}
	rawResp, err := c.fc.Call(ctx, msgType, rawReq)
	if err != nil {
		var fe *ipc.FrameError
		if errors.As(err, &fe) {
			if strings.HasPrefix(fe.Code, "tun_conflict_other\x00") {
				parts := strings.SplitN(fe.Code, "\x00", 4)
				if len(parts) == 4 {
					detail := &errdetails.ErrorInfo{
						Reason:   "tun_conflict_other",
						Domain:   "pax.core",
						Metadata: map[string]string{"name": parts[1], "kind": parts[2], "interface": parts[3]},
					}
					if st, stErr := status.New(codes.FailedPrecondition, "tun_conflict_other").WithDetails(detail); stErr == nil {
						return st.Err()
					}
				}
			}
			return status.Error(codes.FailedPrecondition, fe.Code)
		}
		return status.Error(codes.Unavailable, err.Error())
	}
	if resp != nil && len(rawResp) > 0 {
		return proto.Unmarshal(rawResp, resp)
	}
	return nil
}

func (c *frameCoreClient) Hello(ctx context.Context, in *emptypb.Empty, _ ...grpc.CallOption) (*pb.HelloResponse, error) {
	out := &pb.HelloResponse{}
	return out, c.invoke(ctx, core.FrameMsgHello, nil, out)
}

func (c *frameCoreClient) ApplyProfile(ctx context.Context, in *pb.ApplyProfileRequest, _ ...grpc.CallOption) (*pb.ApplyProfileResponse, error) {
	out := &pb.ApplyProfileResponse{}
	return out, c.invoke(ctx, core.FrameMsgApplyProfile, in, out)
}

func (c *frameCoreClient) UpdateRouting(ctx context.Context, in *pb.ApplyProfileRequest, _ ...grpc.CallOption) (*pb.ApplyProfileResponse, error) {
	out := &pb.ApplyProfileResponse{}
	return out, c.invoke(ctx, core.FrameMsgUpdateRouting, in, out)
}

func (c *frameCoreClient) ClearProfile(ctx context.Context, in *emptypb.Empty, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	out := &emptypb.Empty{}
	return out, c.invoke(ctx, core.FrameMsgClearProfile, nil, out)
}

func (c *frameCoreClient) SelectRoute(ctx context.Context, in *pb.SelectRouteRequest, _ ...grpc.CallOption) (*pb.SelectRouteResponse, error) {
	out := &pb.SelectRouteResponse{}
	return out, c.invoke(ctx, core.FrameMsgSelectRoute, in, out)
}

func (c *frameCoreClient) SetPaused(ctx context.Context, in *pb.SetPausedRequest, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	out := &emptypb.Empty{}
	return out, c.invoke(ctx, core.FrameMsgSetPaused, in, out)
}

func (c *frameCoreClient) SetBypassGuard(ctx context.Context, in *pb.SetBypassGuardRequest, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	out := &emptypb.Empty{}
	return out, c.invoke(ctx, core.FrameMsgSetBypassGuard, in, out)
}

func (c *frameCoreClient) Shutdown(ctx context.Context, in *emptypb.Empty, _ ...grpc.CallOption) (*emptypb.Empty, error) {
	out := &emptypb.Empty{}
	return out, c.invoke(ctx, core.FrameMsgShutdown, nil, out)
}

func (c *frameCoreClient) ReadUsage(ctx context.Context, in *emptypb.Empty, _ ...grpc.CallOption) (*pb.UsageSnapshot, error) {
	out := &pb.UsageSnapshot{}
	return out, c.invoke(ctx, core.FrameMsgReadUsage, nil, out)
}

func (c *frameCoreClient) ReadObservations(ctx context.Context, in *pb.ObservationRequest, _ ...grpc.CallOption) (*pb.ObservationBatch, error) {
	out := &pb.ObservationBatch{}
	return out, c.invoke(ctx, core.FrameMsgReadObservations, in, out)
}

func (c *frameCoreClient) StreamObservations(context.Context, *pb.ObservationRequest, ...grpc.CallOption) (grpc.ServerStreamingClient[pb.ObservationBatch], error) {
	return nil, status.Error(codes.Unimplemented, "stream_observations_uses_ring")
}

func (c *frameCoreClient) VerifyCurrentPath(ctx context.Context, in *pb.CurrentPathRequest, _ ...grpc.CallOption) (*pb.CurrentPathResult, error) {
	out := &pb.CurrentPathResult{}
	return out, c.invoke(ctx, core.FrameMsgVerifyCurrentPath, in, out)
}

func (c *frameCoreClient) IdentifyTUNOwner(ctx context.Context, in *pb.IdentifyTUNOwnerRequest, _ ...grpc.CallOption) (*pb.IdentifyTUNOwnerResponse, error) {
	out := &pb.IdentifyTUNOwnerResponse{}
	return out, c.invoke(ctx, core.FrameMsgIdentifyTUNOwner, in, out)
}
