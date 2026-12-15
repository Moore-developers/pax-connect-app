import AppKit
import PaxCore
import PaxUI

/// 菜单栏故障自动切线浮层：极简 3 块结构 + 纯白底 + 图 2 同款浅绿高亮条，120fps `PaxPopover`。
@MainActor
public final class MenuBarFailoverOverlay {
  private let popover = PaxPopover(behavior: .transient)
  private var lastShownNoticeID: String?
  private var autoDismissTask: Task<Void, Never>?

  private static let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
  }()

  public init() {}

  public func sync(
    connection: ConnectionStore,
    statusButton: NSStatusBarButton?,
    context: PresentationContext
  ) {
    guard let notice = connection.latestFailoverNotice else {
      if popover.isShown { close() }
      return
    }
    guard notice.id != lastShownNoticeID else { return }
    guard let button = statusButton, button.window != nil else { return }
    lastShownNoticeID = notice.id
    if popover.isShown { popover.close() }

    let isEN = context.language == .english
    popover.prepare(
      fingerprint: "menubar-failover-v3|\(notice.id)|\(isEN ? "en" : "zh")",
      width: 336, maxHeight: 240,
      insets: NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
    ) { [weak self] in
      self?.buildContent(notice: notice, connection: connection, isEnglish: isEN) ?? NSView()
    }
    popover.show(
      relativeTo: button.bounds, of: button, preferredEdge: .minY,
      appearance: NSAppearance(named: .aqua),
      glassTintColor: NSColor.white,
      activateForKeyPresentation: true)
    if let contentView = popover.popover.contentViewController?.view {
      contentView.wantsLayer = true
      contentView.layer?.backgroundColor = NSColor.white.cgColor
    }

    autoDismissTask?.cancel()
    autoDismissTask = Task { @MainActor [weak self, weak connection] in
      try? await Task.sleep(for: .seconds(12))
      guard let self, !Task.isCancelled else { return }
      self.close()
      connection?.dismissFailoverNotice()
    }
  }

  public func close() {
    autoDismissTask?.cancel()
    autoDismissTask = nil
    popover.close()
  }

  private func buildContent(
    notice: AutoFailoverNotice,
    connection: ConnectionStore,
    isEnglish: Bool
  ) -> NSView {
    let causeLabel = Self.humanCause(notice.cause, isEnglish: isEnglish)
    let timeText = Self.timeFormatter.string(from: notice.at)

    // 1. 标题行：左主标题 + 右时间
    let title = NSTextField(
      labelWithString: notice.exhausted
        ? (isEnglish ? "Multiple Routes Unreachable" : "多条线路不可达")
        : (isEnglish ? "Primary Route Switched" : "已自动切换主线路"))
    title.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    title.textColor = .labelColor

    let stamp = NSTextField(labelWithString: timeText)
    stamp.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    stamp.textColor = .secondaryLabelColor
    stamp.setContentHuggingPriority(.required, for: .horizontal)

    let headerRow = NSStackView(views: [title, NSView(), stamp])
    headerRow.orientation = .horizontal
    headerRow.alignment = .firstBaseline

    let sep = NSBox()
    sep.boxType = .separator

    // 2. 原因一句话
    let reasonText: String
    if notice.exhausted {
      reasonText =
        isEnglish
        ? "“\(notice.fromRouteName)” (\(causeLabel)) and fallback routes failed. Check your network."
        : "原线路「\(notice.fromRouteName)」\(causeLabel)，备用线路也均不可达，请检查网络。"
    } else {
      reasonText =
        isEnglish
        ? "“\(notice.fromRouteName)” \(causeLabel.lowercased()), switched to:"
        : "原线路「\(notice.fromRouteName)」\(causeLabel)，已切换至："
    }
    let reason = NSTextField(wrappingLabelWithString: reasonText)
    reason.font = NSFont.systemFont(ofSize: 12.5)
    reason.textColor = .secondaryLabelColor
    reason.preferredMaxLayoutWidth = 304

    // 3. 高亮目标线路条（对齐图 2 浅绿圆角胶囊条）
    var views: [NSView] = [headerRow, sep, reason]
    if !notice.exhausted {
      let pill = Self.makeRoutePill(
        name: notice.toRouteName,
        latencyMS: notice.latencyMS,
        isEnglish: isEnglish)
      views.append(pill)
    }

    // 4. 底部操作按钮
    var buttons: [NSView] = []
    let canRevert =
      !notice.exhausted
      && !notice.fromRouteID.isEmpty
      && (connection.routesStore?.routes.contains(where: {
        $0.id == notice.fromRouteID && !$0.hidden
      }) == true)
    if canRevert {
      let revert = PaxButton(
        .secondary, title: isEnglish ? "Switch Back" : "切回原线路",
        target: nil, action: nil)
      MenuBarUpdateViews.attachAction(to: revert, key: "paxFailoverRevert") {
        [weak self, weak connection] in
        self?.close()
        connection?.dismissFailoverNotice()
        Task { @MainActor in
          await connection?.selectRoute(notice.fromRouteID)
        }
      }
      buttons.append(revert)
    }
    let okBtn = PaxButton(
      .prominent, title: isEnglish ? "Got It" : "知道了",
      target: nil, action: nil)
    okBtn.keyEquivalent = "\r"
    MenuBarUpdateViews.attachAction(to: okBtn, key: "paxFailoverDismiss") {
      [weak self, weak connection] in
      self?.close()
      connection?.dismissFailoverNotice()
    }
    buttons.append(okBtn)

    let buttonRow = NSStackView(views: [NSView()] + buttons)
    buttonRow.orientation = .horizontal
    buttonRow.spacing = 8
    views.append(buttonRow)

    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.setCustomSpacing(12, after: views[views.count - 2])
    stack.translatesAutoresizingMaskIntoConstraints = false

    let container = NSView()
    container.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(stack)
    var constraints: [NSLayoutConstraint] = [
      stack.topAnchor.constraint(equalTo: container.topAnchor),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
      sep.widthAnchor.constraint(equalTo: stack.widthAnchor),
      buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
      container.widthAnchor.constraint(equalToConstant: 304),
    ]
    if !notice.exhausted, views.count >= 4 {
      constraints.append(views[3].widthAnchor.constraint(equalTo: stack.widthAnchor))
    }
    NSLayoutConstraint.activate(constraints)
    return container
  }

  private static func makeRoutePill(name: String, latencyMS: UInt32, isEnglish: Bool) -> NSView {
    let dot = NSView()
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.wantsLayer = true
    dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
    dot.layer?.cornerRadius = 3.5

    let nameLabel = NSTextField(labelWithString: name)
    nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    nameLabel.textColor = .labelColor
    nameLabel.lineBreakMode = .byTruncatingTail

    let msText = latencyMS > 0 ? "\(latencyMS) ms" : (isEnglish ? "Active" : "已连接")
    let msLabel = NSTextField(labelWithString: msText)
    msLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    msLabel.textColor = .systemGreen
    msLabel.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [dot, nameLabel, NSView(), msLabel])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    row.translatesAutoresizingMaskIntoConstraints = false

    let pill = NSView()
    pill.translatesAutoresizingMaskIntoConstraints = false
    pill.wantsLayer = true
    pill.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.09).cgColor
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

  private static func humanCause(_ code: String, isEnglish: Bool) -> String {
    let c = code.lowercased()
    if c.contains("timeout") || c.contains("deadline") {
      return isEnglish ? "Timed Out" : "连接超时"
    }
    if c.contains("refused") || c.contains("reset") {
      return isEnglish ? "Refused" : "远端拒绝"
    }
    if c.contains("unreachable") || c.contains("eof") {
      return isEnglish ? "Unreachable" : "出口不可达"
    }
    return isEnglish ? "Failed" : "连接异常"
  }
}
