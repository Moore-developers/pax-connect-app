package mcpserver

import (
	"context"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/emptypb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/ipc"
)

// paxClient is the minimal zero-gRPC PaxService subset used by mcpserver.
type paxClient interface {
	Hello(context.Context, *pb.HelloRequest) (*pb.HelloResponse, error)
	GetSnapshot(context.Context, *pb.GetSnapshotRequest) (*pb.Snapshot, error)
	GetTrafficPathDiagnostics(context.Context, *emptypb.Empty) (*pb.TrafficPathDiagnostics, error)
	QueryTraffic(context.Context, *pb.TrafficQuery) (*pb.TrafficPage, error)
	QueryTrafficDetail(context.Context, *pb.TrafficDetailRequest) (*pb.TrafficDetail, error)
	QueryLogObjects(context.Context, *pb.LogQuery) (*pb.LogObjectPage, error)
	QueryLogs(context.Context, *pb.LogQuery) (*pb.LogPage, error)
	GetLogDetail(context.Context, *pb.LogDetailRequest) (*pb.LogDetail, error)
	QueryRouteHistory(context.Context, *pb.RouteHistoryRequest) (*pb.RouteHistoryResponse, error)
	QueryRouteUsage(context.Context, *pb.RouteHistoryRequest) (*pb.RouteUsageResponse, error)
	StartConnectionDiagnostic(context.Context, *pb.StartConnectionDiagnosticRequest) (*pb.OperationAck, error)
	StartNetworkDiagnostic(context.Context, *pb.StartNetworkDiagnosticRequest) (*pb.OperationAck, error)
	SetProxyEnabled(context.Context, *pb.SetProxyEnabledRequest) (*pb.OperationAck, error)
	SelectRoute(context.Context, *pb.SelectRouteRequest) (*pb.OperationAck, error)
	RecheckCurrentPath(context.Context, *pb.CurrentPathRecheckRequest) (*pb.OperationAck, error)
	TestRoute(context.Context, *pb.TestRouteRequest) (*pb.OperationAck, error)
	GetOperation(context.Context, *pb.GetOperationRequest) (*pb.OperationState, error)
}

type frameRPCClient struct {
	fc *ipc.FrameConn
}

func (c *frameRPCClient) call(ctx context.Context, msgType uint16, req, resp proto.Message) error {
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
		return err
	}
	if resp != nil && len(rawResp) > 0 {
		return proto.Unmarshal(rawResp, resp)
	}
	return nil
}

func (c *frameRPCClient) Hello(ctx context.Context, in *pb.HelloRequest) (*pb.HelloResponse, error) {
	out := &pb.HelloResponse{}
	return out, c.call(ctx, ipc.DaemonMsgHello, in, out)
}

func (c *frameRPCClient) GetSnapshot(ctx context.Context, in *pb.GetSnapshotRequest) (*pb.Snapshot, error) {
	out := &pb.Snapshot{}
	return out, c.call(ctx, ipc.DaemonMsgGetSnapshot, in, out)
}

func (c *frameRPCClient) GetTrafficPathDiagnostics(ctx context.Context, _ *emptypb.Empty) (*pb.TrafficPathDiagnostics, error) {
	out := &pb.TrafficPathDiagnostics{}
	return out, c.call(ctx, ipc.DaemonMsgGetTrafficPathDiagnostics, nil, out)
}

func (c *frameRPCClient) QueryTraffic(ctx context.Context, in *pb.TrafficQuery) (*pb.TrafficPage, error) {
	out := &pb.TrafficPage{}
	return out, c.call(ctx, ipc.DaemonMsgQueryTraffic, in, out)
}

func (c *frameRPCClient) QueryTrafficDetail(ctx context.Context, in *pb.TrafficDetailRequest) (*pb.TrafficDetail, error) {
	out := &pb.TrafficDetail{}
	return out, c.call(ctx, ipc.DaemonMsgQueryTrafficDetail, in, out)
}

func (c *frameRPCClient) QueryLogObjects(ctx context.Context, in *pb.LogQuery) (*pb.LogObjectPage, error) {
	out := &pb.LogObjectPage{}
	return out, c.call(ctx, ipc.DaemonMsgQueryLogObjects, in, out)
}

func (c *frameRPCClient) QueryLogs(ctx context.Context, in *pb.LogQuery) (*pb.LogPage, error) {
	out := &pb.LogPage{}
	return out, c.call(ctx, ipc.DaemonMsgQueryLogs, in, out)
}

func (c *frameRPCClient) GetLogDetail(ctx context.Context, in *pb.LogDetailRequest) (*pb.LogDetail, error) {
	out := &pb.LogDetail{}
	return out, c.call(ctx, ipc.DaemonMsgGetLogDetail, in, out)
}

func (c *frameRPCClient) QueryRouteHistory(ctx context.Context, in *pb.RouteHistoryRequest) (*pb.RouteHistoryResponse, error) {
	out := &pb.RouteHistoryResponse{}
	return out, c.call(ctx, ipc.DaemonMsgQueryRouteHistory, in, out)
}

func (c *frameRPCClient) QueryRouteUsage(ctx context.Context, in *pb.RouteHistoryRequest) (*pb.RouteUsageResponse, error) {
	out := &pb.RouteUsageResponse{}
	return out, c.call(ctx, ipc.DaemonMsgQueryRouteUsage, in, out)
}

func (c *frameRPCClient) StartConnectionDiagnostic(ctx context.Context, in *pb.StartConnectionDiagnosticRequest) (*pb.OperationAck, error) {
	out := &pb.OperationAck{}
	return out, c.call(ctx, ipc.DaemonMsgStartConnectionDiagnostic, in, out)
}

func (c *frameRPCClient) StartNetworkDiagnostic(ctx context.Context, in *pb.StartNetworkDiagnosticRequest) (*pb.OperationAck, error) {
	out := &pb.OperationAck{}
	return out, c.call(ctx, ipc.DaemonMsgStartNetworkDiagnostic, in, out)
}

func (c *frameRPCClient) SetProxyEnabled(ctx context.Context, in *pb.SetProxyEnabledRequest) (*pb.OperationAck, error) {
	out := &pb.OperationAck{}
	return out, c.call(ctx, ipc.DaemonMsgSetProxyEnabled, in, out)
}

func (c *frameRPCClient) SelectRoute(ctx context.Context, in *pb.SelectRouteRequest) (*pb.OperationAck, error) {
	out := &pb.OperationAck{}
	return out, c.call(ctx, ipc.DaemonMsgSelectRoute, in, out)
}

func (c *frameRPCClient) RecheckCurrentPath(ctx context.Context, in *pb.CurrentPathRecheckRequest) (*pb.OperationAck, error) {
	out := &pb.OperationAck{}
	return out, c.call(ctx, ipc.DaemonMsgRecheckCurrentPath, in, out)
}

func (c *frameRPCClient) TestRoute(ctx context.Context, in *pb.TestRouteRequest) (*pb.OperationAck, error) {
	out := &pb.OperationAck{}
	return out, c.call(ctx, ipc.DaemonMsgTestRoute, in, out)
}

func (c *frameRPCClient) GetOperation(ctx context.Context, in *pb.GetOperationRequest) (*pb.OperationState, error) {
	out := &pb.OperationState{}
	return out, c.call(ctx, ipc.DaemonMsgGetOperation, in, out)
}
