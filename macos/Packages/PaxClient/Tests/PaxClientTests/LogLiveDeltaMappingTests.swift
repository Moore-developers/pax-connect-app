import Foundation
import PaxProto
import Testing

@testable import PaxClient

@Suite("实时日志增量推送映射与直达")
struct LogLiveDeltaMappingTests {
  @Test("WatchEvent.logLiveDelta 映射保留记录与作废代数")
  func mapsLogLiveDelta() {
    var record = Pax_V1_LogRecord()
    record.recordID = "access:live-1"
    record.eventID = "ev-1"
    record.level = .info
    record.title = "连接已建立"
    record.categoryName = "Safari"
    record.categorySymbol = "app"
    var flow = Pax_V1_FlowRecord()
    flow.key = "live-1"
    flow.domain = "example.com"
    flow.applicationID = "com.apple.Safari"
    record.flow = flow

    var delta = Pax_V1_LogLiveDelta()
    delta.records = [record]
    delta.logDeletionGeneration = 4
    delta.summaryGeneration = "sum-1"
    delta.journalGeneration = "jrn-1"

    var event = Pax_V1_WatchEvent()
    event.seq = 10
    event.snapshotVersion = 10
    event.payload = .logLiveDelta(delta)

    guard let mapped = DaemonEvent(proto: event),
      case .logLiveDelta(let live) = mapped
    else {
      Issue.record("expected .logLiveDelta")
      return
    }
    #expect(live.records.count == 1)
    #expect(live.records[0].recordID == "access:live-1")
    #expect(live.records[0].flow?.domain == "example.com")
    #expect(live.records[0].categorySymbol == "app")
    #expect(live.logDeletionGeneration == 4)
    #expect(live.summaryGeneration == "sum-1")
    #expect(live.journalGeneration == "jrn-1")
  }

  @Test("ConnectionSession 对 logLiveDelta 立即交付，不等待 250ms 批处理")
  func deliversLogLiveDeltaImmediately() async {
    let sleepCalled = LockedFlag()
    let delivered = LockedCount()
    let delta = LogLiveDelta(
      records: [LogRecord()],
      logDeletionGeneration: 1,
      summaryGeneration: "s1",
      journalGeneration: "j1"
    )
    let transport = SingleEventTransport(
      envelope: DaemonEventEnvelope(seq: 1, snapshotVersion: 1, event: .logLiveDelta(delta))
    )
    let session = ConnectionSession(
      transport: transport,
      retrySleep: { _ in },
      batchSleep: { _ in
        sleepCalled.set()
        try await Task.sleep(for: .seconds(5))
      },
      jitter: { 1 }
    )
    await session.run { update in
      if case .events(let events) = update {
        for ev in events {
          if case .logLiveDelta = ev { delivered.inc() }
        }
      }
    }
    #expect(delivered.value == 1)
    #expect(!sleepCalled.value)
  }
}

private final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var flag = false
  func set() {
    lock.lock()
    flag = true
    lock.unlock()
  }
  var value: Bool {
    lock.lock()
    defer { lock.unlock() }
    return flag
  }
}

private final class LockedCount: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func inc() {
    lock.lock()
    count += 1
    lock.unlock()
  }
  var value: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }
}

private struct SingleEventTransport: DaemonTransport {
  let envelope: DaemonEventEnvelope
  func run(
    onReady: @escaping @Sendable (DaemonHandshake, DaemonSnapshot) async throws -> Void,
    onEvent: @escaping @Sendable (DaemonEventEnvelope) async throws -> Void
  ) async throws {
    let handshake = DaemonHandshake(
      daemonVersion: "test", protocolVersion: DaemonConnection.protocolVersion, snapshotSeq: 0,
      capabilities: ["history.logs.v1", "history.logs.live_push.v1"])
    let snapshot = DaemonSnapshot(
      snapshotVersion: 0, status: .off, routes: [], currentRoute: nil,
      todayTraffic: TrafficSnapshot(proto: Pax_V1_TrafficSnapshot()), settings: DaemonSettings(autoConnect: false), recentLogs: [])
    try await onReady(handshake, snapshot)
    try await onEvent(envelope)
    throw ClientError.permissionDenied
  }
}
