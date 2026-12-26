import Foundation
import PaxProto
import Testing

@testable import PaxClient
@testable import PaxCore

@MainActor @Suite("当前环境采样与人话结果") struct EnvironmentDiagnosticTests {
  @Test("等待浏览器后台打开时取消，迟到打开回调不恢复检测或覆写停止消息")
  func cancelWhileOpeningBrowser() async {
    actor Gate {
      var pending: CheckedContinuation<Bool, Never>?
      var opening: Bool { pending != nil }
      func open() async -> Bool {
        await withCheckedContinuation { pending = $0 }
      }
      func release() {
        pending?.resume(returning: false)
        pending = nil
      }
    }
    let gate = Gate()
    let store = EnvironmentDiagnosticStore(
      request: { action, _ in
        if action == "read" { Issue.record("cancelled browser opening must not resume sampling") }
        return EnvironmentDiagnosticReport(
          .with {
            $0.sessionID = "opening-fixture"
            $0.browserURL = "http://127.0.0.1:1234/fixture/"
          })
      }, openBrowser: { _ in await gate.open() })
    store.start()
    for _ in 0..<500 where await gate.opening == false { await Task.yield() }
    #expect(await gate.opening)
    let initialReport = store.report
    store.cancel()
    let stoppedMessage = store.message
    await gate.release()
    for _ in 0..<50 { await Task.yield() }
    #expect(!store.busy)
    #expect(store.runState == .stopped)
    #expect(store.message == stoppedMessage)
    #expect(store.report == initialReport)
  }

  @Test("DNS 数量使用解析器数，国家与地址完整保留")
  func dnsCount() {
    let raw = Pax_V1_EnvironmentDiagnosticReport.with {
      $0.browser = .with {
        $0.complete = true
        $0.resolvers = (1...21).map { index in
          .with {
            $0.ip = "8.8.8.\(index)"
            $0.country = "US"
            $0.organization = "Google"
          }
        }
      }
    }
    let report = EnvironmentDiagnosticReport(raw)
    let row = EnvironmentDiagnosticPresentation.rows(report.browser, browser: true, waiting: false)
      .first { $0.title == "DNS" }
    #expect(row?.value == "发现 21 个 DNS 解析出口，均位于美国")
    #expect(row?.detail.contains("8.8.8.1") == true)
    #expect(row?.detail.contains("其余 19 个") == true)
    #expect(report.browser.resolvers.count == 21)
  }
  @Test("无 DNS 或 ICE 结果不能显示安全；局域网地址不算公网")
  func unavailable() {
    let report = EnvironmentDiagnosticReport(
      .with {
        $0.browser = .with {
          $0.complete = true
          $0.rtcState = "empty"
        }
      })
    let rows = EnvironmentDiagnosticPresentation.rows(report.browser, browser: true, waiting: false)
    #expect(rows.first { $0.title == "DNS" }?.tone == .failure)
    #expect(rows.first { $0.title == "WebRTC" }?.detail.contains("可能已禁用") == true)
    for address in [
      "192.168.1.1", "10.1.1.1", "172.16.1.2", "100.64.0.1", "fe80::1", "fd12::1", "browser.local",
      "::1",
    ] {
      #expect(!EnvironmentDiagnosticPresentation.isPublicAddress(address))
    }
    #expect(EnvironmentDiagnosticPresentation.isPublicAddress("8.8.8.8"))
  }
  @Test("时区包含国家，UTC 固定偏移不猜国家")
  func countryTimezone() {
    let date = Date(timeIntervalSince1970: 1_733_011_200)
    let text = EnvironmentDiagnosticPresentation.timezone("America/Los_Angeles", at: date)
    #expect(text.contains("美国"))
    #expect(text.contains("UTC−08:00"))
    #expect(!EnvironmentDiagnosticPresentation.timezone("Etc/GMT-8", at: date).contains("中国"))
  }
  @Test("公网 ICE 地址与网页出口对照，缺网页出口不报一致")
  func rtcComparison() {
    for known in [true, false] {
      let report = EnvironmentDiagnosticReport(
        .with {
          $0.browser = .with {
            $0.complete = true
            $0.ipv4 = known ? "8.8.8.8" : ""
            $0.rtcAddresses = ["8.8.8.8", "192.168.1.2"]
            $0.rtcState = "complete"
          }
        })
      let row = EnvironmentDiagnosticPresentation.rows(
        report.browser, browser: true, waiting: false
      ).last
      #expect(row?.value.contains(known ? "本次未发现公网地址泄露" : "缺少同地址族") == true)
      #expect(row?.tone == (known ? .matching : .pending))
    }
  }
  @Test("WebRTC 不跨地址族判断出口不同")
  func rtcFamily() {
    let report = EnvironmentDiagnosticReport(
      .with {
        $0.browser = .with {
          $0.complete = true
          $0.ipv6 = "2606:4700:4700::1111"
          $0.rtcAddresses = ["8.8.8.8"]
          $0.rtcState = "complete"
        }
      })
    let row = EnvironmentDiagnosticPresentation.rows(report.browser, browser: true, waiting: false)
      .last
    #expect(row?.tone == .pending)
    #expect(row?.value.contains("缺少同地址族") == true)
  }
  @Test("环境差异只对照双方已取得的项目")
  func differences() {
    let raw = Pax_V1_EnvironmentDiagnosticReport.with {
      $0.sessionID = "report-fixture"
      $0.browserURL = "http://127.0.0.1:1234/fixture/"
      $0.at = .init(date: Date(timeIntervalSince1970: 1_733_011_200))
      $0.complete = true
      $0.mac = .with {
        $0.complete = true
        $0.ipv4 = "8.8.8.8"
      }
      $0.browser = .with {
        $0.complete = true
        $0.ipv4 = "8.8.8.8"
        $0.browser = "Chrome"
        $0.languages = ["en-US"]
        $0.timezone = "America/Los_Angeles"
        $0.rtcState = "empty"
      }
    }
    let report = EnvironmentDiagnosticReport(raw)
    let local = NetworkDiagnosticEnvironment(
      timezone: "Asia/Shanghai", languages: ["zh-Hans"], region: "zh_CN", at: raw.at.date)
    #expect(
      EnvironmentDiagnosticPresentation.differences(report, local: local) == Set(["语言", "时区"]))
  }
  @Test("取消后迟到的启动响应不能打开浏览器或覆盖新一轮", arguments: [false, true])
  func cancelLateSample(restart: Bool) async {
    actor Gate {
      var starts = 0
      var pending: [Int: CheckedContinuation<EnvironmentDiagnosticReport, Never>] = [:]
      var events: Set<String> = []
      var waiters: [String: CheckedContinuation<Void, Never>] = [:]

      func arrive(_ event: String) {
        events.insert(event)
        waiters.removeValue(forKey: event)?.resume()
      }
      func wait(_ event: String) async {
        if events.contains(event) { return }
        await withCheckedContinuation { waiters[event] = $0 }
      }
      func request(_ action: String, _ session: String) async -> EnvironmentDiagnosticReport {
        if action == "start" {
          starts += 1
          let index = starts
          // Deliberately ignore task cancellation: the real RPC can deliver a
          // late reply. Only this test decides when that reply is released.
          return await withCheckedContinuation {
            pending[index] = $0
            arrive("start:\(index)")
          }
        }
        #expect(action == "cancel")
        arrive("cancel:\(session)")
        return EnvironmentDiagnosticReport(.init())
      }
      func release(_ index: Int) {
        let continuation = pending.removeValue(forKey: index)
        #expect(continuation != nil)
        continuation?.resume(
          returning: EnvironmentDiagnosticReport(
            .with {
              $0.sessionID = "fixture-\(index)"
              $0.browserURL = "http://127.0.0.1:1234/fixture-\(index)"
            }))
      }
    }
    let gate = Gate()
    var opened: [String] = []
    let store = EnvironmentDiagnosticStore(
      request: { await gate.request($0, $1) },
      openBrowser: { url in
        let session = url.lastPathComponent
        opened.append(session)
        if session == "fixture-2" {
          await gate.arrive("browser:2")
          await gate.wait("release-browser:2")
        }
        return false
      },
      scanLocation: {
        LocationExposure(
          systemEnabled: false, authorizationsReadable: false, browsers: [], apps: [])
      })
    store.start()
    await gate.wait("start:1")
    store.cancel()
    #expect(store.report == nil)
    #expect(store.runState == .stopped)

    if restart {
      store.start()
      await gate.wait("start:2")
      await gate.release(2)
      await gate.wait("browser:2")
      #expect(store.report?.sessionID == "fixture-2")
    }
    let expectedReport = store.report
    let expectedLocal = store.local
    let expectedProgress = store.progressReport
    let expectedMessage = store.message
    let expectedState = store.runState
    let expectedBusy = store.busy

    // Cancellation is synchronous and already returned. Release the old start
    // only now; wait for its real cleanup path instead of sleeping or yielding.
    await gate.release(1)
    await gate.wait("cancel:fixture-1")
    #expect(opened == (restart ? ["fixture-2"] : []))
    #expect(store.report == expectedReport)
    #expect(store.local == expectedLocal)
    #expect(store.progressReport == expectedProgress)
    #expect(store.message == expectedMessage)
    #expect(store.runState == expectedState)
    #expect(store.busy == expectedBusy)

    if restart {
      store.cancel()
      await gate.arrive("release-browser:2")
      await gate.wait("cancel:fixture-2")
    }
  }

  @Test("扫描进行中取消：不标记完成")
  func cancelDuringLocationScan() async {
    final class Latch: @unchecked Sendable {
      let started = DispatchSemaphore(value: 0)
      let release = DispatchSemaphore(value: 0)
    }
    let latch = Latch()
    let report = EnvironmentDiagnosticReport(
      .with {
        $0.sessionID = "scan-fixture"
        $0.mac.complete = true
        $0.browser.complete = true
      })
    let store = EnvironmentDiagnosticStore(
      request: { _, _ in report }, openBrowser: { _ in false },
      scanLocation: {
        latch.started.signal()
        latch.release.wait()
        return LocationExposure(
          systemEnabled: true, authorizationsReadable: true, browsers: [], apps: [])
      },
      pollInterval: .milliseconds(20))
    store.start()
    // The run reaches the post-sampling scan wait after the poll interval.
    for _ in 0..<400 where store.runState == .running && store.progressReport == nil {
      try? await Task.sleep(for: .milliseconds(10))
    }
    try? await Task.sleep(for: .milliseconds(80))
    store.cancel()
    let stoppedMessage = store.message
    latch.release.signal()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(store.runState == .stopped)
    #expect(store.message == stoppedMessage)
    #expect(!store.busy)
  }

  @Test("预期感知分流判定：规则模式国内外不同判正常，全局模式国内直连判偏离，终端不同判分裂")
  func splitExitExpectationModes() {
    func sample(mode: String, macIP: String, overseasIP: String, domesticIP: String)
      -> EnvironmentDiagnosticReport
    {
      EnvironmentDiagnosticReport(
        .with {
          $0.proxyMode = mode
          $0.complete = true
          $0.mac = .with {
            $0.complete = true
            $0.ipv4 = macIP
          }
          $0.browser = .with {
            $0.complete = true
            $0.ipv4 = overseasIP
            $0.checks = [
              .with {
                $0.kind = "echo_ipinfo"
                $0.state = "observed"
                $0.value = "\(overseasIP) · US, California, Los Angeles"
              },
              .with {
                $0.kind = "echo_ipip"
                $0.state = "observed"
                $0.value = "\(domesticIP) · 中国 广东 电信"
              },
            ]
          }
        })
    }
    let ruleOK = EnvironmentDiagnosticPresentation.splitExitVerdict(
      sample(mode: "rule", macIP: "45.78.102.16", overseasIP: "45.78.102.16", domesticIP: "116.148.41.230"))
    #expect(ruleOK.tone == .matching)
    #expect(ruleOK.badge == "分流正常")
    #expect(ruleOK.notice.isEmpty)

    let globalDrift = EnvironmentDiagnosticPresentation.splitExitVerdict(
      sample(mode: "global", macIP: "45.78.102.16", overseasIP: "45.78.102.16", domesticIP: "116.148.41.230"))
    #expect(globalDrift.tone == .difference)
    #expect(globalDrift.badge.contains("偏离全局"))

    let terminalSplit = EnvironmentDiagnosticPresentation.splitExitVerdict(
      sample(mode: "rule", macIP: "103.21.99.44", overseasIP: "45.78.102.16", domesticIP: "116.148.41.230"))
    #expect(terminalSplit.tone == .failure)
    #expect(terminalSplit.badge.contains("出口分裂"))
  }
}
