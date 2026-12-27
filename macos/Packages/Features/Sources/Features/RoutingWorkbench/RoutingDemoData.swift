import Foundation

extension RoutingWorkbenchStore {
  func refreshDemoLanguage() {
    guard telemetry == nil, backendAvailable, let session else { return }
    applications = Self.demoApplications
    connections = Self.demoConnections(session: session, now: now)
    packages = Self.demoPackages(session: session)
  }
  static var demoApplications: [Application] {
    [
      .init(id: "telegram", name: "Telegram", helpers: ["Telegram Helper"]),
      .init(id: "wechat", name: "WeChat", helpers: ["WeChatAppEx"]),
      .init(id: "chrome", name: "Google Chrome", helpers: ["Google Chrome Helper"]),
      .init(id: "codex", name: "Codex CLI", helpers: ["codex"]),
      .init(id: "antigravity", name: "Antigravity", helpers: ["Antigravity Helper"]),
      .init(id: "safari", name: "Safari", helpers: ["com.apple.WebKit.Networking"]),
      .init(id: "store", name: "App Store", helpers: []),
    ]
  }
  static func demoConnections(session: WorkbenchDemoStore, now: Date) -> [Connection] {
    let en = session.isEnglish
    let routes = session.routes
    let route = routes.first?.id ?? "vless-fast"
    let second = routes.dropFirst().first?.id ?? route
    let third = routes.dropFirst(2).first?.id ?? second
    let title = routes.first?.name ?? (en ? "US West · Direct" : "洛杉矶-直连-快线")
    let secondTitle = routes.dropFirst().first?.name ?? title
    let thirdTitle = routes.dropFirst(2).first?.name ?? secondTitle
    let localNet = en ? "Direct" : "直连"
    let priorityTitle = en ? "Priority Rule" : "优先规则"
    let googleTitle = en ? "Google Services" : "Google 服务规则"
    let defaultTitle = en ? "Default Route" : "默认线路"
    let definitions:
      [(
        String?, String, String?, String, String?, String, Direction, Hit, UInt64, UInt64, Int,
        Double?
      )] = [
        (
          "telegram", "Telegram Helper", "api.telegram.org", "149.154.167.220", second, secondTitle,
          .proxy,
          .init(
            sourceID: "priority", ruleID: "telegram", title: priorityTitle,
            match: en ? "App: Telegram" : "优先 · Telegram"),
          1_147_000, 17_800_000, 28, 138
        ),
        (
          "wechat", "WeChatAppEx", "weixin.qq.com", "101.226.103.62", nil, localNet, .direct,
          .init(
            sourceID: "geo", ruleID: "wechat", title: en ? "Direct Rules" : "中国域名 / IP 规则",
            match: en ? "CN domains" : "中国域名 / IP 规则"),
          603_300, 693_200, 16, 48
        ),
        (
          "chrome", "Google Chrome Helper", "www.google.com", "142.250.189.196", third, thirdTitle,
          .proxy,
          .init(
            sourceID: "google", ruleID: "google", title: googleTitle,
            match: en ? "Google Services" : "Google 服务规则"),
          1_920_000, 210_400_000, 24, 112
        ),
        (
          "codex", "codex", "api.openai.com", "104.18.32.47", third, thirdTitle, .proxy,
          .init(
            sourceID: "ai", ruleID: "openai", title: defaultTitle,
            match: en ? "Domain: openai.com" : "默认线路"),
          758_000, 606_000, 14, 116
        ),
        (
          "antigravity", "Antigravity Helper", "daily-cloudcode-pa.googleapis.com", "142.250.190.46",
          third, thirdTitle, .proxy,
          .init(
            sourceID: "google", ruleID: "google", title: googleTitle,
            match: en ? "Google Services" : "Google 服务规则"),
          12_200_000, 26_400_000, 18, 121
        ),
        (
          "safari", "com.apple.WebKit.Networking", "github.com", "140.82.112.3", route, title,
          .proxy,
          .init(sourceID: "priority", ruleID: "github", title: priorityTitle, match: "github.com"),
          2_040_000, 109_400_000, 16, 133
        ),
        (
          "store", "App Store", "apps.apple.com", "17.253.144.10", nil, localNet, .direct,
          .init(
            sourceID: "geo", ruleID: "cn-domain", title: en ? "Direct Rules" : "中国域名 / IP 规则",
            match: en ? "CN domains" : "中国域名 / IP 规则"),
          180_000, 24_000_000, 12, 62
        ),
      ]
    return definitions.enumerated().flatMap { definitionIndex, definition in
      let (
        application, process, domain, ip, routeID, routeName, direction, hit, up, down, count,
        latency
      ) = definition
      return (0..<count).map { index in
        let started = now.addingTimeInterval(index % 3 == 0 ? -7200 : -Double(10 + index * 3))
        return Connection(
          id: "demo-\(definitionIndex)-\(index)", applicationID: application, process: process,
          domain: domain, ip: ip, routeID: routeID, routeName: routeName, direction: direction,
          hit: snapshotHit(hit), started: started, ended: nil,
          establishmentMS: latency.map { index == 0 ? $0 : $0 * Double(6 + index % 4) / 8 },
          transfers: (index % 3 == 0
            ? [
              .init(
                at: now.addingTimeInterval(-3600), upload: up / UInt64(count) * 6,
                download: down / UInt64(count) * 6)
            ] : []) + [
              .init(
                at: now.addingTimeInterval(-5),
                upload: up / UInt64(count) + (index == 0 ? up % UInt64(count) : 0),
                download: down / UInt64(count) + (index == 0 ? down % UInt64(count) : 0))
            ])
      }
    }
  }
  private static func snapshotHit(_ hit: Hit) -> Hit {
    var value = hit
    switch hit.ruleID {
    case "github": value.signature = Method.domain.rawValue + "|github.com"
    case "telegram": value.signature = Method.application.rawValue + "|telegram"
    case "bing": value.signature = Method.domain.rawValue + "|cn.bing.com"
    case "google": value.signature = Method.domainSuffix.rawValue + "|googleapis.com"
    case "openai": value.signature = Method.domainSuffix.rawValue + "|openai.com"
    case "cn-domain": value.signature = Method.domainSuffix.rawValue + "|apple.com"
    case "wechat": value.signature = Method.domainSuffix.rawValue + "|qq.com"
    default: break
    }
    return value
  }
}
