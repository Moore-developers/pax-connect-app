import AppKit
import PaxCore
import PaxUI

/// Non-activating floating NSPanel locked to Pax Connect's light porcelain appearance so
/// appearing or clicking copy buttons never steals keyboard focus from Terminal or IDE windows.
@MainActor
final class AISessionFloatingPanel: NSPanel {
  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
      backing: .buffered,
      defer: false)
    appearance = NSAppearance(named: .aqua)
    isFloatingPanel = true
    level = .floating
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    hidesOnDeactivate = false
    isMovableByWindowBackground = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Shared color & control helpers matching Pax Connect's light porcelain visual language.
enum AISessionContextStyle {
  static let panelSurface = NSColor(srgbRed: 0.968, green: 0.972, blue: 0.980, alpha: 0.96)
  static let panelBorder = NSColor(srgbRed: 0.855, green: 0.868, blue: 0.892, alpha: 0.95)
  static let cardSurface = NSColor.white
  static let cardBorder = NSColor(srgbRed: 0.895, green: 0.905, blue: 0.922, alpha: 1.0)
  static let subtleFill = NSColor(srgbRed: 0.945, green: 0.952, blue: 0.964, alpha: 1.0)
  static let primaryInk = NSColor(srgbRed: 0.115, green: 0.125, blue: 0.145, alpha: 1.0)
  static let secondaryInk = NSColor(srgbRed: 0.425, green: 0.445, blue: 0.485, alpha: 1.0)
  static let mutedInk = NSColor(srgbRed: 0.565, green: 0.585, blue: 0.625, alpha: 1.0)
  static let selectedStroke = NSColor(srgbRed: 0.055, green: 0.647, blue: 0.914, alpha: 0.68)
  static let selectedFill = NSColor(srgbRed: 0.945, green: 0.980, blue: 1.000, alpha: 1.0)
  static let compactOkBg = NSColor(srgbRed: 0.933, green: 0.965, blue: 0.949, alpha: 1.0)
  static let compactOkFg = NSColor(srgbRed: 0.086, green: 0.396, blue: 0.204, alpha: 1.0)
  static let compactWarnBg = NSColor(srgbRed: 0.945, green: 0.952, blue: 0.964, alpha: 1.0)
  static let compactWarnFg = NSColor(srgbRed: 0.255, green: 0.282, blue: 0.325, alpha: 1.0)

  static func barColor(_ severity: AISessionMonitorSeverity) -> NSColor {
    switch severity {
    case .critical: PaxTheme.DashboardColor.red
    case .warnNear, .warnRewrite, .hint: PaxTheme.DashboardColor.amber
    case .ok: PaxTheme.DashboardColor.green
    case .ignored: mutedInk
    }
  }

  static func labelColor(_ severity: AISessionMonitorSeverity) -> NSColor {
    switch severity {
    case .critical: NSColor(srgbRed: 0.78, green: 0.14, blue: 0.14, alpha: 1)
    case .warnNear, .warnRewrite, .hint: NSColor(srgbRed: 0.72, green: 0.34, blue: 0.04, alpha: 1)
    case .ok: NSColor(srgbRed: 0.08, green: 0.50, blue: 0.24, alpha: 1)
    case .ignored: secondaryInk
    }
  }

  static func softTint(_ severity: AISessionMonitorSeverity) -> NSColor {
    switch severity {
    case .critical: NSColor(srgbRed: 0.996, green: 0.942, blue: 0.942, alpha: 1)
    case .warnNear, .warnRewrite, .hint:
      NSColor(srgbRed: 1.000, green: 0.962, blue: 0.905, alpha: 1)
    case .ok: NSColor(srgbRed: 0.925, green: 0.985, blue: 0.955, alpha: 1)
    case .ignored: subtleFill
    }
  }

  static func projectBadgeColors(for name: String) -> (bg: NSColor, fg: NSColor) {
    let palettes: [(NSColor, NSColor)] = [
      (
        NSColor(srgbRed: 0.878, green: 0.949, blue: 0.996, alpha: 1),
        NSColor(srgbRed: 0.012, green: 0.412, blue: 0.631, alpha: 1)
      ),
      (
        NSColor(srgbRed: 0.937, green: 0.914, blue: 0.996, alpha: 1),
        NSColor(srgbRed: 0.427, green: 0.157, blue: 0.851, alpha: 1)
      ),
      (
        NSColor(srgbRed: 0.855, green: 0.973, blue: 0.953, alpha: 1),
        NSColor(srgbRed: 0.059, green: 0.463, blue: 0.431, alpha: 1)
      ),
      (
        NSColor(srgbRed: 1.000, green: 0.929, blue: 0.867, alpha: 1),
        NSColor(srgbRed: 0.761, green: 0.255, blue: 0.047, alpha: 1)
      ),
    ]
    let hash = name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
    return palettes[abs(hash) % palettes.count]
  }

  static func makeDot(color: NSColor, size: CGFloat = 7.5) -> NSView {
    let v = NSView()
    v.wantsLayer = true
    v.layer?.backgroundColor = color.cgColor
    v.layer?.cornerRadius = size / 2
    v.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      v.widthAnchor.constraint(equalToConstant: size),
      v.heightAnchor.constraint(equalToConstant: size),
    ])
    return v
  }
}

/// Padded pill button with crisp border & hover-free clean alignment (avoids tight bezel clipping).
@MainActor
final class AISessionPaddedButton: NSButton {
  private let padH: CGFloat
  private let fixedHeight: CGFloat

  init(
    title: String, fontSize: CGFloat, weight: NSFont.Weight, padH: CGFloat, height: CGFloat,
    bg: NSColor, fg: NSColor, border: NSColor? = nil, radius: CGFloat = 8,
    target: AnyObject?, action: Selector?
  ) {
    self.padH = padH
    self.fixedHeight = height
    super.init(frame: .zero)
    self.title = title
    self.target = target
    self.action = action
    isBordered = false
    wantsLayer = true
    layer?.cornerRadius = radius
    layer?.backgroundColor = bg.cgColor
    if let border {
      layer?.borderColor = border.cgColor
      layer?.borderWidth = 1
    }
    font = PaxTheme.Typography.label(size: fontSize, weight: weight)
    setTitleColor(fg)
    translatesAutoresizingMaskIntoConstraints = false
    heightAnchor.constraint(equalToConstant: height).isActive = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func setTitleColor(_ color: NSColor) {
    let para = NSMutableParagraphStyle()
    para.alignment = .center
    para.lineBreakMode = .byTruncatingTail
    attributedTitle = NSAttributedString(
      string: title,
      attributes: [
        .font: font ?? PaxTheme.Typography.label(size: 12, weight: .semibold),
        .foregroundColor: color,
        .paragraphStyle: para,
      ])
  }

  func updateAppearance(title newTitle: String, bg: NSColor, fg: NSColor) {
    title = newTitle
    layer?.backgroundColor = bg.cgColor
    setTitleColor(fg)
  }

  override var intrinsicContentSize: NSSize {
    let base = super.intrinsicContentSize
    return NSSize(width: ceil(base.width) + padH * 2, height: fixedHeight)
  }
}

/// Compact two-segment context progress bar; warning tick is only drawn on unfilled track so
/// it never slashes across the inside numeric readout.
final class AISessionContextMiniBarView: NSView {
  private var ctxK = 0
  private var limitK = 200
  private var ghostFromK: Int?
  private var doubleTier = false
  private var severity: AISessionMonitorSeverity = .ok
  private let showLabels: Bool

  init(height: CGFloat, showLabels: Bool) {
    self.showLabels = showLabels
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    heightAnchor.constraint(equalToConstant: height).isActive = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    ctxK: Int, limitK: Int, doubleTier: Bool, severity: AISessionMonitorSeverity,
    ghostFromK: Int? = nil
  ) {
    self.ctxK = ctxK
    self.limitK = max(1, limitK)
    self.ghostFromK = ghostFromK
    self.doubleTier = doubleTier
    self.severity = severity
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let h = bounds.height
    let r = h / 2
    NSColor(srgbRed: 0.905, green: 0.916, blue: 0.935, alpha: 1).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()

    if severity == .ignored {
      let frac = min(1, max(0.14, CGFloat(ctxK) / CGFloat(max(ctxK, limitK))))
      let w = max(showLabels ? 38 : 12, bounds.width * frac)
      AISessionContextStyle.mutedInk.withAlphaComponent(0.75).setFill()
      NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: h), xRadius: r, yRadius: r)
        .fill()
      if showLabels {
        drawText("\(ctxK)k", in: NSRect(x: 0, y: 0, width: w, height: h), right: true)
      }
      return
    }

    if ctxK > limitK {
      let gap: CGFloat = showLabels ? 2 : 1.5
      let usable = max(0, bounds.width - gap)
      let normFrac = min(0.76, max(0.28, CGFloat(limitK) / CGFloat(ctxK)))
      let leftW = usable * normFrac
      let rightW = usable - leftW
      let leftRect = NSRect(x: 0, y: 0, width: leftW, height: h)
      NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 1).setFill()
      NSBezierPath(roundedRect: leftRect, xRadius: r, yRadius: r).fill()
      if showLabels && leftW >= 42 { drawText("\(limitK)k", in: leftRect, right: false) }

      let rightRect = NSRect(x: leftW + gap, y: 0, width: rightW, height: h)
      PaxTheme.DashboardColor.red.setFill()
      NSBezierPath(roundedRect: rightRect, xRadius: r, yRadius: r).fill()
      if showLabels && rightW >= 38 { drawText("+\(ctxK - limitK)k", in: rightRect, right: true) }
      return
    }

    if let fromK = ghostFromK, fromK > ctxK {
      let ghostFrac = min(1, max(0.20, CGFloat(fromK) / CGFloat(limitK)))
      let ghostW = bounds.width * ghostFrac
      let ghostRect = NSRect(x: 0, y: 0, width: ghostW, height: h)
      PaxTheme.DashboardColor.amber.withAlphaComponent(0.22).setFill()
      NSBezierPath(roundedRect: ghostRect, xRadius: r, yRadius: r).fill()
      let markerX = min(bounds.width - 1.5, ghostW - 1.5)
      PaxTheme.DashboardColor.amber.withAlphaComponent(0.55).setFill()
      NSBezierPath(rect: NSRect(x: markerX, y: 0.5, width: 1.5, height: h - 1)).fill()
    }

    let frac = min(1, max(0.16, CGFloat(ctxK) / CGFloat(limitK)))
    let w = max(showLabels ? 40 : 12, bounds.width * frac)
    let fillRect = NSRect(x: 0, y: 0, width: w, height: h)
    AISessionContextStyle.barColor(severity).setFill()
    NSBezierPath(roundedRect: fillRect, xRadius: r, yRadius: r).fill()
    if showLabels { drawText("\(ctxK)k", in: fillRect, right: true) }

    // Draw the 86% warning marker only when still inside the unfilled track so it never cuts text.
    if doubleTier && showLabels && ghostFromK == nil {
      let tickX = bounds.width * 0.86
      if fillRect.maxX < tickX - 2 {
        PaxTheme.DashboardColor.amber.withAlphaComponent(0.75).setFill()
        NSBezierPath(
          roundedRect: NSRect(x: tickX - 0.75, y: 1.5, width: 1.5, height: h - 3),
          xRadius: 0.75, yRadius: 0.75
        ).fill()
      }
    }
  }

  private func drawText(_ text: String, in rect: NSRect, right: Bool) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold),
      .foregroundColor: NSColor.white,
    ]
    let size = (text as NSString).size(withAttributes: attrs)
    let x = right ? rect.maxX - size.width - 7 : rect.minX + 8
    let y = rect.midY - size.height / 2
    (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
  }
}

/// Interactive container view that tracks pointer hover to pause peek auto-retract.
final class AISessionContextHoverHostView: NSView {
  var onHoverChange: ((Bool) -> Void)?
  private var tracking: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    onHoverChange?(true)
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    onHoverChange?(false)
  }
}

extension AISessionContextFocusCardView {
  func makeCopyNoticeBanner(_ text: String) -> NSView {
    let box = NSView()
    box.wantsLayer = true
    box.layer?.cornerRadius = 8
    box.layer?.backgroundColor = AISessionContextStyle.softTint(.ok).cgColor
    box.layer?.borderColor = PaxTheme.DashboardColor.green.withAlphaComponent(0.35).cgColor
    box.layer?.borderWidth = 1

    let lbl = NSTextField(wrappingLabelWithString: "✓  \(text)")
    lbl.font = PaxTheme.Typography.label(size: 11.5, weight: .semibold)
    lbl.textColor = AISessionContextStyle.labelColor(.ok)
    lbl.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(lbl)
    NSLayoutConstraint.activate([
      lbl.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
      lbl.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
      lbl.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
      lbl.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
    ])
    return box
  }

  func makeClaudeTTLRow() -> NSView {
    let lbl = NSTextField(
      labelWithString: isEnglish
        ? "Claude main session is on default 5m cache" : "Claude 主会话当前为默认 5m 缓存")
    lbl.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    lbl.textColor = AISessionContextStyle.labelColor(.warnRewrite)
    let toggle = makeLinkButton(
      showClaudeConfig
        ? (isEnglish ? "Hide config" : "收起配置")
        : (isEnglish ? "View 1h cache config" : "查看 1h 缓存配置"),
      size: 11, weight: .semibold,
      color: NSColor(srgbRed: 0.012, green: 0.412, blue: 0.631, alpha: 1),
      action: #selector(handleToggleClaudeConfig))
    let row = NSStackView(views: [lbl, NSView(), toggle])
    row.orientation = .horizontal
    row.alignment = .centerY
    return row
  }

  func makeClaudeConfigBox() -> NSView {
    let box = NSView()
    box.wantsLayer = true
    box.layer?.cornerRadius = 8
    box.layer?.backgroundColor = AISessionContextStyle.subtleFill.cgColor
    box.layer?.borderColor = AISessionContextStyle.cardBorder.cgColor
    box.layer?.borderWidth = 1

    let code = NSTextField(
      labelWithString: "{ \"env\": { \"ANTHROPIC_PROMPT_CACHE_TTL\": \"1h\" } }")
    code.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
    code.textColor = AISessionContextStyle.secondaryInk
    code.isSelectable = true
    code.lineBreakMode = .byTruncatingTail

    let copyBtn = AISessionPaddedButton(
      title: isEnglish ? "Copy" : "复制", fontSize: 10, weight: .semibold, padH: 8, height: 22,
      bg: .white, fg: AISessionContextStyle.primaryInk,
      border: AISessionContextStyle.cardBorder, radius: 5,
      target: self, action: #selector(handleCopyClaudeSnippet))
    copyBtn.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [code, NSView(), copyBtn])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
      row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -9),
      row.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
      row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
    ])
    return box
  }

  func makeSingleCardFooter(presentation: Presentation, totalSessionCount: Int) -> NSView {
    let hintText =
      presentation == .autoAlert
      ? (isEnglish ? "Session Alert · Hover to pause" : "会话预警 · 悬停暂停收起")
      : (isEnglish ? "Session Alert · Pinned" : "会话预警 · 不自动收起")
    let hint = NSTextField(labelWithString: hintText)
    hint.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    hint.textColor = AISessionContextStyle.secondaryInk

    let allBtn = makeLinkButton(
      isEnglish ? "All (\(totalSessionCount))" : "全部会话 (\(totalSessionCount))",
      size: 11.5, weight: .semibold,
      color: AISessionContextStyle.primaryInk, action: #selector(handleExpandAll))
    let closeBtn = makeLinkButton(
      isEnglish ? "Hide" : "收起", size: 11.5, weight: .medium,
      color: AISessionContextStyle.secondaryInk, action: #selector(handleClose))

    let row = NSStackView(views: [hint, NSView(), allBtn, closeBtn])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    return row
  }

  func makePill(text: String, bg: NSColor, fg: NSColor) -> NSView {
    let pill = NSView()
    pill.wantsLayer = true
    pill.layer?.cornerRadius = 5.5
    pill.layer?.backgroundColor = bg.cgColor
    let lbl = NSTextField(labelWithString: text)
    lbl.font = PaxTheme.Typography.label(size: 10.5, weight: .semibold)
    lbl.textColor = fg
    lbl.lineBreakMode = .byTruncatingTail
    lbl.translatesAutoresizingMaskIntoConstraints = false
    pill.addSubview(lbl)
    NSLayoutConstraint.activate([
      lbl.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 7),
      lbl.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -7),
      lbl.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2.5),
      lbl.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2.5),
      lbl.widthAnchor.constraint(lessThanOrEqualToConstant: 112),
    ])
    return pill
  }

  func makeLinkButton(
    _ title: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, action: Selector
  ) -> NSButton {
    let btn = NSButton(title: title, target: self, action: action)
    btn.isBordered = false
    btn.font = PaxTheme.Typography.label(size: size, weight: weight)
    btn.contentTintColor = color
    return btn
  }
}
