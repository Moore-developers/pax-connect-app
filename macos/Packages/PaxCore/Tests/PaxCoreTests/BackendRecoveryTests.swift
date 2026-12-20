import Testing

@testable import PaxCore

@MainActor @Suite("后台恢复入口")
struct BackendRecoveryTests {
  @Test("断线保留代理快照；恢复动作不发送代理命令，恢复中拒绝重复点击")
  func recoveryAdmission() {
    let store = ConnectionStore()
    store.apply(
      .snapshot(
        .init(
          snapshotVersion: 3, status: .protected, routes: [], currentRoute: nil,
          todayTraffic: .zero, settings: .init(autoConnect: false), recentLogs: [])))
    var recoveries = 0
    store.requestBackendRecovery = {
      recoveries += 1
      store.setBackendRecoveryInProgress(true)
    }
    store.consume(.failed(.serviceIdentityUnknown))
    #expect(store.status == .protected)
    #expect(store.unresolvedFeedback.first?.action == .recoverBackend)
    #expect(store.unresolvedFeedback.first?.detail.contains("当前 App") == true)
    store.recoverBackend()
    store.recoverBackend()
    #expect(recoveries == 1)
    store.setBackendRecoveryInProgress(false)
    store.consume(
      .ready(
        .init(daemonVersion: "new", protocolVersion: 40, snapshotSeq: 0),
        .init(
          snapshotVersion: 0, status: .degraded, routes: [], currentRoute: nil, todayTraffic: .zero,
          settings: .init(autoConnect: false), recentLogs: [],
          degradedReason: .init(code: "runtime_observation_unavailable"))))
    store.recoverBackend()
    #expect(recoveries == 1)
    #expect(store.connection == .connected)
    #expect(store.status == .degraded)
  }

  @Test("AI配置与后台引擎解耦，默认由短生命周期 pax-ai-helper 独立可用")
  func profilesDecoupledFromEngine() async {
    let store = AIProfilesStore(helper: .shared)
    #expect(store.available)
    #expect(store.historySupported)
    let preview = AIProfilesStore(preview: nil)
    #expect(!preview.available)
    let plan = await preview.plan(.codex, profile: nil)
    #expect(plan == nil)
    #expect(preview.error == "后台连接已断开，请恢复后台后重试")
  }

  @Test("首次冷启动期间抑制断连告警，首帧就绪或失败后自动复位")
  func initialLaunchSuppressesDisconnectAlert() {
    let store = ConnectionStore()
    store.setInitialBackendLaunchInProgress(true)
    store.setBackendRecoveryInProgress(true)
    #expect(store.unresolvedFeedback.isEmpty)
    store.consume(.connecting)
    #expect(store.unresolvedFeedback.isEmpty)
    store.consume(
      .ready(
        .init(daemonVersion: "new", protocolVersion: 54, snapshotSeq: 0),
        .init(
          snapshotVersion: 0, status: .off, routes: [], currentRoute: nil, todayTraffic: .zero,
          settings: .init(autoConnect: false), recentLogs: [])))
    #expect(!store.initialBackendLaunchInProgress)
    #expect(store.connection == .connected)

    // Subsequent mid-session disconnect surfaces the connection issue normally.
    store.consume(.disconnected)
    #expect(store.unresolvedFeedback.first?.id == "connection")
  }
}
