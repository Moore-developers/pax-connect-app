import AppKit
import PaxCore
import PaxUI

/// 线路页订阅配额条 + 一键折叠超时节点开关（带清晰胶囊按钮与点击热区）。
@MainActor
final class RouteSubscriptionQuotaBar: NSView {
  struct QuotaSummary {
    let text: String
    let fraction: Double
    let showsBar: Bool
    let tone: NSColor
  }

  var onToggleHideTimedOut: (() -> Void)?

  private let barTrack = NSView()
  private let barFill = NSView()
  private let infoLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let foldButton = PaxRouteButton("隐藏超时节点", symbol: "eye.slash", style: .quiet)
  private var fraction: Double = 0
  private var showsBar = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    barTrack.wantsLayer = true
    barTrack.layer?.cornerRadius = 2.5
    barFill.wantsLayer = true
    barFill.layer?.cornerRadius = 2.5
    barTrack.addSubview(barFill)
    infoLabel.lineBreakMode = .byTruncatingTail
    foldButton.target = self
    foldButton.action = #selector(toggleFold)
    addSubview(barTrack)
    addSubview(infoLabel)
    addSubview(foldButton)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 28) }

  @objc private func toggleFold() { onToggleHideTimedOut?() }

  static func quotaSummary(
    for subscription: SubscriptionSummary?, context: PresentationContext
  ) -> QuotaSummary {
    let isEN = context.language == .english
    var parts: [String] = []
    var tone: NSColor = NSColor.controlAccentColor
    var showsBar = false
    var fraction: Double = 0

    if let sub = subscription, sub.quotaKnown {
      let used = sub.usedUploadBytes &+ sub.usedDownloadBytes
      if sub.totalQuotaBytes > 0 {
        let ratio = min(1.0, max(0.0, Double(used) / Double(sub.totalQuotaBytes)))
        fraction = ratio
        showsBar = true
        let remainPct = max(0, Int(((1.0 - ratio) * 100.0).rounded()))
        if ratio >= 0.95 {
          tone = PaxTheme.Color.error
        } else if ratio >= 0.80 {
          tone = PaxTheme.Color.amberLabel
        }
        let usedText = Self.formatQuotaBytes(used)
        let totalText = Self.formatQuotaBytes(sub.totalQuotaBytes)
        parts.append(
          isEN
            ? "Used \(usedText) / \(totalText) (\(remainPct)% left)"
            : "已用 \(usedText) / \(totalText)（剩余 \(remainPct)%）")
      } else if used > 0 {
        let usedText = Self.formatQuotaBytes(used)
        parts.append(isEN ? "Used \(usedText)" : "已用 \(usedText)")
      }
      if sub.expireUnix > 0 {
        let date = Date(timeIntervalSince1970: TimeInterval(sub.expireUnix))
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let dateText = fmt.string(from: date)
        if date < Date() {
          tone = PaxTheme.Color.error
          parts.append(isEN ? "Expired \(dateText)" : "已于 \(dateText) 到期")
        } else {
          parts.append(isEN ? "Expires \(dateText)" : "\(dateText) 到期")
        }
      }
      let hours = sub.updateIntervalHours > 0 ? sub.updateIntervalHours : 24
      parts.append(isEN ? "Auto-refresh \(hours)h" : "每 \(hours)h 自动更新")
    }
    return QuotaSummary(
      text: parts.joined(separator: " · "), fraction: fraction, showsBar: showsBar, tone: tone)
  }

  /// 订阅流量配额按行业标准的 1024 进制换算，与机场官网面板（如 200 GB 套餐）100% 对齐。
  private static func formatQuotaBytes(_ bytes: UInt64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var index = 0
    while value >= 1024, index < units.count - 1 {
      value /= 1024
      index += 1
    }
    if index == 0 { return "\(bytes) B" }
    let rounded = (value * 100).rounded() / 100
    if rounded.truncatingRemainder(dividingBy: 1) == 0 {
      return "\(Int(rounded)) \(units[index])"
    }
    return String(format: "%.2f %@", rounded, units[index])
  }

  func apply(
    subscription: SubscriptionSummary?, timedOutCount: Int, hidingTimedOut: Bool,
    context: PresentationContext
  ) {
    let isEN = context.language == .english
    let summary = Self.quotaSummary(for: subscription, context: context)
    fraction = summary.fraction
    showsBar = summary.showsBar

    infoLabel.stringValue = summary.text
    barTrack.isHidden = !showsBar
    barFill.layer?.backgroundColor = summary.tone.cgColor

    foldButton.isHidden = timedOutCount == 0
    if timedOutCount > 0 {
      foldButton.title =
        hidingTimedOut
        ? (isEN ? "Show timed-out (\(timedOutCount))" : "显示超时节点（\(timedOutCount)）")
        : (isEN ? "Hide timed-out (\(timedOutCount))" : "隐藏超时节点（\(timedOutCount)）")
      foldButton.image = PaxRouteIcon.image(hidingTimedOut ? "eye" : "eye.slash", size: 12)
      foldButton.toolTip =
        isEN
        ? "Current and selected routes are never hidden."
        : "当前使用和已选中的线路不会被隐藏"
      foldButton.sizeToFit()
    }

    isHidden = summary.text.isEmpty && timedOutCount == 0
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  override func layout() {
    super.layout()
    let h = bounds.height
    var x: CGFloat = 0
    if !barTrack.isHidden {
      let barW: CGFloat = 60
      let barH: CGFloat = 5
      barTrack.frame = NSRect(x: 0, y: round((h - barH) / 2), width: barW, height: barH)
      barTrack.layer?.backgroundColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.18).cgColor
      let fillW = max(fraction > 0 ? 3 : 0, round(barW * CGFloat(fraction)))
      barFill.frame = NSRect(x: 0, y: 0, width: fillW, height: barH)
      x = barW + 8
    }
    var rightLimit = bounds.width
    if !foldButton.isHidden {
      let bw = max(110, ceil(foldButton.fittingSize.width) + 4)
      let bh: CGFloat = 24
      foldButton.frame = NSRect(
        x: max(x, bounds.width - bw), y: round((h - bh) / 2), width: bw, height: bh)
      rightLimit = foldButton.frame.minX - 10
    }
    infoLabel.frame = NSRect(x: x, y: round((h - 16) / 2), width: max(0, rightLimit - x), height: 16)
  }
}
