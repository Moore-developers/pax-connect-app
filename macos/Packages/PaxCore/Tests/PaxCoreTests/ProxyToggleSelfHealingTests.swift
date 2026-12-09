import Foundation
import PaxClient
import Synchronization
import Testing

@testable import PaxCore

private final class ToggleCalls: Sendable { let sent = Mutex<[Bool]>([]) }

@Suite("开关代理后台自愈（B1–B4）")
@MainActor
struct ProxyToggleSelfHealingTests {
  private func makeRoutes() -> RoutesStore {
    RoutesStore(
      preview: { _, _, _ in RoutesPreview(token: "", revision: 0, items: []) },
      cancel: { _ in }, cancelOperation: { _ in }, editor: { _ in RouteEdit() },
      command: { _ in "unused" })
  }

  private func makeReadyPayload() -> (DaemonHandshake, DaemonSnapshot) {
    let route = NodeProfile(
      id: "r1", name: "Route 1", protocolName: "vless", server: "1.1.1.1", port: 443, group: "")
    let handshake = DaemonHandshake(
      daemonVersion: "0.1.0", protocolVersion: 4, snapshotSeq: 1,
      capabilities: ["proxy.power", "proxy.core", "paxd.user"])
    let snapshot = DaemonSnapshot(
      snapshotVersion: 1, status: .off, routes: [route], currentRoute: route,
      todayTraffic: .zero, settings: DaemonSettings(autoConnect: false),
      recentLogs: [], selectedRouteID: route.id)
    return (handshake, snapshot)
  }

  @Test("B1: 后台未连接时点开启代理自动拉起并在就绪后无缝执行")
  func toggleTriggersRecoveryAndCompletesOnceConnected() async {
    let calls = ToggleCalls()
    let store = ConnectionStore(
      proxyCommand: { enabled in
        calls.sent.withLock { $0.append(enabled) }
        return "op-1"
      },
      routesStore: makeRoutes()
    )
    store.backendRecoveryWaitTimeout = Duration.milliseconds(500)
    var recoveryCalls = 0
    store.requestBackendRecovery = {
      recoveryCalls += 1
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(20))
        let (handshake, snapshot) = self.makeReadyPayload()
        store.consume(.ready(handshake, snapshot))
      }
    }

    await store.setProxyFromWorkbench(true)

    #expect(recoveryCalls == 1)
    #expect(store.connection == .connected)
    #expect(calls.sent.withLock { $0 } == [true])
  }

  @Test("B1 超时: 后台无法拉起时在预算内干净退出，不卡死")
  func toggleExitsCleanlyWhenRecoveryFails() async {
    let store = ConnectionStore(proxyCommand: { _ in "op-should-not-run" })
    store.backendRecoveryWaitTimeout = Duration.milliseconds(80)
    var recoveryCalls = 0
    store.requestBackendRecovery = {
      recoveryCalls += 1
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(15))
        store.consume(.failed(.unavailable))
      }
    }

    await store.setProxyFromWorkbench(true)

    #expect(recoveryCalls == 1)
    #expect(store.connection == .failed)
  }

  @Test("B4: pax-core 失联返回 core_unavailable 时触发重新授权拉起")
  func coreUnavailableTriggersAuthorizationRecovery() async {
    let store = ConnectionStore(
      proxyCommand: { _ in "op-core" },
      routesStore: makeRoutes()
    )
    let (handshake, snapshot) = makeReadyPayload()
    store.consume(.ready(handshake, snapshot))

    var authPrompted = 0
    store.requestAuthorization = { authPrompted += 1 }

    await store.setProxyFromWorkbench(true)
    store.apply(
      .operation(
        OperationResult(
          operationID: "op-core",
          ok: false,
          error: ProductError(code: "core_unavailable"))))

    #expect(authPrompted == 1)
    #expect(store.needsServiceAuthorization == true)
  }
}
