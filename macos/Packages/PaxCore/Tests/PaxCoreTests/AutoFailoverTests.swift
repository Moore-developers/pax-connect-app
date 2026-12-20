import Foundation
import PaxClient
import Testing

@testable import PaxCore

@Suite("故障自动切换与规则热更新状态")
@MainActor
struct AutoFailoverTests {
  @Test func parsesFailoverAndExhaustedOperationNotices() {
    let routes = RoutesStore(
      preview: { _, _, _ in throw CancellationError() },
      cancel: { _ in },
      cancelOperation: { _ in },
      editor: { _ in throw CancellationError() },
      command: { _ in "ok" })
    let snap = DaemonSnapshot(
      snapshotVersion: 1, status: .protected,
      routes: [
        NodeProfile(
          id: "r-old", name: "洛杉矶-CF", protocolName: "vless", server: "a.example", port: 443,
          group: "default"),
        NodeProfile(
          id: "r-new", name: "洛杉矶-日常快线", protocolName: "vless", server: "b.example", port: 443,
          group: "default"),
      ],
      currentRoute: nil, todayTraffic: .zero,
      settings: DaemonSettings(autoConnect: false), recentLogs: [], selectedRouteID: "r-old")
    let hs = DaemonHandshake(daemonVersion: "test", protocolVersion: 22, snapshotSeq: 1)
    routes.consume(.ready(hs, snap))
    let store = ConnectionStore(routesStore: routes)
    store.markHandshaked(hs, snapshot: snap)

    store.apply(
      .operation(
        OperationResult(operationID: "auto-failover|r-old|r-new|timeout|190", ok: true, error: nil)))
    #expect(store.latestFailoverNotice?.fromRouteID == "r-old")
    #expect(store.latestFailoverNotice?.fromRouteName == "洛杉矶-CF")
    #expect(store.latestFailoverNotice?.toRouteID == "r-new")
    #expect(store.latestFailoverNotice?.toRouteName == "洛杉矶-日常快线")
    #expect(store.latestFailoverNotice?.latencyMS == 190)
    #expect(store.latestFailoverNotice?.exhausted == false)

    store.apply(
      .operation(
        OperationResult(
          operationID: "auto-failover-exhausted|r-new|unreachable", ok: false, error: nil)))
    #expect(store.latestFailoverNotice?.exhausted == true)
    #expect(store.latestFailoverNotice?.fromRouteName == "洛杉矶-日常快线")

    store.dismissFailoverNotice()
    #expect(store.latestFailoverNotice == nil)
  }

  @Test func routingChangedStaleKeepsProtectedSummary() {
    let store = ConnectionStore(currentPathCommand: { _ in "check" })
    var snap = DaemonSnapshot(
      snapshotVersion: 2, status: .protected, routes: [], currentRoute: nil,
      todayTraffic: .zero, settings: DaemonSettings(autoConnect: false), recentLogs: [])
    snap.currentPathCheck.state = "stale"
    snap.currentPathCheck.cause = "routing_changed"
    store.markHandshaked(
      DaemonHandshake(
        daemonVersion: "test", protocolVersion: 22, snapshotSeq: 2,
        capabilities: ["connection.current_path.v1"]),
      snapshot: snap)
    #expect(store.currentPathSummary(context: .chinese) == "当前通道可用")
    #expect(store.currentPathBadgeState == .success)

    var recoveringSnap = snap
    recoveringSnap.currentPathCheck.state = "stale"
    recoveringSnap.currentPathCheck.cause = "network_changed"
    store.markHandshaked(
      DaemonHandshake(
        daemonVersion: "test", protocolVersion: 22, snapshotSeq: 3,
        capabilities: ["connection.current_path.v1"]),
      snapshot: recoveringSnap)
    #expect(store.currentPathBadgeState == .working)
  }
}
