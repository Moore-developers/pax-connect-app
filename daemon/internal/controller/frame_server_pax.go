package controller

import (
	"context"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/ipc"
)

func dispatchPaxService(ctx context.Context, srv pb.PaxServiceServer, msgType uint16, payload []byte) (proto.Message, error) {
	if srv == nil {
		return nil, status.Error(codes.Unimplemented, "pax_service_unavailable")
	}
	switch msgType {
	case ipc.DaemonMsgHello:
		return callUnary(ctx, payload, srv.Hello)
	case ipc.DaemonMsgGetSnapshot:
		return callUnary(ctx, payload, srv.GetSnapshot)
	case ipc.DaemonMsgSetViewVisibility:
		return callUnary(ctx, payload, srv.SetViewVisibility)
	case ipc.DaemonMsgShutdownAppSession:
		return callEmpty(ctx, srv.ShutdownAppSession)
	case ipc.DaemonMsgNotifyPowerEvent:
		return callUnary(ctx, payload, srv.NotifyPowerEvent)
	case ipc.DaemonMsgGetOperation:
		return callUnary(ctx, payload, srv.GetOperation)
	case ipc.DaemonMsgCancelOperation:
		return callUnary(ctx, payload, srv.CancelOperation)
	case ipc.DaemonMsgSetProxyEnabled:
		return callUnary(ctx, payload, srv.SetProxyEnabled)
	case ipc.DaemonMsgReconnectProxy:
		return callEmpty(ctx, srv.ReconnectProxy)
	case ipc.DaemonMsgSelectRoute:
		return callUnary(ctx, payload, srv.SelectRoute)
	case ipc.DaemonMsgRecheckCurrentPath:
		return callUnary(ctx, payload, srv.RecheckCurrentPath)
	case ipc.DaemonMsgTestRoute:
		return callUnary(ctx, payload, srv.TestRoute)
	case ipc.DaemonMsgPreviewRoutes:
		return callUnary(ctx, payload, srv.PreviewRoutes)
	case ipc.DaemonMsgCancelRoutesPreview:
		return callUnary(ctx, payload, srv.CancelRoutesPreview)
	case ipc.DaemonMsgConfirmImportRoutes:
		return callUnary(ctx, payload, srv.ConfirmImportRoutes)
	case ipc.DaemonMsgImportRoutes:
		return callUnary(ctx, payload, srv.ImportRoutes)
	case ipc.DaemonMsgAddRoute:
		return callUnary(ctx, payload, srv.AddRoute)
	case ipc.DaemonMsgUpdateRoute:
		return callUnary(ctx, payload, srv.UpdateRoute)
	case ipc.DaemonMsgDeleteRoute:
		return callUnary(ctx, payload, srv.DeleteRoute)
	case ipc.DaemonMsgDeleteRoutes:
		return callUnary(ctx, payload, srv.DeleteRoutes)
	case ipc.DaemonMsgGetRouteEditor:
		return callUnary(ctx, payload, srv.GetRouteEditor)
	case ipc.DaemonMsgUpdateRouteTLS:
		return callUnary(ctx, payload, srv.UpdateRouteTLS)
	case ipc.DaemonMsgConfirmRouteTLSBatch:
		return callUnary(ctx, payload, srv.ConfirmRouteTLSBatch)
	case ipc.DaemonMsgSaveChainRoute:
		return callUnary(ctx, payload, srv.SaveChainRoute)
	case ipc.DaemonMsgSaveRouteGroups:
		return callUnary(ctx, payload, srv.SaveRouteGroups)
	case ipc.DaemonMsgDeleteSubscription:
		return callUnary(ctx, payload, srv.DeleteSubscription)
	case ipc.DaemonMsgRenameSubscription:
		return callUnary(ctx, payload, srv.RenameSubscription)
	case ipc.DaemonMsgRefreshSubscription:
		return callUnary(ctx, payload, srv.RefreshSubscription)
	case ipc.DaemonMsgRestoreSubscriptionRoute:
		return callUnary(ctx, payload, srv.RestoreSubscriptionRoute)
	case ipc.DaemonMsgQueryRouteHistory:
		return callUnary(ctx, payload, srv.QueryRouteHistory)
	case ipc.DaemonMsgQueryRouteUsage:
		return callUnary(ctx, payload, srv.QueryRouteUsage)
	case ipc.DaemonMsgUpdateSettings:
		return callUnary(ctx, payload, srv.UpdateSettings)
	case ipc.DaemonMsgGetNetworkPrivacy:
		return callEmpty(ctx, srv.GetNetworkPrivacy)
	case ipc.DaemonMsgSaveNetworkPrivacy:
		return callUnary(ctx, payload, srv.SaveNetworkPrivacy)
	case ipc.DaemonMsgGetMeasurementPreferences:
		return callEmpty(ctx, srv.GetMeasurementPreferences)
	case ipc.DaemonMsgSaveMeasurementPreferences:
		return callUnary(ctx, payload, srv.SaveMeasurementPreferences)
	case ipc.DaemonMsgEvaluateMeasurementPrefs:
		return callUnary(ctx, payload, srv.EvaluateMeasurementPreferences)
	case ipc.DaemonMsgGetPhysicalEgress:
		return callEmpty(ctx, srv.GetPhysicalEgress)
	case ipc.DaemonMsgGetTrafficPathDiagnostics:
		return callEmpty(ctx, srv.GetTrafficPathDiagnostics)
	case ipc.DaemonMsgDiagnoseConnection:
		return callUnary(ctx, payload, srv.DiagnoseConnection)
	case ipc.DaemonMsgDiagnoseNetwork:
		return callUnary(ctx, payload, srv.DiagnoseNetwork)
	case ipc.DaemonMsgInspectEnvironment:
		return callUnary(ctx, payload, srv.InspectEnvironment)
	case ipc.DaemonMsgStartConnectionDiagnostic:
		return callUnary(ctx, payload, srv.StartConnectionDiagnostic)
	case ipc.DaemonMsgStartNetworkDiagnostic:
		return callUnary(ctx, payload, srv.StartNetworkDiagnostic)
	case ipc.DaemonMsgQueryCFCandidates:
		return callEmpty(ctx, srv.QueryCFCandidates)
	case ipc.DaemonMsgValidateCFCandidate:
		return callUnary(ctx, payload, srv.ValidateCFCandidate)
	case ipc.DaemonMsgQueryCFWorkspace:
		return callUnary(ctx, payload, srv.QueryCFWorkspace)
	case ipc.DaemonMsgRunCFTask:
		return callUnary(ctx, payload, srv.RunCFTask)
	case ipc.DaemonMsgQueryRoutingRules:
		return callEmpty(ctx, srv.QueryRoutingRules)
	case ipc.DaemonMsgQueryRoutingLibrary:
		return callEmpty(ctx, srv.QueryRoutingLibrary)
	case ipc.DaemonMsgQueryRoutingProcesses:
		return callEmpty(ctx, srv.QueryRoutingProcesses)
	case ipc.DaemonMsgQueryGeoRules:
		return callUnary(ctx, payload, srv.QueryGeoRules)
	case ipc.DaemonMsgMutateRoutingLibrary:
		return callUnary(ctx, payload, srv.MutateRoutingLibrary)
	case ipc.DaemonMsgQueryObjectIcon:
		return callUnary(ctx, payload, srv.QueryObjectIcon)
	case ipc.DaemonMsgBatchQueryObjectIcons:
		return callUnary(ctx, payload, srv.BatchQueryObjectIcons)
	case ipc.DaemonMsgQueryLogs:
		return callUnary(ctx, payload, srv.QueryLogs)
	case ipc.DaemonMsgQueryLogObjects:
		return callUnary(ctx, payload, srv.QueryLogObjects)
	case ipc.DaemonMsgQueryLogUpdates:
		return callUnary(ctx, payload, srv.QueryLogUpdates)
	case ipc.DaemonMsgGetLogDetail:
		return callUnary(ctx, payload, srv.GetLogDetail)
	case ipc.DaemonMsgClearLogs:
		return callUnary(ctx, payload, srv.ClearLogs)
	case ipc.DaemonMsgQueryTraffic:
		return callUnary(ctx, payload, srv.QueryTraffic)
	case ipc.DaemonMsgQueryTrafficDetail:
		return callUnary(ctx, payload, srv.QueryTrafficDetail)
	case ipc.DaemonMsgGetTrafficAlerts:
		return callEmpty(ctx, srv.GetTrafficAlerts)
	case ipc.DaemonMsgSaveTrafficAlertSettings:
		return callUnary(ctx, payload, srv.SaveTrafficAlertSettings)
	case ipc.DaemonMsgQueryEngineMetrics:
		return callEmpty(ctx, srv.QueryEngineMetrics)
	default:
		return nil, status.Error(codes.Unimplemented, "unknown_pax_msg")
	}
}
