import Testing

@testable import PaxCore

@Suite("当前通道恢复状态") @MainActor
struct CurrentPathPresentationTests {
  private func store(state: String, cause: String = "") -> ConnectionStore {
    let store = ConnectionStore(currentPathCommand: { _ in "check" })
    var snapshot = DaemonSnapshot(
      snapshotVersion: 1, status: .degraded, routes: [], currentRoute: nil,
      todayTraffic: .zero, settings: DaemonSettings(autoConnect: false), recentLogs: [],
      degradedReason: .init(code: "protection_unverified"))
    snapshot.currentPathCheck.state = state
    snapshot.currentPathCheck.cause = cause
    store.markHandshaked(
      DaemonHandshake(
        daemonVersion: "test", protocolVersion: 22, snapshotSeq: 1,
        capabilities: ["connection.current_path.v1", "connection.current_path.wake.v1"]),
      snapshot: snapshot)
    return store
  }

  @Test("网络等待不冒充已连接，区分 Wi-Fi 断开与有线断网")
  func waiting() {
    let value = store(state: "waiting_network")
    #expect(value.currentPathSummary == "网络已断开 · 连网后自动恢复")
    #expect(value.canCheckCurrentPath)
    let wifi = store(state: "waiting_network", cause: "wifi_disconnected")
    #expect(wifi.currentPathSummary == "Wi-Fi 已断开 · 连网后自动恢复")
    let failed = store(state: "failed", cause: "egress_unconfirmed")
    #expect(failed.currentPathSummary == "当前线路已断开")
    let recovering = store(state: "checking", cause: "network_recovering")
    #expect(recovering.currentPathSummary == "正在恢复网络…")
    let connecting = store(state: "checking", cause: "")
    #expect(connecting.currentPathSummary == "正在连接…")
  }

  @Test("休眠证据不请求公网，等待超时不声称全网断开")
  func sleepingAndTimeout() {
    let sleeping = store(state: "stale", cause: "device_sleeping")
    #expect(sleeping.currentPathSummary == "系统休眠 · 通道尚未验证")
    #expect(!sleeping.canCheckCurrentPath)
    let timeout = store(state: "inconclusive", cause: "physical_network_wait")
    #expect(timeout.currentPathSummary == "网络已断开 · 连网后自动恢复")
    #expect(!timeout.feedback.contains { $0.id == "current-path" })
  }

  @Test("链式代理前置跳失败直接点名前置线路和原因，不显示含糊的暂未确认")
  func chainFrontFailureNamesFrontHop() {
    let front = NodeProfile(
      id: "front-1", name: "洛杉矶-CF", protocolName: "vmess", server: "104.18.36.230", port: 443,
      group: "local")
    let final = NodeProfile(
      id: "final-1", name: "美国 AT&T", protocolName: "vless", server: "u14.example.com", port: 443,
      group: "sub")
    let chain = NodeProfile(
      id: "chain-1", name: "洛杉矶-CF → 美国 AT&T", protocolName: "vless", server: "u14.example.com",
      port: 443, group: "local", chain: .init(frontID: front.id, finalID: final.id))
    let store = ConnectionStore(currentPathCommand: { _ in "check" })
    var snapshot = DaemonSnapshot(
      snapshotVersion: 1, status: .degraded, routes: [front, final, chain], currentRoute: chain,
      todayTraffic: .zero, settings: DaemonSettings(autoConnect: false), recentLogs: [],
      degradedReason: .init(code: "protection_unverified"))
    snapshot.currentPathCheck.routeID = chain.id
    snapshot.currentPathCheck.state = "failed"
    snapshot.currentPathCheck.cause = "chain_front_unreachable"
    store.markHandshaked(
      DaemonHandshake(
        daemonVersion: "test", protocolVersion: 22, snapshotSeq: 1,
        capabilities: ["connection.current_path.v1", "connection.current_path.wake.v1"]),
      snapshot: snapshot)
    let item = store.feedback.first { $0.id == "current-path" }
    #expect(item?.title == "链式线路连接失败")
    #expect(item?.detail.contains("洛杉矶-CF") == true)
    #expect(item?.detail.contains("前置线路") == true)
  }
}
