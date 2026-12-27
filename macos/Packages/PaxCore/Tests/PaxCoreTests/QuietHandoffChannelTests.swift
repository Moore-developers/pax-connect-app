import Foundation
import PaxCore
import Testing

@Suite("关窗 --menubar-only 静默自重启交接")
struct QuietHandoffChannelTests {
  @Test("策略守卫：未开窗、开窗中、禁用环境变量均跳过；免密引擎空闲允许换班；交互/代理切换延迟重试")
  func policyEvaluationGuards() {
    let base = QuietHandoffPolicy(
      hasMaterializedMainWindow: true,
      hasOpenWindow: false,
      usesDemoWorkbench: false,
      isTerminating: false,
      isAuthorizing: false,
      ownsUnprivilegedEngine: false,
      isProxyTransitioning: false,
      isMenuBarBusy: false,
      disabledByEnvironment: false)
    #expect(base.evaluate() == .proceed)

    var neverOpened = base
    neverOpened.hasMaterializedMainWindow = false
    #expect(neverOpened.evaluate() == .skip)

    var stillOpen = base
    stillOpen.hasOpenWindow = true
    #expect(stillOpen.evaluate() == .skip)

    var ownsChildEngine = base
    ownsChildEngine.ownsUnprivilegedEngine = true
    #expect(ownsChildEngine.evaluate() == .proceed)

    var ownsChildEngineAuthorizing = ownsChildEngine
    ownsChildEngineAuthorizing.isAuthorizing = true
    #expect(ownsChildEngineAuthorizing.evaluate() == .deferRetry)

    var disabled = base
    disabled.disabledByEnvironment = true
    #expect(disabled.evaluate() == .skip)

    var menuBusy = base
    menuBusy.isMenuBarBusy = true
    #expect(menuBusy.evaluate() == .deferRetry)

    var toggling = base
    toggling.isProxyTransitioning = true
    #expect(toggling.evaluate() == .deferRetry)

    var authorizing = base
    authorizing.isAuthorizing = true
    #expect(authorizing.evaluate() == .deferRetry)
  }

  @Test("Unix Socket 两阶段提交：READY -> GO 与 READY -> ABORT 正常握手并清理 socket 文件")
  func twoPhaseCommitGoAndAbort() async throws {
    for expected: QuietHandoffDecision in [.go, .abort] {
      let server = try #require(QuietHandoffServer())
      let path = server.socketPath
      #expect(FileManager.default.fileExists(atPath: path))

      let clientTask = Task.detached {
        QuietHandoffClient.exchangeReady(socketPath: path, timeoutMS: 3_000)
      }
      let ready = await Task.detached {
        server.waitForReady(timeoutMS: 3_000)
      }.value
      #expect(ready)
      #expect(server.sendDecision(expected))
      let decision = await clientTask.value
      #expect(decision == expected)

      server.cleanup()
      #expect(!FileManager.default.fileExists(atPath: path))
    }
  }

  @Test("子进程未连接时 waitForReady 按时超时返回 false")
  func waitForReadyTimesOutCleanly() async throws {
    let server = try #require(QuietHandoffServer())
    let ready = await Task.detached {
      server.waitForReady(timeoutMS: 80)
    }.value
    #expect(!ready)
    server.cleanup()
  }
}
