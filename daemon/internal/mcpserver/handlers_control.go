package mcpserver

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"time"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
)

func (s *Server) handleProxySet(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	rawEnabled, ok := args["enabled"].(bool)
	if !ok {
		return nil, errors.New("invalid_argument")
	}
	ack, err := b.rpc.SetProxyEnabled(ctx, &pb.SetProxyEnabledRequest{
		Enabled: rawEnabled,
		Context: s.newOpContext(b),
	})
	if err != nil {
		return nil, err
	}
	return s.waitOperation(ctx, b, ack.OperationId, 10*time.Second), nil
}

func (s *Server) handleRouteSelect(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	routeID, ok := args["route_id"].(string)
	if !ok {
		return nil, errors.New("invalid_argument")
	}
	var expectedRev uint64
	if routeID != "" {
		snap, err := b.rpc.GetSnapshot(ctx, &pb.GetSnapshotRequest{})
		if err != nil {
			return nil, err
		}
		found := false
		for _, r := range snap.Routes {
			if r.Id == routeID {
				expectedRev = r.Revision
				found = true
				break
			}
		}
		if !found {
			return nil, errors.New("route_not_found")
		}
	}
	ack, err := b.rpc.SelectRoute(ctx, &pb.SelectRouteRequest{
		RouteId:               routeID,
		ExpectedRouteRevision: expectedRev,
		Context:               s.newOpContext(b),
	})
	if err != nil {
		return nil, err
	}
	return s.waitOperation(ctx, b, ack.OperationId, 10*time.Second), nil
}

func (s *Server) handleRoutesTest(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	mode := stringArg(args, "mode", "routes")
	if mode != "routes" && mode != "path" {
		return nil, errors.New("invalid_argument")
	}
	if mode == "path" {
		ack, err := b.rpc.RecheckCurrentPath(ctx, &pb.CurrentPathRecheckRequest{
			Context: s.newOpContext(b),
		})
		if err != nil {
			return nil, err
		}
		return s.waitOperation(ctx, b, ack.OperationId, 10*time.Second), nil
	}

	kind := stringArg(args, "kind", "latency")
	if kind != "latency" && kind != "exit" && kind != "download" {
		return nil, errors.New("invalid_argument")
	}
	snap, err := b.rpc.GetSnapshot(ctx, &pb.GetSnapshotRequest{})
	if err != nil {
		return nil, err
	}
	wanted := stringSliceArg(args, "route_ids")
	wantedSet := map[string]bool{}
	for _, id := range wanted {
		wantedSet[id] = true
	}
	targets := make([]*pb.RouteTestTarget, 0, 10)
	for _, r := range snap.Routes {
		if len(wantedSet) > 0 {
			if !wantedSet[r.Id] {
				continue
			}
		} else {
			if r.Hidden || len(targets) >= 10 {
				continue
			}
		}
		targets = append(targets, &pb.RouteTestTarget{
			RouteId:                r.Id,
			ExpectedRouteRevision:  r.Revision,
			ExpectedConfigRevision: r.ConfigRevision,
		})
	}
	if len(targets) == 0 {
		return nil, errors.New("route_not_found")
	}
	ack, err := b.rpc.TestRoute(ctx, &pb.TestRouteRequest{
		Kind:    kind,
		Targets: targets,
		Context: s.newOpContext(b),
	})
	if err != nil {
		return nil, err
	}
	return s.waitOperation(ctx, b, ack.OperationId, 12*time.Second), nil
}

func (s *Server) newOpContext(b *backend) *pb.OperationContext {
	var raw [8]byte
	_, _ = rand.Read(raw[:])
	return &pb.OperationContext{
		ClientId:               s.options.ClientID,
		RequestId:              "mcp-" + hex.EncodeToString(raw[:]),
		ExpectedDaemonInstance: b.hello.DaemonInstance,
	}
}

// waitOperation polls GetOperation with short exponential backoff so agents
// receive the final result in a single tool call instead of polling manually.
func (s *Server) waitOperation(ctx context.Context, b *backend, opID string, maxWait time.Duration) map[string]any {
	deadline := time.Now().Add(maxWait)
	delay := 40 * time.Millisecond
	var last *pb.OperationState
	for {
		op, err := b.rpc.GetOperation(ctx, &pb.GetOperationRequest{
			DaemonInstance: b.hello.DaemonInstance,
			Identity:       &pb.GetOperationRequest_OperationId{OperationId: opID},
		})
		if err != nil {
			if last != nil {
				return formatOperation(last)
			}
			return map[string]any{"operation_id": opID, "state": "unknown", "error": errorCode(err)}
		}
		last = op
		if op.State == "succeeded" || op.State == "failed" || op.State == "cancelled" || op.State == "unknown" {
			return formatOperation(op)
		}
		if time.Now().After(deadline) {
			return formatOperation(op)
		}
		select {
		case <-ctx.Done():
			return formatOperation(op)
		case <-time.After(delay):
			if delay < 250*time.Millisecond {
				delay = delay * 3 / 2
			}
		}
	}
}

func formatOperation(op *pb.OperationState) map[string]any {
	out := map[string]any{
		"operation_id": op.OperationId,
		"kind":         op.Kind,
		"state":        op.State,
	}
	if op.Error != nil && op.Error.Code != "" {
		out["error"] = safeCode(op.Error.Code)
	}
	if result := extractOperationResult(op); result != nil {
		out["result"] = result
	}
	return out
}

func extractOperationResult(op *pb.OperationState) map[string]any {
	if value := op.GetProxy(); value != nil {
		out := map[string]any{"status": value.Status.String()}
		if value.SelectedRouteId != "" {
			out["selected_route_id"] = value.SelectedRouteId
		}
		if value.RunningRouteId != "" {
			out["running_route_id"] = value.RunningRouteId
		}
		if len(value.DegradedReasons) > 0 {
			reasons := make([]string, 0, len(value.DegradedReasons))
			for _, r := range value.DegradedReasons {
				reasons = append(reasons, safeCode(r.Code))
			}
			out["degraded_reasons"] = reasons
		}
		return out
	}
	if value := op.GetMeasurements(); value != nil {
		items := make([]any, 0, len(value.Items))
		for _, v := range value.Items {
			item := map[string]any{
				"route_id":        v.RouteId,
				"config_revision": revisionText(v.ConfigRevision),
				"success":         v.Success,
			}
			if v.Error != nil && v.Error.Code != "" {
				item["error"] = safeCode(v.Error.Code)
			}
			var m proto.Message
			switch v.Measurement.(type) {
			case *pb.RouteMeasurementResult_Latency:
				m = v.GetLatency()
			case *pb.RouteMeasurementResult_Exit:
				m = v.GetExit()
			case *pb.RouteMeasurementResult_Download:
				m = v.GetDownload()
			}
			if m != nil {
				item["measurement"], _ = projection(m)
			}
			items = append(items, item)
		}
		return map[string]any{"items": items}
	}
	var msg proto.Message
	switch op.Result.(type) {
	case *pb.OperationState_CurrentPath:
		msg = op.GetCurrentPath()
	case *pb.OperationState_Connection:
		msg = op.GetConnection()
	case *pb.OperationState_Network:
		msg = op.GetNetwork()
	case *pb.OperationState_Environment:
		msg = op.GetEnvironment()
	}
	if msg != nil {
		out, _ := projection(msg)
		return out
	}
	return nil
}
