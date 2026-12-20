import Foundation
import PaxProto
import SwiftProtobuf

/// Zero-gRPC PaxService query, diagnostics, routing, and telemetry RPCs over PaxFrameClient.
extension PaxFrameService {
  func queryRouteHistory(_ req: Pax_V1_RouteHistoryRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_RouteHistoryResponse {
    try await client.callProto(msgType: DaemonFrameMsg.queryRouteHistory, request: req, timeout: options.timeout)
  }
  func queryRouteUsage(_ req: Pax_V1_RouteHistoryRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_RouteUsageResponse {
    try await client.callProto(msgType: DaemonFrameMsg.queryRouteUsage, request: req, timeout: options.timeout)
  }
  func updateSettings(_ req: Pax_V1_UpdateSettingsRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.updateSettings, request: req, timeout: options.timeout)
  }
  func getNetworkPrivacy(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_NetworkPrivacy {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.getNetworkPrivacy, timeout: options.timeout)
  }
  func saveNetworkPrivacy(_ req: Pax_V1_NetworkPrivacy, options: FrameCallOptions = .defaults) async throws -> Pax_V1_NetworkPrivacy {
    try await client.callProto(msgType: DaemonFrameMsg.saveNetworkPrivacy, request: req, timeout: options.timeout)
  }
  func getMeasurementPreferences(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_MeasurementPreferences {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.getMeasurementPreferences, timeout: options.timeout)
  }
  func saveMeasurementPreferences(_ req: Pax_V1_MeasurementPreferences, options: FrameCallOptions = .defaults) async throws -> Pax_V1_MeasurementPreferences {
    try await client.callProto(msgType: DaemonFrameMsg.saveMeasurementPreferences, request: req, timeout: options.timeout)
  }
  func evaluateMeasurementPreferences(_ req: Pax_V1_TestRouteRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.evaluateMeasurementPreferences, request: req, timeout: options.timeout)
  }
  func getPhysicalEgress(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_PhysicalEgress {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.getPhysicalEgress, timeout: options.timeout)
  }
  func getTrafficPathDiagnostics(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_TrafficPathDiagnostics {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.getTrafficPathDiagnostics, timeout: options.timeout)
  }
  func diagnoseConnection(_ req: Pax_V1_ConnectionDiagnosticRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_TrafficPathDiagnostics {
    try await client.callProto(msgType: DaemonFrameMsg.diagnoseConnection, request: req, timeout: options.timeout)
  }
  func diagnoseNetwork(_ req: Pax_V1_NetworkDiagnosticRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_NetworkDiagnosticReport {
    try await client.callProto(msgType: DaemonFrameMsg.diagnoseNetwork, request: req, timeout: options.timeout)
  }
  func inspectEnvironment(_ req: Pax_V1_EnvironmentDiagnosticRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_EnvironmentDiagnosticReport {
    try await client.callProto(msgType: DaemonFrameMsg.inspectEnvironment, request: req, timeout: options.timeout)
  }
  func startConnectionDiagnostic(_ req: Pax_V1_StartConnectionDiagnosticRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.startConnectionDiagnostic, request: req, timeout: options.timeout)
  }
  func startNetworkDiagnostic(_ req: Pax_V1_StartNetworkDiagnosticRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.startNetworkDiagnostic, request: req, timeout: options.timeout)
  }
  func queryCFCandidates(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_CFCandidates {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.queryCFCandidates, timeout: options.timeout)
  }
  func validateCFCandidate(_ req: Pax_V1_CFValidationRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_CFCandidate {
    try await client.callProto(msgType: DaemonFrameMsg.validateCFCandidate, request: req, timeout: options.timeout)
  }
  func queryCFWorkspace(_ req: Pax_V1_CFWorkspaceRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_CFWorkspace {
    try await client.callProto(msgType: DaemonFrameMsg.queryCFWorkspace, request: req, timeout: options.timeout)
  }
  func runCFTask(_ req: Pax_V1_CFTaskRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.runCFTask, request: req, timeout: options.timeout)
  }
  func queryRoutingRules(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_RoutingRulesSnapshot {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.queryRoutingRules, timeout: options.timeout)
  }
  func queryRoutingLibrary(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_RoutingLibrarySnapshot {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.queryRoutingLibrary, timeout: options.timeout)
  }
  func queryRoutingProcesses(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_RoutingProcessCandidates {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.queryRoutingProcesses, timeout: options.timeout)
  }
  func queryGeoRules(_ req: Pax_V1_GeoRulesQuery, options: FrameCallOptions = .defaults) async throws -> Pax_V1_GeoRulesPage {
    try await client.callProto(msgType: DaemonFrameMsg.queryGeoRules, request: req, timeout: options.timeout)
  }
  func mutateRoutingLibrary(_ req: Pax_V1_RoutingMutationRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_RoutingLibrarySnapshot {
    try await client.callProto(msgType: DaemonFrameMsg.mutateRoutingLibrary, request: req, timeout: options.timeout)
  }
  func queryObjectIcon(_ req: Pax_V1_ObjectIconRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_ObjectIconResult {
    try await client.callProto(msgType: DaemonFrameMsg.queryObjectIcon, request: req, timeout: options.timeout)
  }
  func batchQueryObjectIcons(_ req: Pax_V1_BatchObjectIconRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_BatchObjectIconResult {
    try await client.callProto(msgType: DaemonFrameMsg.batchQueryObjectIcons, request: req, timeout: options.timeout)
  }
  func queryLogs(_ req: Pax_V1_LogQuery, options: FrameCallOptions = .defaults) async throws -> Pax_V1_LogPage {
    try await client.callProto(msgType: DaemonFrameMsg.queryLogs, request: req, timeout: options.timeout)
  }
  func queryLogObjects(_ req: Pax_V1_LogQuery, options: FrameCallOptions = .defaults) async throws -> Pax_V1_LogObjectPage {
    try await client.callProto(msgType: DaemonFrameMsg.queryLogObjects, request: req, timeout: options.timeout)
  }
  func queryLogUpdates(_ req: Pax_V1_LogUpdateRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_LogUpdatePage {
    try await client.callProto(msgType: DaemonFrameMsg.queryLogUpdates, request: req, timeout: options.timeout)
  }
  func getLogDetail(_ req: Pax_V1_LogDetailRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_LogDetail {
    try await client.callProto(msgType: DaemonFrameMsg.getLogDetail, request: req, timeout: options.timeout)
  }
  func clearLogs(_ req: Pax_V1_ClearLogsRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.clearLogs, request: req, timeout: options.timeout)
  }
  func queryTraffic(_ req: Pax_V1_TrafficQuery, options: FrameCallOptions = .defaults) async throws -> Pax_V1_TrafficPage {
    try await client.callProto(msgType: DaemonFrameMsg.queryTraffic, request: req, timeout: options.timeout)
  }
  func queryTrafficDetail(_ req: Pax_V1_TrafficDetailRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_TrafficDetail {
    try await client.callProto(msgType: DaemonFrameMsg.queryTrafficDetail, request: req, timeout: options.timeout)
  }
  func getTrafficAlerts(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_TrafficAlertState {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.getTrafficAlerts, timeout: options.timeout)
  }
  func saveTrafficAlertSettings(_ req: Pax_V1_TrafficAlertSettings, options: FrameCallOptions = .defaults) async throws -> Pax_V1_TrafficAlertState {
    try await client.callProto(msgType: DaemonFrameMsg.saveTrafficAlertSettings, request: req, timeout: options.timeout)
  }
  func queryEngineMetrics(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_EngineMetrics {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.queryEngineMetrics, timeout: options.timeout)
  }
}
