import AppKit
import PaxUI

private final class AIAdvisorThinBar: NSView {
  var fraction: CGFloat = 0 { didSet { needsDisplay = true } }
  private let color: NSColor

  init(color: NSColor) {
    self.color = color
    super.init(frame: .zero)
    heightAnchor.constraint(equalToConstant: 5).isActive = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func draw(_ dirtyRect: NSRect) {
    let r = bounds.height / 2
    PaxTheme.Color.cardBorder.withAlphaComponent(0.55).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
    let w = max(r * 2, bounds.width * min(1, max(0, fraction)))
    color.setFill()
    NSBezierPath(
      roundedRect: NSRect(x: 0, y: 0, width: w, height: bounds.height), xRadius: r, yRadius: r
    ).fill()
  }
}

/// Reusable Card 1 / Card 3 right-hand breakdown list with native floating hover popover.
@MainActor final class AIAdvisorSourceBreakdownView: NSView {
  struct RowItem {
    let title: String
    let amount: Double
    let fraction: CGFloat
    let color: NSColor
    let popTitle: String
    let popMetric: String
    let popNote: String
  }

  private let stack = NSStackView()
  private var popover: AIAdvisorHoverPopover { .shared }

  override init(frame: NSRect) {
    super.init(frame: frame)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let breakdownW = widthAnchor.constraint(equalToConstant: 128)
    breakdownW.priority = .init(750)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      breakdownW,
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil { popover.close() }
  }

  func apply(rows: [RowItem], emptyText: String?) {
    popover.close()
    for sub in stack.arrangedSubviews {
      stack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }
    guard !rows.isEmpty else {
      if let emptyText {
        let empty = NSTextField(wrappingLabelWithString: emptyText)
        empty.font = PaxTheme.Typography.label(size: 11)
        empty.textColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.75)
        empty.alignment = .right
        stack.alignment = .trailing
        stack.addArrangedSubview(empty)
        empty.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }
      return
    }
    stack.alignment = .leading
    for item in rows {
      let row = AIAdvisorSavedSourceRow(
        title: item.title, amount: item.amount, fraction: item.fraction, color: item.color
      ) { [weak self] sourceView, hovering in
        guard let self else { return }
        if hovering {
          self.popover.show(
            title: item.popTitle, metric: item.popMetric, note: item.popNote,
            accent: item.color, from: sourceView)
        } else {
          self.popover.close(from: sourceView)
        }
      }
      stack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
  }
}

@MainActor private final class AIAdvisorSavedSourceRow: NSView {
  private let onHover: (NSView, Bool) -> Void
  private var tracking: NSTrackingArea?
  private var hovered = false { didSet { refreshHighlight() } }

  init(
    title: String, amount: Double, fraction: CGFloat, color: NSColor,
    onHover: @escaping (NSView, Bool) -> Void
  ) {
    self.onHover = onHover
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 4

    let name = NSTextField(labelWithString: title)
    name.font = PaxTheme.Typography.label(size: 11)
    name.textColor = PaxTheme.Color.textSecondary
    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let val = NSTextField(labelWithString: AISessionAdvisorFormat.money(amount))
    val.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    val.textColor = PaxTheme.Color.text
    val.setContentHuggingPriority(.required, for: .horizontal)

    let bar = AIAdvisorThinBar(color: color)
    bar.fraction = amount > 0.005 ? max(0.12, fraction) : 0

    let head = NSStackView(views: [name, NSView(), val])
    head.orientation = .horizontal
    head.alignment = .centerY
    head.spacing = 4

    let vStack = NSStackView(views: [head, bar])
    vStack.orientation = .vertical
    vStack.spacing = 3
    vStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(vStack)
    NSLayoutConstraint.activate([
      vStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
      vStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
      vStack.topAnchor.constraint(equalTo: topAnchor, constant: 1),
      vStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
      head.widthAnchor.constraint(equalTo: vStack.widthAnchor),
      bar.widthAnchor.constraint(equalTo: vStack.widthAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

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
    onHover(self, true)
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    onHover(self, false)
  }

  private func refreshHighlight() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor =
        hovered ? PaxTheme.Color.sidebar.cgColor : NSColor.clear.cgColor
    }
  }
}

/// Shared Style-3 porcelain card container with adaptive PaxTheme surface & border.
final class AISessionAdvisorSurfaceCard: NSView {
  private let radius: CGFloat
  private let soft: Bool

  init(radius: CGFloat = 24, soft: Bool = false) {
    self.radius = radius
    self.soft = soft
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
      layer?.backgroundColor =
        (soft ? PaxTheme.Color.sidebar.withAlphaComponent(0.6) : PaxTheme.Color.card).cgColor
      layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
      layer?.borderWidth = 1
      layer?.cornerRadius = radius
      layer?.shadowColor = NSColor.black.cgColor
      layer?.shadowOpacity = soft ? 0 : 0.035
      layer?.shadowRadius = soft ? 0 : 4
      layer?.shadowOffset = NSSize(width: 0, height: -1)
    }
  }
}
