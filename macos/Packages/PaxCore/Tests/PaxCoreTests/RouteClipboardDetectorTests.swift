import PaxCore
import Testing

@Suite("RouteClipboardDetector")
struct RouteClipboardDetectorTests {
  @Test("识别单条分享链接并标注协议")
  func detectsSingleShareLinkAndProtocolLabel() {
    let match = RouteClipboardDetector.detect("  vless://uuid@example.com:443#HK-01 \n")
    #expect(match?.kind == .shareLink(protocolName: "VLESS"))
    #expect(match?.summary == "检测到剪贴板中的 VLESS 线路链接")
    #expect(match?.rawText == "vless://uuid@example.com:443#HK-01")
  }

  @Test("识别多条分享链接并计数")
  func detectsMultipleShareLinks() {
    let raw = """
      hy2://pass@jp.example.com:443#JP
      trojan://pass@sg.example.com:443#SG
      """
    let match = RouteClipboardDetector.detect(raw)
    #expect(match?.kind == .shareLinks(count: 2))
    #expect(match?.summary == "检测到剪贴板中的 2 条线路链接")
  }

  @Test("高置信度识别订阅链接且摘要脱敏不泄露路径参数")
  func detectsHighConfidenceSubscriptionAndRedactsSecretPath() {
    let raw = "https://panel.example.com/api/v1/client/subscribe?token=super-secret-token"
    let match = RouteClipboardDetector.detect(raw)
    #expect(match?.kind == .subscription(host: "panel.example.com"))
    #expect(match?.summary == "检测到剪贴板中的订阅链接（panel.example.com）")
    #expect(!(match?.summary.contains("super-secret-token") ?? true))

    let subHost = RouteClipboardDetector.detect("https://sub.example.com/abc123")
    #expect(subHost?.kind == .subscription(host: "sub.example.com"))
  }

  @Test("高置信度过滤普通网页链接、本机地址与纯文本")
  func rejectsOrdinaryWebURLsAndPlainText() {
    #expect(RouteClipboardDetector.detect("https://github.com/apple/swift") == nil)
    #expect(RouteClipboardDetector.detect("https://www.zhihu.com/question/123456") == nil)
    #expect(RouteClipboardDetector.detect("https://google.com/search?q=pax") == nil)
    #expect(RouteClipboardDetector.detect("https://127.0.0.1:8080/subscribe") == nil)
    #expect(RouteClipboardDetector.detect("https://localhost/sub") == nil)
    #expect(RouteClipboardDetector.detect("hello world") == nil)
    #expect(RouteClipboardDetector.detect("   \n  ") == nil)
    #expect(RouteClipboardDetector.detect(nil) == nil)
  }

  @Test("识别 Clash YAML 与 sing-box JSON 配置")
  func detectsClashYAMLAndSingboxJSON() {
    let yaml = "port: 7890\nproxies:\n  - name: HK\n    type: ss"
    #expect(RouteClipboardDetector.detect(yaml)?.kind == .clashConfig)

    let json = "{\"outbounds\":[{\"type\":\"vless\"}]}"
    #expect(RouteClipboardDetector.detect(json)?.kind == .singboxConfig)
  }

  @Test("changeCount 去重保证同一剪贴板内容最多触发一次")
  func deduplicatesByChangeCount() {
    var tracker = RouteClipboardTracker()
    var readCount = 0
    let first = tracker.inspect(changeCount: 42) {
      readCount += 1
      return "vless://uuid@example.com:443#HK"
    }
    #expect(first?.kind == .shareLink(protocolName: "VLESS"))
    #expect(readCount == 1)

    let duplicate = tracker.inspect(changeCount: 42) {
      readCount += 1
      return "vless://uuid@example.com:443#HK"
    }
    #expect(duplicate == nil)
    #expect(readCount == 1)

    let next = tracker.inspect(changeCount: 43) {
      readCount += 1
      return "hy2://pass@jp.example.com:443#JP"
    }
    #expect(next?.kind == .shareLink(protocolName: "Hysteria2"))
    #expect(readCount == 2)
  }
}
