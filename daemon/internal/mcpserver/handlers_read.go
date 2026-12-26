package mcpserver

import (
	"context"
	"errors"
	"strings"
	"sync"
	"time"

	"google.golang.org/protobuf/types/known/emptypb"
	"google.golang.org/protobuf/types/known/timestamppb"
	pb "pax-connect/daemon/gen/proto/paxv1"
)

func (s *Server) handleStatus(ctx context.Context, b *backend) (map[string]any, error) {
	snap, err := b.rpc.GetSnapshot(ctx, &pb.GetSnapshotRequest{})
	if err != nil {
		return nil, err
	}
	public, err := projection(snap)
	if err != nil {
		return nil, err
	}
	out := map[string]any{
		"daemon_version":    b.hello.DaemonVersion,
		"timezone":          b.hello.Timezone,
		"protection_status": snap.Status.String(),
		"selected_route_id": snap.SelectedRouteId,
		"route_count":       len(snap.Routes),
	}
	if snap.CurrentRoute != nil {
		out["current_route"] = public["currentRoute"]
	}
	if snap.PendingOperationId != "" {
		out["pending_operation_id"] = snap.PendingOperationId
	}
	for _, pair := range [][2]string{
		{"degradedReasons", "degraded_reasons"},
		{"todayTraffic", "today_traffic"},
		{"physicalEgress", "physical_egress"},
		{"currentPathCheck", "current_path_check"},
		{"aiUsage", "ai_usage"},
		{"settings", "settings"},
	} {
		if v, ok := public[pair[0]]; ok {
			out[pair[1]] = v
		}
	}
	return out, nil
}

func (s *Server) handleDiagnose(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	target := stringArg(args, "target", "")
	mode := stringArg(args, "mode", "path")
	if mode != "path" && mode != "connection" && mode != "network" {
		return nil, errors.New("invalid_argument")
	}

	out := map[string]any{"mode": mode}
	if target != "" {
		out["target"] = target
	}

	var mu sync.Mutex
	var wg sync.WaitGroup

	// 1. Always gather fast traffic-path diagnostics.
	wg.Add(1)
	go func() {
		defer wg.Done()
		if pathDiag, err := b.rpc.GetTrafficPathDiagnostics(ctx, &emptypb.Empty{}); err == nil {
			if p, err := projection(pathDiag); err == nil {
				mu.Lock()
				out["traffic_path"] = p
				mu.Unlock()
			}
		}
	}()

	// 2. If target domain/host is specified, gather matching traffic + recent logs in parallel.
	if target != "" {
		wg.Add(2)
		go func() {
			defer wg.Done()
			now := time.Now().UTC()
			if tr, err := b.rpc.QueryTraffic(ctx, &pb.TrafficQuery{
				Dimension: "domain",
				Direction: "all",
				Window:    "today",
				Search:    target,
				Until:     timestamppb.New(now),
				Limit:     5,
			}); err == nil {
				if p, err := projection(tr); err == nil {
					delete(p, "nextCursor")
					mu.Lock()
					out["target_traffic"] = p
					mu.Unlock()
				}
			}
		}()
		go func() {
			defer wg.Done()
			now := time.Now().UTC()
			if lg, err := b.rpc.QueryLogObjects(ctx, &pb.LogQuery{
				View:      "activity",
				Dimension: "domain",
				Search:    target,
				From:      timestamppb.New(now.Add(-time.Hour)),
				Until:     timestamppb.New(now),
				Quick:     "all",
				Limit:     10,
			}); err == nil {
				if p, err := projection(lg); err == nil {
					delete(p, "nextCursor")
					mu.Lock()
					out["target_logs"] = p
					mu.Unlock()
				}
			}
		}()
	}

	// 3. Optional active connection/network diagnostic with bounded synchronous wait.
	if mode == "connection" || mode == "network" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			id := s.newOpContext(b)
			var ack *pb.OperationAck
			var err error
			if mode == "connection" {
				ack, err = b.rpc.StartConnectionDiagnostic(ctx, &pb.StartConnectionDiagnosticRequest{Recheck: true, Context: id})
			} else {
				ack, err = b.rpc.StartNetworkDiagnostic(ctx, &pb.StartNetworkDiagnosticRequest{Mode: "quick", Context: id})
			}
			if err != nil {
				mu.Lock()
				out["active_check_error"] = errorCode(err)
				mu.Unlock()
				return
			}
			res := s.waitOperation(ctx, b, ack.OperationId, 8*time.Second)
			mu.Lock()
			out["active_check"] = res
			if purity := extractMCPDiagPurity(res); purity != nil {
				out["purity"] = purity
			}
			mu.Unlock()
		}()
	}

	wg.Wait()
	return out, nil
}

func extractMCPDiagPurity(res map[string]any) map[string]any {
	diag, _ := res["networkDiagnostic"].(map[string]any)
	if diag == nil {
		return nil
	}
	out := map[string]any{
		"score_model": diag["scoreModel"],
		"ceiling":     diag["scoreCeiling"],
	}
	if score, ok := diag["score"].(float64); ok {
		s := int(score)
		out["score"] = s
		tier := "极高风险"
		switch {
		case s >= 90:
			tier = "极度纯净"
		case s >= 80:
			tier = "纯净"
		case s >= 65:
			tier = "中性"
		case s >= 50:
			tier = "偏杂"
		case s >= 30:
			tier = "风险偏高"
		}
		out["tier"] = tier
	} else {
		out["score"] = nil
		out["tier"] = "资料不足"
	}
	var bill []map[string]any
	if facts, ok := diag["facts"].([]any); ok {
		for _, raw := range facts {
			f, _ := raw.(map[string]any)
			if f["group"] == "score_bill" {
				bill = append(bill, map[string]any{
					"label":  f["label"],
					"value":  f["value"],
					"source": f["source"],
					"state":  f["state"],
				})
			}
		}
	}
	if len(bill) > 0 {
		out["bill"] = bill
	}
	return out
}

func (s *Server) handleRoutes(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	routeID := stringArg(args, "route_id", "")
	search := strings.ToLower(stringArg(args, "search", ""))
	includeHidden := boolArg(args, "include_hidden")

	snap, err := b.rpc.GetSnapshot(ctx, &pb.GetSnapshotRequest{})
	if err != nil {
		return nil, err
	}
	public, err := projection(snap)
	if err != nil {
		return nil, err
	}
	all, _ := public["routes"].([]any)
	filtered := make([]any, 0, len(snap.Routes))
	for i, route := range snap.Routes {
		if i >= len(all) {
			break
		}
		if routeID != "" {
			if route.Id == routeID {
				filtered = append(filtered, all[i])
			}
			continue
		}
		if route.Hidden && !includeHidden {
			continue
		}
		if search != "" && !strings.Contains(strings.ToLower(route.Name), search) {
			continue
		}
		filtered = append(filtered, all[i])
	}
	trimmed, truncated := trimSliceToBudget(filtered, 100, arrayByteBudget)
	out := map[string]any{
		"selected_route_id": snap.SelectedRouteId,
		"routes":            trimmed,
		"truncated":         truncated,
	}
	if groups, ok := public["routeGroups"]; ok && routeID == "" {
		out["groups"] = groups
	}

	// If caller drilled into a single route_id, fetch 24h history + today's usage in parallel.
	if routeID != "" {
		if len(filtered) == 0 {
			return nil, errors.New("route_not_found")
		}
		var mu sync.Mutex
		var wg sync.WaitGroup
		wg.Add(2)
		go func() {
			defer wg.Done()
			now := time.Now().UTC()
			if h, err := b.rpc.QueryRouteHistory(ctx, &pb.RouteHistoryRequest{
				RouteId: routeID,
				From:    timestamppb.New(now.Add(-24 * time.Hour)),
				Until:   timestamppb.New(now),
				Limit:   30,
			}); err == nil {
				if p, err := projection(h); err == nil {
					delete(p, "nextCursor")
					mu.Lock()
					out["history_24h"] = p
					mu.Unlock()
				}
			}
		}()
		go func() {
			defer wg.Done()
			if u, err := b.rpc.QueryRouteUsage(ctx, &pb.RouteHistoryRequest{
				RouteId: routeID,
				Window:  "today",
				Limit:   20,
			}); err == nil {
				if p, err := projection(u); err == nil {
					delete(p, "nextCursor")
					mu.Lock()
					out["usage_today"] = p
					mu.Unlock()
				}
			}
		}()
		wg.Wait()
	}
	return out, nil
}

func (s *Server) handleTraffic(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	limit := intArg(args, "limit", 20, 1, 50)
	if rowID := stringArg(args, "row_id", ""); rowID != "" {
		resp, err := b.rpc.QueryTrafficDetail(ctx, &pb.TrafficDetailRequest{
			RowId:     rowID,
			ReadToken: stringArg(args, "read_token", ""),
			Limit:     uint32(limit),
		})
		if err != nil {
			return nil, err
		}
		out, err := projection(resp)
		if err != nil {
			return nil, err
		}
		delete(out, "nextCursor")
		return out, nil
	}
	resp, err := b.rpc.QueryTraffic(ctx, &pb.TrafficQuery{
		Dimension: stringArg(args, "dimension", "application"),
		Direction: stringArg(args, "direction", "all"),
		Window:    stringArg(args, "window", "today"),
		Search:    stringArg(args, "search", ""),
		Until:     timestamppb.New(time.Now().UTC()),
		Limit:     uint32(limit),
	})
	if err != nil {
		return nil, err
	}
	out, err := projection(resp)
	if err != nil {
		return nil, err
	}
	delete(out, "nextCursor")
	if rows, ok := out["rows"].([]any); ok {
		trimmed, truncated := trimSliceToBudget(rows, limit, arrayByteBudget)
		out["rows"] = trimmed
		out["truncated"] = truncated
	}
	return out, nil
}

func (s *Server) handleLogs(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	from, until, err := parseTimeRange(args, time.Hour, 24*time.Hour)
	if err != nil {
		return nil, err
	}
	limit := intArg(args, "limit", 25, 1, 50)
	search := stringArg(args, "search", "")
	quick := stringArg(args, "quick", "all")
	scope := ""
	dimension := "application"
	if quick == "system" {
		scope = "system"
		dimension = "system"
	}
	q := &pb.LogQuery{
		View:      "activity",
		Dimension: dimension,
		Search:    search,
		Level:     stringArg(args, "level", ""),
		RouteId:   stringArg(args, "route_id", ""),
		From:      timestamppb.New(from.Add(-time.Nanosecond)),
		Until:     timestamppb.New(until.Add(-time.Nanosecond)),
		Scope:     scope,
		Quick:     quick,
		Limit:     uint32(limit),
	}

	if recordID, eventID := stringArg(args, "record_id", ""), stringArg(args, "event_id", ""); recordID != "" || eventID != "" {
		resp, err := b.rpc.GetLogDetail(ctx, &pb.LogDetailRequest{
			RecordId: recordID,
			EventId:  eventID,
			Query:    q,
		})
		if err != nil {
			return nil, err
		}
		out, err := projection(resp)
		if err != nil {
			return nil, err
		}
		out["raw_state"] = "not_exposed"
		return out, nil
	}

	// QueryLogs rejects non-empty search; route keyword searches through QueryLogObjects.
	var out map[string]any
	if search != "" {
		resp, err := b.rpc.QueryLogObjects(ctx, q)
		if err != nil {
			return nil, err
		}
		out, err = projection(resp)
		if err != nil {
			return nil, err
		}
	} else {
		resp, err := b.rpc.QueryLogs(ctx, q)
		if err != nil {
			return nil, err
		}
		out, err = projection(resp)
		if err != nil {
			return nil, err
		}
	}
	delete(out, "nextCursor")
	for _, field := range []string{"records", "items", "events", "objects"} {
		if list, ok := out[field].([]any); ok {
			trimmed, truncated := trimSliceToBudget(list, limit, arrayByteBudget)
			out[field] = trimmed
			out["truncated"] = truncated
		}
	}
	return out, nil
}
