import Foundation
import Testing

@testable import PaxCore

@Suite("流量路径诊断") @MainActor
struct TrafficPathTests {
  @Test("打开只读快照，显式重测才请求补测且原操作仍保留")
  func passiveAndRecheck() async {
    let store = TrafficPathStore(
      load: {
        var value = TrafficPathDiagnostics(at: Date(), findings: [])
        value.operationID = "failed-operation"
        value.attemptSteps = [.init(kind: "core", state: "fail", code: "route_selection_failed")]
        return value
      },
      recheck: {
        var value = TrafficPathDiagnostics(at: Date(), findings: [])
        value.rechecked = true
        value.attemptSteps = [.init(kind: "core", state: "fail", code: "route_selection_failed")]
        value.steps = [.init(kind: "https", state: "pass")]
        return value
      })
    await store.refresh()
    #expect(store.report?.rechecked == false)
    #expect(store.report?.operationID == "failed-operation")
    await store.refresh(recheck: true)
    #expect(store.report?.rechecked == true)
    #expect(store.report?.attemptSteps.first?.state == "fail")
    #expect(store.report?.steps.first?.state == "pass")
  }

  @Test("关闭诊断后迟到结果不回填")
  func lateReply() async {
    let gate = DiagnosticGate()
    let store = TrafficPathStore(load: { await gate.wait() })
    let task = Task { await store.refresh() }
    while !store.busy { await Task.yield() }
    store.clear()
    await gate.finish()
    await task.value
    #expect(store.report == nil)
    #expect(!store.busy)
  }
}

private actor DiagnosticGate {
  private var continuation: CheckedContinuation<TrafficPathDiagnostics, Never>?
  private var finished = false
  func wait() async -> TrafficPathDiagnostics {
    if finished { return .init(at: Date(), findings: []) }
    return await withCheckedContinuation { continuation = $0 }
  }
  func finish() {
    finished = true
    continuation?.resume(returning: .init(at: Date(), findings: []))
    continuation = nil
  }
}
