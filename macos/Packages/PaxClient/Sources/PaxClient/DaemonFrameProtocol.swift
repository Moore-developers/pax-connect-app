import Foundation
import PaxProto
import SwiftProtobuf

/// Canonical message type IDs matching Go `daemon/internal/ipc/daemon_msg.go`.
enum DaemonFrameMsg {
  static let hello: UInt16 = 1
  static let getSnapshot: UInt16 = 2
  static let watch: UInt16 = 3
  static let watchEvent: UInt16 = 4
  static let watchEnd: UInt16 = 5
  static let setViewVisibility: UInt16 = 6
  static let shutdownAppSession: UInt16 = 7
  static let notifyPowerEvent: UInt16 = 8
  static let getOperation: UInt16 = 9
  static let cancelOperation: UInt16 = 10
  static let setProxyEnabled: UInt16 = 11
  static let reconnectProxy: UInt16 = 12
  static let selectRoute: UInt16 = 13
  static let recheckCurrentPath: UInt16 = 14
  static let testRoute: UInt16 = 15
  static let previewRoutes: UInt16 = 16
  static let cancelRoutesPreview: UInt16 = 17
  static let confirmImportRoutes: UInt16 = 18
  static let importRoutes: UInt16 = 19
  static let addRoute: UInt16 = 20
  static let updateRoute: UInt16 = 21
  static let deleteRoute: UInt16 = 22
  static let deleteRoutes: UInt16 = 23
  static let getRouteEditor: UInt16 = 24
  static let updateRouteTLS: UInt16 = 27
  static let confirmRouteTLSBatch: UInt16 = 28
  static let saveChainRoute: UInt16 = 29
  static let saveRouteGroups: UInt16 = 30
  static let deleteSubscription: UInt16 = 31
  static let refreshSubscription: UInt16 = 32
  static let restoreSubscriptionRoute: UInt16 = 33
  static let queryRouteHistory: UInt16 = 34
  static let queryRouteUsage: UInt16 = 35
  static let updateSettings: UInt16 = 36
  static let getNetworkPrivacy: UInt16 = 37
  static let saveNetworkPrivacy: UInt16 = 38
  static let getMeasurementPreferences: UInt16 = 39
  static let saveMeasurementPreferences: UInt16 = 40
  static let evaluateMeasurementPreferences: UInt16 = 41
  static let getPhysicalEgress: UInt16 = 42
  static let getTrafficPathDiagnostics: UInt16 = 43
  static let diagnoseConnection: UInt16 = 44
  static let diagnoseNetwork: UInt16 = 45
  static let inspectEnvironment: UInt16 = 46
  static let startConnectionDiagnostic: UInt16 = 47
  static let startNetworkDiagnostic: UInt16 = 48
  static let queryCFCandidates: UInt16 = 50
  static let validateCFCandidate: UInt16 = 51
  static let queryCFWorkspace: UInt16 = 52
  static let runCFTask: UInt16 = 53
  static let queryRoutingRules: UInt16 = 56
  static let queryRoutingLibrary: UInt16 = 57
  static let queryRoutingProcesses: UInt16 = 58
  static let queryGeoRules: UInt16 = 59
  static let mutateRoutingLibrary: UInt16 = 60
  static let queryObjectIcon: UInt16 = 61
  static let batchQueryObjectIcons: UInt16 = 62
  static let queryLogs: UInt16 = 63
  static let queryLogObjects: UInt16 = 64
  static let queryLogUpdates: UInt16 = 65
  static let getLogDetail: UInt16 = 66
  static let clearLogs: UInt16 = 67
  static let queryTraffic: UInt16 = 68
  static let queryTrafficDetail: UInt16 = 69
  static let getTrafficAlerts: UInt16 = 70
  static let saveTrafficAlertSettings: UInt16 = 71
  static let queryEngineMetrics: UInt16 = 72
  static let renameSubscription: UInt16 = 73

  // Engine Push Events (400..499, ReqID == 0, Stage 3)
  static let storeCommitted: UInt16 = 401
  static let userAlert: UInt16 = 402
  static let liveTrafficWake: UInt16 = 403
}

/// Bitmask matching Go `ipc.StoreDomain*` carried inside 16-byte `DaemonFrameMsg.storeCommitted`.
public enum PaxStoreDomainMask {
  public static let traffic: UInt32 = 1 << 0
  public static let logs: UInt32 = 1 << 1
  public static let aiUsage: UInt32 = 1 << 2
  public static let routes: UInt32 = 1 << 3

  public static func decode(_ data: Data) -> (mask: UInt32, revision: UInt64)? {
    guard data.count >= 16 else { return nil }
    let b = [UInt8](data.prefix(16))
    let mask =
      (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
    let rev =
      (UInt64(b[8]) << 56) | (UInt64(b[9]) << 48) | (UInt64(b[10]) << 40) | (UInt64(b[11]) << 32)
      | (UInt64(b[12]) << 24) | (UInt64(b[13]) << 16) | (UInt64(b[14]) << 8) | UInt64(b[15])
    return (mask, rev)
  }
}
