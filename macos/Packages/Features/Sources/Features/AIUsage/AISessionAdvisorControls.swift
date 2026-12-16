import AppKit
import PaxUI

/// Tinted info/warning banner for auto-detected Claude config inside the detail drawer.
final class AIAdvisorTintedBanner: NSView {
  private let urgency: AISessionAdvisorUrgency
  init(urgency: AISessionAdvisorUrgency) {
    self.urgency = urgency
    super.init(frame: .zero)
    wantsLayer = true
    refreshAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }
  private func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = urgency.softTint.cgColor
      layer?.borderColor = urgency.selectedBorder.cgColor
      layer?.borderWidth = 1
      layer?.cornerRadius = 14
    }
  }
}

/// Clickable comparison option row inside the detail drawer (live-linked to the fork chart).
@MainActor final class AIAdvisorOptionRow: NSView {
  private let isKeep: Bool
  private let isBest: Bool
  private let isPlotted: Bool
  private let onClick: (() -> Void)?

  init(
    title: String, price: String, deltaText: String?, deltaPositive: Bool,
    isKeep: Bool, isBest: Bool, isPlotted: Bool, onClick: (() -> Void)?
  ) {
    self.isKeep = isKeep
    self.isBest = isBest
    self.isPlotted = isPlotted
    self.onClick = onClick
    super.init(frame: .zero)
    wantsLayer = true

    let t = NSTextField(labelWithString: title)
    t.font = PaxTheme.Typography.label(
      size: 12, weight: (isBest || isPlotted) ? .semibold : .regular)
    t.textColor = isKeep ? PaxTheme.Color.textSecondary : PaxTheme.Color.text
    t.lineBreakMode = .byTruncatingTail
    t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let p = NSTextField(labelWithString: price)
    p.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    p.textColor = PaxTheme.Color.text
    p.setContentHuggingPriority(.required, for: .horizontal)

    var rightViews: [NSView] = [p]
    if let deltaText {
      let d = NSTextField(labelWithString: deltaText)
      d.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
      d.textColor =
        deltaPositive
        ? PaxTheme.DashboardColor.greenLabel
        : ((deltaText.hasPrefix("多花") || deltaText.hasPrefix("+"))
          ? PaxTheme.DashboardColor.redLabel : PaxTheme.Color.textSecondary)
      d.setContentHuggingPriority(.required, for: .horizontal)
      rightViews.append(d)
    }

    let rightStack = NSStackView(views: rightViews)
    rightStack.orientation = .horizontal
    rightStack.spacing = 6

    let row = NSStackView(views: [t, NSView(), rightStack])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
    ])
    refreshAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func mouseUp(with event: NSEvent) {
    guard let onClick else { return }
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt) { onClick() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }

  private func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.cornerRadius = 12
      if isKeep {
        layer?.backgroundColor = PaxTheme.Color.sidebar.withAlphaComponent(0.6).cgColor
        layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
        layer?.borderWidth = 1
      } else if isBest || isPlotted {
        layer?.backgroundColor =
          isBest
          ? PaxTheme.DashboardColor.green.withAlphaComponent(0.09).cgColor
          : PaxTheme.Color.card.cgColor
        layer?.borderColor =
          PaxTheme.DashboardColor.green.withAlphaComponent(isPlotted ? 0.65 : 0.38).cgColor
        layer?.borderWidth = isPlotted ? 1.5 : 1
      } else {
        layer?.backgroundColor = PaxTheme.Color.card.cgColor
        layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
        layer?.borderWidth = 1
      }
    }
  }
}

/// Read-only status pill displaying whether local Claude config was read.
final class AIAdvisorClaudeStatusPill: NSView {
  private let dot = NSView()
  private let label = NSTextField(labelWithString: "")
  private var config: AISessionClaudeConfig

  init(config: AISessionClaudeConfig, english: Bool = false) {
    self.config = config
    super.init(frame: .zero)
    wantsLayer = true
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3.5
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 7),
      dot.heightAnchor.constraint(equalToConstant: 7),
    ])
    label.stringValue = config.statusLabel(english: english)
    label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    let row = NSStackView(views: [dot, label])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
    ])
    setContentHuggingPriority(.required, for: .horizontal)
    refreshAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func update(config: AISessionClaudeConfig, english: Bool) {
    let nextLabel = config.statusLabel(english: english)
    let changed = self.config != config || label.stringValue != nextLabel
    guard changed else { return }
    self.config = config
    label.stringValue = nextLabel
    refreshAppearance()
  }

  override func layout() {
    super.layout()
    layer?.cornerRadius = bounds.height / 2
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }

  private func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      switch config.status {
      case .loaded:
        dot.layer?.backgroundColor =
          (config.isMainOneHour ? PaxTheme.DashboardColor.green : PaxTheme.DashboardColor.amber)
          .cgColor
        layer?.backgroundColor = PaxTheme.Color.card.cgColor
        layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
        layer?.borderWidth = 1
        label.textColor = PaxTheme.Color.textSecondary
      case .notFound:
        dot.layer?.backgroundColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.6).cgColor
        layer?.backgroundColor = PaxTheme.Color.sidebar.cgColor
        layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
        layer?.borderWidth = 1
        label.textColor = PaxTheme.Color.textSecondary
      }
    }
  }
}

@MainActor final class AIAdvisorFilterChip: NSView {
  private let label = NSTextField(labelWithString: "")
  private var active: Bool
  private let onClick: () -> Void

  init(title: String, active: Bool, onClick: @escaping () -> Void) {
    self.active = active
    self.onClick = onClick
    super.init(frame: .zero)
    wantsLayer = true
    label.stringValue = title
    label.font = NSFont.monospacedDigitSystemFont(
      ofSize: 11.5, weight: active ? .semibold : .medium)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
    ])
    setContentHuggingPriority(.required, for: .horizontal)
    refreshAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func update(title: String, active: Bool) {
    if label.stringValue != title { label.stringValue = title }
    if self.active != active {
      self.active = active
      label.font = NSFont.monospacedDigitSystemFont(
        ofSize: 11.5, weight: active ? .semibold : .medium)
      refreshAppearance()
    }
  }

  override func layout() {
    super.layout()
    layer?.cornerRadius = bounds.height / 2
  }

  override func mouseUp(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt) { onClick() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }

  private func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      if active {
        layer?.backgroundColor = PaxTheme.Color.selected.cgColor
        layer?.borderWidth = 0
        label.textColor = PaxTheme.Color.selectedText
      } else {
        layer?.backgroundColor = PaxTheme.Color.card.cgColor
        layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
        layer?.borderWidth = 1
        label.textColor = PaxTheme.Color.textSecondary
      }
    }
  }
}

/// Native non-interactive hover popover matching PaxChartTooltipCoordinator behavior.
@MainActor final class AIAdvisorHoverPopover {
  static let shared = AIAdvisorHoverPopover()
  private final class ContentView: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.ignoresMouseEvents = true
    }
  }

  private let popover = NSPopover()
  private let content = ContentView()
  private weak var owner: NSView?

  init() {
    let vc = NSViewController()
    vc.view = content
    popover.contentViewController = vc
    popover.behavior = .applicationDefined
    popover.animates = false
  }

  func show(title: String, metric: String, note: String, accent: NSColor, from host: NSView) {
    guard host.window != nil else { return }
    if owner !== host { popover.close() }
    owner = host
    for sub in content.subviews { sub.removeFromSuperview() }

    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.backgroundColor = accent.cgColor
    dot.layer?.cornerRadius = 3.5
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 7),
      dot.heightAnchor.constraint(equalToConstant: 7),
    ])

    let t = NSTextField(labelWithString: title)
    t.font = PaxTheme.Typography.label(size: 11.5, weight: .semibold)
    t.textColor = PaxTheme.Color.text

    let head = NSStackView(views: [dot, t])
    head.orientation = .horizontal
    head.alignment = .centerY
    head.spacing = 6

    let m = NSTextField(labelWithString: metric)
    m.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    m.textColor = PaxTheme.DashboardColor.greenLabel

    let n = NSTextField(wrappingLabelWithString: note)
    n.font = PaxTheme.Typography.caption()
    n.textColor = PaxTheme.Color.textSecondary
    n.preferredMaxLayoutWidth = 228

    let stack = NSStackView(views: [head, m, n])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 5
    stack.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
      stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
      stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
      stack.widthAnchor.constraint(lessThanOrEqualToConstant: 236),
    ])
    content.layoutSubtreeIfNeeded()
    let fit = content.fittingSize
    let size = NSSize(width: ceil(max(fit.width, 200)), height: ceil(fit.height))
    content.setFrameSize(size)
    popover.contentSize = size
    popover.show(relativeTo: host.bounds, of: host, preferredEdge: .minY)
  }

  func close(from host: NSView) {
    guard owner === host else { return }
    close()
  }

  func close() {
    owner = nil
    popover.close()
  }
}

/// Subtle `?` hover icon that opens a shared non-interactive explanation popover.
@MainActor final class AIAdvisorHelpIcon: NSView {
  private let iconView = NSImageView()
  private var tracking: NSTrackingArea?
  private var popTitle = ""
  private var popMetric = ""
  private var popNote = ""
  private var popAccent: NSColor = PaxTheme.DashboardColor.green
  private var hovered = false { didSet { refreshTint() } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    if let img = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: "说明") {
      let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
      iconView.image = img.withSymbolConfiguration(cfg)
    }
    iconView.imageScaling = .scaleProportionallyDown
    iconView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(iconView)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 14),
      heightAnchor.constraint(equalToConstant: 14),
      iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    refreshTint()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func configure(title: String, metric: String, note: String, accent: NSColor) {
    popTitle = title
    popMetric = metric
    popNote = note
    popAccent = accent
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil { AIAdvisorHoverPopover.shared.close(from: self) }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    guard !popTitle.isEmpty else { return }
    AIAdvisorHoverPopover.shared.show(
      title: popTitle, metric: popMetric, note: popNote, accent: popAccent, from: self)
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    AIAdvisorHoverPopover.shared.close(from: self)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshTint()
  }

  private func refreshTint() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      iconView.contentTintColor =
        hovered ? PaxTheme.Color.text : PaxTheme.Color.textSecondary.withAlphaComponent(0.75)
    }
  }
}

/// Pill badge styled with Pax semantic soft fill or coral solid fill (supports reuse!).
final class AISessionAdvisorBadge: NSView {
  private let label = NSTextField(labelWithString: "")
  private var urgency: AISessionAdvisorUrgency

  init(text: String, urgency: AISessionAdvisorUrgency) {
    self.urgency = urgency
    super.init(frame: .zero)
    wantsLayer = true
    label.stringValue = text
    label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
    ])
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    refreshAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(text: String, urgency: AISessionAdvisorUrgency) {
    self.urgency = urgency
    label.stringValue = text
    refreshAppearance()
  }

  override func layout() {
    super.layout()
    layer?.cornerRadius = bounds.height / 2
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }

  private func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      if urgency.solidBadge {
        layer?.backgroundColor = PaxTheme.DashboardColor.red.cgColor
        label.textColor = .white
      } else {
        layer?.backgroundColor = urgency.softTint.cgColor
        label.textColor = urgency.labelColor
      }
    }
  }
}
