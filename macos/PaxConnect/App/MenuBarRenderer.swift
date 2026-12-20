import AppKit
import Foundation
import PaxCore

/// Zero-subview `NSImage` renderer for the resident menu bar status icon and live two-line speed.
/// Draws crisp vector cloud icon + optional monospaced upload/download speed with 0.0% idle CPU.
@MainActor
final class MenuBarSpeedImageRenderer {
  static let speedStatusLength: CGFloat = 80

  struct Snapshot: Equatable, Sendable {
    var connected: Bool = false
    var problem: Bool = false
    var uploadBytesPerSec: UInt64 = 0
    var downloadBytesPerSec: UInt64 = 0
    var showSpeed: Bool = false
    var isDarkMenuBar: Bool = false
  }

  private var lastKey: String = ""
  private var lastImage: NSImage?

  static func cloudIcon(isActive: Bool, needsAttention: Bool = false) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
      let cloud = NSBezierPath()
      cloud.move(to: NSPoint(x: 4, y: 7))
      cloud.curve(
        to: NSPoint(x: 8, y: 3), controlPoint1: NSPoint(x: 4.5, y: 4),
        controlPoint2: NSPoint(x: 6, y: 3))
      cloud.curve(
        to: NSPoint(x: 12.5, y: 6.5), controlPoint1: NSPoint(x: 11, y: 3),
        controlPoint2: NSPoint(x: 11.5, y: 5))
      cloud.curve(
        to: NSPoint(x: 16.5, y: 11), controlPoint1: NSPoint(x: 15, y: 6.5),
        controlPoint2: NSPoint(x: 16.5, y: 8.5))
      cloud.curve(
        to: NSPoint(x: 12, y: 15), controlPoint1: NSPoint(x: 16.5, y: 14),
        controlPoint2: NSPoint(x: 14, y: 15))
      cloud.curve(
        to: NSPoint(x: 8.5, y: 16), controlPoint1: NSPoint(x: 10.5, y: 15),
        controlPoint2: NSPoint(x: 10.5, y: 16))
      cloud.curve(
        to: NSPoint(x: 5.5, y: 15), controlPoint1: NSPoint(x: 7, y: 16),
        controlPoint2: NSPoint(x: 7, y: 15))
      cloud.curve(
        to: NSPoint(x: 1.5, y: 11), controlPoint1: NSPoint(x: 2.5, y: 15),
        controlPoint2: NSPoint(x: 1.5, y: 13.5))
      cloud.curve(
        to: NSPoint(x: 4, y: 7), controlPoint1: NSPoint(x: 1.5, y: 9),
        controlPoint2: NSPoint(x: 2.5, y: 7.5))
      cloud.close()
      let eyes = NSBezierPath()
      for x: CGFloat in [6.25, 10.25] {
        eyes.appendOval(in: NSRect(x: x, y: 10, width: 1.5, height: 2))
      }
      let color: NSColor =
        needsAttention
        ? NSColor(srgbRed: 0.9, green: 0.22, blue: 0.25, alpha: 1)
        : isActive
          ? NSColor(srgbRed: 0.43, green: 0.68, blue: 1, alpha: 1)
          : .black
      color.set()
      if isActive {
        cloud.windingRule = .evenOdd
        cloud.append(eyes)
        cloud.fill()
      } else {
        cloud.lineWidth = 1.25
        cloud.lineJoinStyle = .round
        cloud.stroke()
        eyes.fill()
      }
      if needsAttention {
        if let context = NSGraphicsContext.current?.cgContext {
          context.saveGState()
          context.setBlendMode(.clear)
          context.fillEllipse(in: CGRect(x: 12.5, y: 0.5, width: 5, height: 5))
          context.restoreGState()
        }
        NSBezierPath(ovalIn: NSRect(x: 13.5, y: 1.5, width: 3, height: 3)).fill()
      }
      return true
    }
    image.isTemplate = !isActive && !needsAttention
    return image
  }

  func renderIfChanged(_ snapshot: Snapshot) -> NSImage? {
    let showSpeed = snapshot.showSpeed && snapshot.connected
    let upText = showSpeed ? MenuBarSpeedFormatter.uploadLine(snapshot.uploadBytesPerSec) : ""
    let dnText = showSpeed ? MenuBarSpeedFormatter.downloadLine(snapshot.downloadBytesPerSec) : ""
    let upActive = snapshot.uploadBytesPerSec > 0
    let dnActive = snapshot.downloadBytesPerSec > 0
    let key =
      "\(snapshot.connected)|\(snapshot.problem)|\(showSpeed)|\(upText)|\(dnText)|\(upActive)|\(dnActive)|\(snapshot.isDarkMenuBar)"
    if key == lastKey, lastImage != nil { return nil }
    lastKey = key
    let image = drawImage(
      snapshot: snapshot, showSpeed: showSpeed,
      upText: upText, dnText: dnText,
      upActive: upActive, dnActive: dnActive)
    lastImage = image
    return image
  }

  private func drawImage(
    snapshot: Snapshot, showSpeed: Bool,
    upText: String, dnText: String,
    upActive: Bool, dnActive: Bool
  ) -> NSImage {
    let baseIcon = Self.cloudIcon(isActive: snapshot.connected, needsAttention: snapshot.problem)
    guard showSpeed else { return baseIcon }

    let size = NSSize(width: Self.speedStatusLength, height: 22)
    let img = NSImage(size: size, flipped: false) { bounds in
      let iconRect = NSRect(x: 4, y: round((bounds.height - 18) * 0.5), width: 18, height: 18)
      baseIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)

      let textX: CGFloat = 26
      let textW = max(0, bounds.width - textX - 2)
      let blockY = round((bounds.height - 20) * 0.5)
      let para = NSMutableParagraphStyle()
      para.alignment = .left
      para.lineBreakMode = .byClipping

      let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
      let activeColor: NSColor =
        snapshot.isDarkMenuBar
        ? NSColor.white.withAlphaComponent(0.95)
        : NSColor.black.withAlphaComponent(0.90)
      let idleColor: NSColor =
        snapshot.isDarkMenuBar
        ? NSColor.white.withAlphaComponent(0.68)
        : NSColor.black.withAlphaComponent(0.55)
      let upAttrs: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: upActive ? activeColor : idleColor, .paragraphStyle: para,
      ]
      let downAttrs: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: dnActive ? activeColor : idleColor, .paragraphStyle: para,
      ]
      (upText as NSString).draw(
        in: NSRect(x: textX, y: blockY + 10, width: textW, height: 10), withAttributes: upAttrs)
      (dnText as NSString).draw(
        in: NSRect(x: textX, y: blockY, width: textW, height: 10), withAttributes: downAttrs)
      return true
    }
    img.isTemplate = false
    return img
  }
}

struct MenuBarStrings: Sendable {
  let zh: Bool

  init(context: PresentationContext) {
    self.zh = context.language == .chinese
  }

  var quitting: String { zh ? "正在退出…" : "Quitting…" }
  var enablingService: String { zh ? "正在启用后台服务…" : "Enabling background service…" }
  var connectionIssue: String { zh ? "连接异常" : "Connection issue" }
  var currentPathAvailable: String { zh ? "当前通道可用" : "Current path available" }
  var currentPathFailed: String { zh ? "当前线路已断开" : "Current route disconnected" }
  var connecting: String { zh ? "正在连接…" : "Connecting…" }
  var recoveringNetwork: String { zh ? "正在恢复网络…" : "Recovering network…" }
  var networkDisconnected: String {
    zh ? "网络已断开 · 连网后自动恢复" : "Network offline · Auto-recovers when online"
  }
  var wifiDisconnected: String {
    zh ? "Wi-Fi 已断开 · 连网后自动恢复" : "Wi-Fi off · Auto-recovers when online"
  }
  var captivePortal: String { zh ? "需要完成网络认证" : "Network sign-in required" }
  var deviceSleeping: String { zh ? "系统休眠 · 通道尚未验证" : "System sleep · Path unverified" }
  var direct: String { zh ? "直连" : "Direct" }
  var disableProxy: String { zh ? "关闭代理" : "Disable proxy" }
  var enableProxy: String { zh ? "开启代理" : "Enable proxy" }
  var viewConnectionIssues: String { zh ? "查看连接问题…" : "View connection issues…" }
  var noAvailableRoutes: String { zh ? "暂无可用线路" : "No available routes" }
  var openPaxConnect: String { zh ? "打开 Pax Connect" : "Open Pax Connect" }
  var disableProxyAndQuit: String { zh ? "关闭代理并退出" : "Disable proxy and quit" }
  var quitPaxConnect: String { zh ? "退出 Pax Connect" : "Quit Pax Connect" }
  var currentRouteA11ySeparator: String { zh ? "，当前线路，" : ", current route, " }
  var notTested: String { zh ? "未测试" : "Not tested" }
  var notTestedDetail: String { zh ? "尚无已完成的线路测试" : "No completed route tests yet" }
  var testFailed: String { zh ? "测试失败" : "Test failed" }
  var historicalSuffix: String { zh ? " · 历史" : " · Historical" }
  var configChangedDetail: String { zh ? "；配置已变更" : "; configuration changed" }

  func insufficientSamples(_ count: UInt32) -> String {
    zh ? "样本不足（\(count)/3）" : "Insufficient samples (\(count)/3)"
  }
}

enum MenuBarRouteRows {
  static let latencyTabStop: CGFloat = 310
  static let maximumNameCharacters = 24

  struct Row: Sendable, Equatable {
    let route: NodeProfile
    let checked: Bool
    let enabled: Bool
    let latency: String
    let detail: String
    var id: String { route.id }
  }

  static func isSelectable(_ route: NodeProfile) -> Bool {
    !route.hidden && !route.sourceRemoved && route.tlsPolicy?.needsConfirmation != true
  }

  static func recommendationLatency(_ route: NodeProfile) -> UInt32? {
    guard let summary = route.testSummary, summary.success else { return nil }
    let matchesVersion =
      summary.testedConfigRevision == 0
      ? summary.testedRevision == route.revision
      : summary.testedConfigRevision == route.configRevision
    guard matchesVersion else { return nil }
    if summary.method == "https204-median-v3" {
      return summary.stableSamples == 3 && summary.stableError.isEmpty ? summary.stableMS : nil
    }
    return summary.durationMS
  }

  static func build(
    routes: [NodeProfile], selectedRouteID: String?, canSelect: Bool, strings: MenuBarStrings
  ) -> (selected: Row?, recommendations: [Row]) {
    let selected = routes.first(where: { $0.id == selectedRouteID && !$0.hidden })
    let candidates = routes.filter {
      $0.id != selected?.id && isSelectable($0) && recommendationLatency($0) != nil
    }.sorted { left, right in
      let a = recommendationLatency(left) ?? .max
      let b = recommendationLatency(right) ?? .max
      return a == b ? left.id < right.id : a < b
    }
    let selectedRow = selected.map { route in
      let (lat, detail) = formatLatency(route: route, strings: strings)
      return Row(route: route, checked: true, enabled: false, latency: lat, detail: detail)
    }
    let recRows = candidates.prefix(3).map { route in
      let (lat, detail) = formatLatency(route: route, strings: strings)
      return Row(
        route: route, checked: false, enabled: canSelect && isSelectable(route),
        latency: lat, detail: detail)
    }
    return (selectedRow, recRows)
  }

  static func formatLatency(
    route: NodeProfile, strings: MenuBarStrings
  ) -> (text: String, detail: String) {
    guard let summary = route.testSummary else {
      return (strings.notTested, strings.notTestedDetail)
    }
    let stale =
      summary.testedConfigRevision == 0
      ? summary.testedRevision != route.revision
      : summary.testedConfigRevision != route.configRevision
    let current = summary.method == "https204-median-v3"
    let reading: String
    if !summary.success {
      reading = strings.testFailed
    } else if current && (summary.stableSamples != 3 || !summary.stableError.isEmpty) {
      reading = strings.insufficientSamples(summary.stableSamples)
    } else {
      let ms = Double(current ? summary.stableMS : summary.durationMS)
      reading = formatMilliseconds(ms) ?? strings.notTested
    }
    let text = reading + (stale || !current ? strings.historicalSuffix : "")
    let detail = "\(reading)；\(summary.method)" + (stale ? strings.configChangedDetail : "")
    return (text, detail)
  }

  static func formatMilliseconds(_ ms: Double) -> String? {
    guard ms.isFinite, ms > 0 else { return nil }
    if ms < 1 { return "< 1 ms" }
    if ms < 1000 { return "\(Int(ms.rounded())) ms" }
    return String(format: "%.1f s", ms / 1000.0)
  }

  @MainActor
  static func makeAttributedTitle(name: String, latency: String) -> NSAttributedString {
    let trimmed =
      name.count > maximumNameCharacters
      ? String(name.prefix(maximumNameCharacters - 1)) + "…"
      : name
    let full = trimmed + "\t" + latency
    let paragraph = NSMutableParagraphStyle()
    paragraph.tabStops = [NSTextTab(textAlignment: .right, location: latencyTabStop)]
    let attributed = NSMutableAttributedString(
      string: full, attributes: [.paragraphStyle: paragraph])
    let latencyFont = NSFont.monospacedDigitSystemFont(
      ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .regular)
    attributed.addAttribute(
      .font, value: latencyFont,
      range: (full as NSString).range(of: latency, options: .backwards))
    return attributed
  }
}
