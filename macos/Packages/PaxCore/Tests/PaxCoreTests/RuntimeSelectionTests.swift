import Synchronization
import Testing

@testable import PaxCore

@MainActor struct RuntimeSelectionTests {
  @Test func runtimeCapabilityEnablesSwitchAndCancelKeepsAuthoritativeSelection() async throws {
    let cancelled = Mutex<[String]>([])
    let routes = RoutesStore(
      preview: { _, _, _ in RoutesPreview(token: "", revision: 0, items: []) },
      cancel: { _ in }, cancelOperation: { id in cancelled.withLock { $0.append(id) } },
      editor: { _ in RouteEdit() }, command: { _ in "switch" })
    let store = ConnectionStore(routesStore: routes)
    let a = NodeProfile(
      id: "a", name: "A", protocolName: "trojan", server: "example.test", port: 443, group: "local")
    let b = NodeProfile(
      id: "b", name: "B", protocolName: "trojan", server: "example.test", port: 443, group: "local")
    let snapshot = DaemonSnapshot(
      snapshotVersion: 1, status: .degraded, routes: [a, b], currentRoute: a,
      todayTraffic: .zero, settings: DaemonSettings(autoConnect: false), recentLogs: [],
      selectedRouteID: "a")
    store.consume(
      .ready(
        DaemonHandshake(
          daemonVersion: "test", protocolVersion: 4, snapshotSeq: 1,
          capabilities: ["routes.select.off"]), snapshot))
    #expect(!store.canSelectRoute)
    store.consume(
      .ready(
        DaemonHandshake(
          daemonVersion: "test", protocolVersion: 4, snapshotSeq: 1,
          capabilities: ["routes.select.off", "routes.select.running"]), snapshot))
    #expect(store.canSelectRoute)
    await store.selectRoute("b")
    #expect(routes.selectedRouteID == "a")
    try await routes.cancelSelection()
    #expect(cancelled.withLock { $0 } == ["switch"])
    #expect(routes.selectedRouteID == "a")
    store.consume(
      .events([
        .operation(
          OperationResult(
            operationID: "switch", ok: false, error: ProductError(code: "operation_cancelled")))
      ]))
    #expect(routes.selectedRouteID == "a")
    #expect(routes.selectionError?.code == "operation_cancelled")
  }

  @Test func rapidSelectionSupersedesInFlightSwitchWithoutFlashingCancelledError() async {
    let issued = Mutex<[String]>([])
    let routes = RoutesStore(
      preview: { _, _, _ in RoutesPreview(token: "", revision: 0, items: []) },
      cancel: { _ in }, cancelOperation: { _ in }, editor: { _ in RouteEdit() },
      command: { intent in
        if case .select(let route) = intent {
          let op = "switch-" + route.id
          issued.withLock { $0.append(op) }
          return op
        }
        return "other"
      })
    let store = ConnectionStore(routesStore: routes)
    let a = NodeProfile(
      id: "a", name: "A", protocolName: "trojan", server: "example.test", port: 443, group: "local")
    let b = NodeProfile(
      id: "b", name: "B", protocolName: "trojan", server: "example.test", port: 443, group: "local")
    let c = NodeProfile(
      id: "c", name: "C", protocolName: "trojan", server: "example.test", port: 443, group: "local")
    let snapshot = DaemonSnapshot(
      snapshotVersion: 1, status: .degraded, routes: [a, b, c], currentRoute: a,
      todayTraffic: .zero, settings: DaemonSettings(autoConnect: false), recentLogs: [],
      selectedRouteID: "a")
    store.consume(
      .ready(
        DaemonHandshake(
          daemonVersion: "test", protocolVersion: 4, snapshotSeq: 1,
          capabilities: ["routes.select.off", "routes.select.running"]), snapshot))

    await store.selectRoute("b")
    #expect(routes.selecting)
    #expect(routes.selectionTargetID == "b")
    store.consume(
      .events([
        .snapshot(
          DaemonSnapshot(
            snapshotVersion: 2, status: .degraded, routes: [a, b, c], currentRoute: a,
            todayTraffic: .zero, settings: DaemonSettings(autoConnect: false), recentLogs: [],
            pendingOperationID: "switch-b", selectedRouteID: "a",
            pendingTargetRouteID: "b"))
      ]))
    // Latest-Wins: clicking another route while B is still pending must remain enabled.
    #expect(store.canSelectRoute)

    await store.selectRoute("c")
    #expect(issued.withLock { $0 } == ["switch-b", "switch-c"])
    #expect(routes.selecting)
    #expect(routes.selectionTargetID == "c")

    // Daemon completes superseded switch-b with operation_cancelled: UI must stay in selecting
    // state for C and never flash an operation_cancelled error banner.
    store.consume(
      .events([
        .operation(
          OperationResult(
            operationID: "switch-b", ok: false, error: ProductError(code: "operation_cancelled")))
      ]))
    #expect(routes.selecting)
    #expect(routes.selectionError == nil)
    #expect(routes.selectionTargetID == "c")

    // Daemon commits switch-c and finishes the operation cleanly.
    store.consume(
      .events([
        .snapshot(
          DaemonSnapshot(
            snapshotVersion: 3, status: .degraded, routes: [a, b, c], currentRoute: c,
            todayTraffic: .zero, settings: DaemonSettings(autoConnect: false), recentLogs: [],
            pendingOperationID: "", selectedRouteID: "c",
            pendingTargetRouteID: "")),
        .operation(OperationResult(operationID: "switch-c", ok: true, error: nil)),
      ]))
    #expect(!routes.selecting)
    #expect(routes.selectionError == nil)
    #expect(routes.selectedRouteID == "c")
    #expect(store.currentRoute?.id == "c")
  }
}
