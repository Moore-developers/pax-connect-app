import AppKit
import PaxCore
import PaxUI

private final class QuickRouteDialogPanel: NSPanel {
  var onCancel: (() -> Void)?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) {
    onCancel?()
  }
}

/// 快速切线全局唯一 120fps 居中纯白精简对话框：全 App 同一时刻严格最多 1 个窗口，支持 Esc / 回车 / 确定关闭。
@MainActor
final class RoutingQuickRoutePopover: NSObject {
  static let shared = RoutingQuickRoutePopover()

  struct Payload {
    let title: String
    let summary: String
    let pillLeft: String
    let pillRight: String
    let tint: NSColor
    let at: Date
  }

  private var panel: QuickRouteDialogPanel?
  private var parentCloseObserver: NSObjectProtocol?

  private static let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
  }()

  private override init() {
    super.init()
  }

  func show(_ payload: Payload, relativeTo anchor: NSView, isEnglish: Bool) {
    closeImmediate()
    guard let parentWindow = anchor.window ?? NSApp.keyWindow ?? NSApp.mainWindow,
      parentWindow.isVisible
    else { return }

    let stamp = Self.timeFormatter.string(from: payload.at)
    let card = buildCard(payload: payload, stamp: stamp, isEnglish: isEnglish)
    card.layoutSubtreeIfNeeded()
    let fit = card.fittingSize
    let size = NSSize(width: max(408, fit.width), height: fit.height)

    let dialog = QuickRouteDialogPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false)
    dialog.isOpaque = false
    dialog.backgroundColor = .clear
    dialog.hasShadow = true
    dialog.level = .floating
    dialog.appearance = NSAppearance(named: .aqua)
    dialog.contentView = card
    dialog.onCancel = { [weak self] in self?.closeAnimated() }

    let parentFrame = parentWindow.frame
    let origin = NSPoint(
      x: round(parentFrame.midX - size.width / 2),
      y: round(parentFrame.midY - size.height / 2 + 24))
    dialog.setFrameOrigin(origin)
    dialog.alphaValue = 0

    parentCloseObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: parentWindow, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.closeImmediate() }
    }

    parentWindow.addChildWindow(dialog, ordered: .above)
    dialog.makeKeyAndOrderFront(nil)
    panel = dialog

    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.16
      ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
      dialog.animator().alphaValue = 1
    }
  }

  func close() {
    closeAnimated()
  }

  @objc private func handleOK() {
    closeAnimated()
  }

  private func closeAnimated() {
    removeParentObserver()
    guard let current = panel else { return }
    panel = nil
    NSAnimationContext.runAnimationGroup(
      { ctx in
        ctx.duration = 0.18
        ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
        current.animator().alphaValue = 0
      },
      completionHandler: {
        Task { @MainActor in
          current.parent?.removeChildWindow(current)
          current.orderOut(nil)
        }
      })
  }

  private func closeImmediate() {
    removeParentObserver()
    if let current = panel {
      panel = nil
      current.parent?.removeChildWindow(current)
      current.orderOut(nil)
    }
  }

  private func removeParentObserver() {
    if let token = parentCloseObserver {
      NotificationCenter.default.removeObserver(token)
      parentCloseObserver = nil
    }
  }

  private func buildCard(payload: Payload, stamp: String, isEnglish: Bool) -> NSView {
    let title = NSTextField(wrappingLabelWithString: payload.title)
    title.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    title.textColor = .labelColor
    title.preferredMaxLayoutWidth = 316
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let timeLabel = NSTextField(labelWithString: stamp)
    timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    timeLabel.textColor = .secondaryLabelColor
    timeLabel.setContentHuggingPriority(.required, for: .horizontal)
    timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let headerRow = NSStackView(views: [title, NSView(), timeLabel])
    headerRow.orientation = .horizontal
    headerRow.alignment = .top
    headerRow.spacing = 8

    let sep = NSBox()
    sep.boxType = .separator

    let summary = NSTextField(wrappingLabelWithString: payload.summary)
    summary.font = NSFont.systemFont(ofSize: 12.5)
    summary.textColor = .secondaryLabelColor
    summary.preferredMaxLayoutWidth = 376

    let pill = Self.makeDestinationPill(
      leftText: payload.pillLeft,
      rightText: payload.pillRight,
      tint: payload.tint)

    let okBtn = PaxButton(
      .secondary, title: isEnglish ? "OK" : "确定",
      target: self, action: #selector(handleOK))
    okBtn.keyEquivalent = "\r"

    let footerRow = NSStackView(views: [NSView(), okBtn])
    footerRow.orientation = .horizontal
    footerRow.alignment = .centerY

    let stack = NSStackView(views: [headerRow, sep, summary, pill, footerRow])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.setCustomSpacing(12, after: pill)
    stack.translatesAutoresizingMaskIntoConstraints = false

    let card = NSView()
    card.translatesAutoresizingMaskIntoConstraints = false
    card.wantsLayer = true
    card.layer?.backgroundColor = NSColor.white.cgColor
    card.layer?.cornerRadius = 16
    card.layer?.borderWidth = 0.5
    card.layer?.borderColor = NSColor(white: 0, alpha: 0.12).cgColor
    card.addSubview(stack)

    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
      sep.widthAnchor.constraint(equalTo: stack.widthAnchor),
      pill.widthAnchor.constraint(equalTo: stack.widthAnchor),
      footerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
      card.widthAnchor.constraint(equalToConstant: 408),
    ])
    return card
  }

  private static func makeDestinationPill(
    leftText: String, rightText: String, tint: NSColor
  ) -> NSView {
    let dot = NSView()
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.wantsLayer = true
    dot.layer?.backgroundColor = tint.cgColor
    dot.layer?.cornerRadius = 3.5

    let destLabel = NSTextField(labelWithString: leftText)
    destLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    destLabel.textColor = .labelColor
    destLabel.lineBreakMode = .byTruncatingTail

    let statusLabel = NSTextField(labelWithString: rightText)
    statusLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
    statusLabel.textColor = tint
    statusLabel.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [dot, destLabel, NSView(), statusLabel])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    row.translatesAutoresizingMaskIntoConstraints = false

    let pill = NSView()
    pill.translatesAutoresizingMaskIntoConstraints = false
    pill.wantsLayer = true
    pill.layer?.backgroundColor = tint.withAlphaComponent(0.08).cgColor
    pill.layer?.cornerRadius = 9
    pill.addSubview(row)

    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 7),
      dot.heightAnchor.constraint(equalToConstant: 7),
      row.topAnchor.constraint(equalTo: pill.topAnchor, constant: 9),
      row.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -9),
      row.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 11),
      row.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -11),
    ])
    return pill
  }
}
