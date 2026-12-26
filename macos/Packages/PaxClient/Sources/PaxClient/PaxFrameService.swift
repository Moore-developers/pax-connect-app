import Foundation
import PaxProto
import SwiftProtobuf

/// Zero-gRPC PaxService client over PaxFrameClient (core session, proxy, and route RPCs).
struct PaxFrameService: Sendable {
  let client: PaxFrameClient
  init(_ client: PaxFrameClient) { self.client = client }

  func hello(_ req: Pax_V1_HelloRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_HelloResponse {
    try await client.callProto(msgType: DaemonFrameMsg.hello, request: req, timeout: options.timeout)
  }
  func getSnapshot(_ req: Pax_V1_GetSnapshotRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_Snapshot {
    try await client.callProto(msgType: DaemonFrameMsg.getSnapshot, request: req, timeout: options.timeout)
  }
  func startWatch(_ req: Pax_V1_WatchRequest, options: FrameCallOptions = .defaults) async throws {
    try await client.callProtoVoid(msgType: DaemonFrameMsg.watch, request: req, timeout: options.timeout)
  }
  func setViewVisibility(_ req: Pax_V1_ViewVisibility, options: FrameCallOptions = .defaults) async throws {
    try await client.callProtoVoid(msgType: DaemonFrameMsg.setViewVisibility, request: req, timeout: options.timeout)
  }
  func shutdownAppSession(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws {
    _ = try await client.call(msgType: DaemonFrameMsg.shutdownAppSession, timeout: options.timeout)
  }
  func notifyPowerEvent(_ req: Pax_V1_PowerEventRequest, options: FrameCallOptions = .defaults) async throws {
    try await client.callProtoVoid(msgType: DaemonFrameMsg.notifyPowerEvent, request: req, timeout: options.timeout)
  }
  func getOperation(_ req: Pax_V1_GetOperationRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationState {
    try await client.callProto(msgType: DaemonFrameMsg.getOperation, request: req, timeout: options.timeout)
  }
  func cancelOperation(_ req: Pax_V1_CancelOperationRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.cancelOperation, request: req, timeout: options.timeout)
  }
  func setProxyEnabled(_ req: Pax_V1_SetProxyEnabledRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.setProxyEnabled, request: req, timeout: options.timeout)
  }
  func reconnectProxy(_ req: Google_Protobuf_Empty, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callEmptyProto(msgType: DaemonFrameMsg.reconnectProxy, timeout: options.timeout)
  }
  func selectRoute(_ req: Pax_V1_SelectRouteRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.selectRoute, request: req, timeout: options.timeout)
  }
  func recheckCurrentPath(_ req: Pax_V1_CurrentPathRecheckRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.recheckCurrentPath, request: req, timeout: options.timeout)
  }
  func testRoute(_ req: Pax_V1_TestRouteRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.testRoute, request: req, timeout: options.timeout)
  }
  func previewRoutes(_ req: Pax_V1_PreviewRoutesRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_RoutesPreview {
    try await client.callProto(msgType: DaemonFrameMsg.previewRoutes, request: req, timeout: options.timeout)
  }
  func cancelRoutesPreview(_ req: Pax_V1_CancelRoutesPreviewRequest, options: FrameCallOptions = .defaults) async throws {
    try await client.callProtoVoid(msgType: DaemonFrameMsg.cancelRoutesPreview, request: req, timeout: options.timeout)
  }
  func confirmImportRoutes(_ req: Pax_V1_ConfirmImportRoutesRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.confirmImportRoutes, request: req, timeout: options.timeout)
  }
  func importRoutes(_ req: Pax_V1_ImportRoutesRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_ImportResult {
    try await client.callProto(msgType: DaemonFrameMsg.importRoutes, request: req, timeout: options.timeout)
  }
  func addRoute(_ req: Pax_V1_RouteEditRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.addRoute, request: req, timeout: options.timeout)
  }
  func updateRoute(_ req: Pax_V1_RouteEditRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.updateRoute, request: req, timeout: options.timeout)
  }
  func deleteRoute(_ req: Pax_V1_DeleteRouteRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.deleteRoute, request: req, timeout: options.timeout)
  }
  func deleteRoutes(_ req: Pax_V1_DeleteRoutesRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.deleteRoutes, request: req, timeout: options.timeout)
  }
  func getRouteEditor(_ req: Pax_V1_GetRouteEditorRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_RouteEditor {
    try await client.callProto(msgType: DaemonFrameMsg.getRouteEditor, request: req, timeout: options.timeout)
  }
  func updateRouteTLS(_ req: Pax_V1_UpdateRouteTLSRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.updateRouteTLS, request: req, timeout: options.timeout)
  }
  func confirmRouteTLSBatch(_ req: Pax_V1_ConfirmRouteTLSBatchRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.confirmRouteTLSBatch, request: req, timeout: options.timeout)
  }
  func saveChainRoute(_ req: Pax_V1_SaveChainRouteRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.saveChainRoute, request: req, timeout: options.timeout)
  }
  func saveRouteGroups(_ req: Pax_V1_SaveRouteGroupsRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.saveRouteGroups, request: req, timeout: options.timeout)
  }
  func deleteSubscription(_ req: Pax_V1_DeleteSubscriptionRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.deleteSubscription, request: req, timeout: options.timeout)
  }
  func renameSubscription(_ req: Pax_V1_RenameSubscriptionRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.renameSubscription, request: req, timeout: options.timeout)
  }
  func refreshSubscription(_ req: Pax_V1_RefreshSubscriptionRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.refreshSubscription, request: req, timeout: options.timeout)
  }
  func restoreSubscriptionRoute(_ req: Pax_V1_RestoreSubscriptionRouteRequest, options: FrameCallOptions = .defaults) async throws -> Pax_V1_OperationAck {
    try await client.callProto(msgType: DaemonFrameMsg.restoreSubscriptionRoute, request: req, timeout: options.timeout)
  }
}
