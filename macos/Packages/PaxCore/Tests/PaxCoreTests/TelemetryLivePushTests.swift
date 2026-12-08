import Foundation
import PaxClient
import Testing

@testable import PaxCore

@Suite("TelemetryStore 实时日志直推分发")
@MainActor
struct TelemetryLivePushTests {
  @Test("代数匹配时立即回调，不匹配时丢弃")
  func verifiesGenerationsBeforeDelivery() {
    let store = TelemetryStore()
    var history = HistoryState()
    history.logDeletionGeneration = 3
    history.summaryGeneration = "sum-a"
    history.journalGeneration = "jrn-a"

    var snapshot = DaemonSnapshot(
      snapshotVersion: 1, status: .protected, routes: [], currentRoute: nil,
      todayTraffic: TrafficSnapshot(
        uploadBytes: 0, downloadBytes: 0, proxiedBytes: 0, directBytes: 0, unclassifiedBytes: 0,
        activeConnections: 0),
      settings: DaemonSettings(autoConnect: false), recentLogs: [])
    snapshot.history = history
    let handshake = DaemonHandshake(
      daemonVersion: "test", protocolVersion: DaemonConnection.protocolVersion, snapshotSeq: 1,
      capabilities: ["history.logs.v1", "history.logs.live_push.v1"])
    store.consume(.ready(handshake, snapshot))

    #expect(store.liveLogPushAvailable)

    var received: [LogLiveDelta] = []
    store.onLiveLogDelta = { delta in received.append(delta) }

    var rec = LogRecord()
    rec.recordID = "access:1"
    let matching = LogLiveDelta(
      records: [rec], logDeletionGeneration: 3, summaryGeneration: "sum-a", journalGeneration: "jrn-a")
    let staleDeletion = LogLiveDelta(
      records: [rec], logDeletionGeneration: 2, summaryGeneration: "sum-a", journalGeneration: "jrn-a")
    let staleSummary = LogLiveDelta(
      records: [rec], logDeletionGeneration: 3, summaryGeneration: "sum-old", journalGeneration: "jrn-a")

    store.consume(.events([.logLiveDelta(staleDeletion), .logLiveDelta(staleSummary), .logLiveDelta(matching)]))

    #expect(received.count == 1)
    #expect(received[0].records.first?.recordID == "access:1")
  }
}
