import AppKit
import PaxCore
import PaxUI

/// Card #3: standalone recovery card displayed for 4.5s when a previously warned session
/// compacts back into the safe context zone (xx -> yy).
@MainActor
final class AISessionContextRecoveryCardView: NSView {
  var onExpandAll: (() -> Void)?
  var onClose: (() -> Void)?
  var isEnglish = false

  private let stack = NSStackView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    wantsLayer = true
    layer?.backgroundColor = NSColor.white.cgColor

    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 13),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(_ rec: AISessionMonitorRecovery, totalSessionCount: Int) {
    for sub in stack.arrangedSubviews {
      stack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }

    addFullWidth(makeTopRow(rec))

    let title = NSTextField(labelWithString: rec.title)
    title.font = PaxTheme.Typography.label(size: 13.5, weight: .semibold)
    title.textColor = AISessionContextStyle.primaryInk
    title.lineBreakMode = .byTruncatingTail
    title.toolTip = rec.title
    addFullWidth(title)

    addFullWidth(makeDropBox(rec))

    let sep = NSBox()
    sep.boxType = .separator
    addFullWidth(sep)
    addFullWidth(makeFooter(totalSessionCount: totalSessionCount))
  }

  private func addFullWidth(_ view: NSView) {
    stack.addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
  }

  private func makeTopRow(_ rec: AISessionMonitorRecovery) -> NSView {
    let check = makeCheckBadge()
    let projColors = AISessionContextStyle.projectBadgeColors(for: rec.projectName)
    let projPill = makePill(text: rec.projectName, bg: projColors.bg, fg: projColors.fg)
    let okPill = makePill(
      text: isEnglish ? "Recovered" : "已恢复正常", bg: AISessionContextStyle.softTint(.ok),
      fg: AISessionContextStyle.labelColor(.ok))

    var leftViews: [NSView] = [check, projPill]
    if !rec.cli.isEmpty && rec.cli.caseInsensitiveCompare(rec.projectName) != .orderedSame {
      leftViews.append(
        makePill(
          text: rec.cli, bg: AISessionContextStyle.subtleFill,
          fg: AISessionContextStyle.secondaryInk))
    }
    leftViews.append(okPill)

    let left = NSStackView(views: leftViews)
    left.orientation = .horizontal
    left.alignment = .centerY
    left.spacing = 5

    let closeBtn = NSButton(
      title: isEnglish ? "Hide" : "收起", target: self, action: #selector(handleClose))
    closeBtn.isBordered = false
    closeBtn.font = PaxTheme.Typography.label(size: 11.5, weight: .medium)
    closeBtn.contentTintColor = AISessionContextStyle.secondaryInk

    let row = NSStackView(views: [left, NSView(), closeBtn])
    row.orientation = .horizontal
    row.alignment = .centerY
    return row
  }

  private func makeDropBox(_ rec: AISessionMonitorRecovery) -> NSView {
    let box = NSView()
    box.wantsLayer = true
    box.layer?.cornerRadius = 10
    box.layer?.backgroundColor = AISessionContextStyle.softTint(.ok).cgColor
    box.layer?.borderColor = PaxTheme.DashboardColor.green.withAlphaComponent(0.28).cgColor
    box.layer?.borderWidth = 1

    let attr = NSMutableAttributedString(
      string: "\(rec.fromContextK)k",
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
        .foregroundColor: AISessionContextStyle.mutedInk,
        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
      ])
    attr.append(
      NSAttributedString(
        string: "  →  ",
        attributes: [
          .font: PaxTheme.Typography.label(size: 12, weight: .bold),
          .foregroundColor: AISessionContextStyle.labelColor(.ok),
        ]))
    attr.append(
      NSAttributedString(
        string: "\(rec.toContextK)k",
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .bold),
          .foregroundColor: AISessionContextStyle.labelColor(.ok),
        ]))
    attr.append(
      NSAttributedString(
        string: " / \(rec.limitK)k",
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
          .foregroundColor: AISessionContextStyle.secondaryInk,
        ]))
    let moveLbl = NSTextField(labelWithAttributedString: attr)

    let savePill = makePill(
      text: isEnglish ? "-\(rec.dropPercent)% / step" : "单次省 \(rec.dropPercent)%",
      bg: PaxTheme.DashboardColor.green.withAlphaComponent(0.16),
      fg: AISessionContextStyle.labelColor(.ok))
    let top = NSStackView(views: [moveLbl, NSView(), savePill])
    top.orientation = .horizontal
    top.alignment = .centerY

    let bar = AISessionContextMiniBarView(height: 10, showLabels: false)
    bar.apply(
      ctxK: rec.toContextK, limitK: rec.limitK, doubleTier: false, severity: .ok,
      ghostFromK: rec.fromContextK)

    let costPart: String
    if rec.compactCostUSD > 0 {
      costPart =
        isEnglish
        ? "Compaction #\(max(1, rec.compactOps)) · ~\(AISessionMonitorEvaluator.formatMoney(rec.compactCostUSD))"
        : "第 \(max(1, rec.compactOps)) 次压缩 · 约花 \(AISessionMonitorEvaluator.formatMoney(rec.compactCostUSD))"
    } else {
      costPart =
        isEnglish ? "Compaction #\(max(1, rec.compactOps))" : "第 \(max(1, rec.compactOps)) 次压缩"
    }
    let leftMeta = NSTextField(labelWithString: costPart)
    leftMeta.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    leftMeta.textColor = AISessionContextStyle.labelColor(.ok)

    let rightMeta = NSTextField(
      labelWithString: isEnglish
        ? "\(AISessionMonitorEvaluator.formatMoney(rec.fromStepCost)) → \(AISessionMonitorEvaluator.formatMoney(rec.toStepCost))/step"
        : "每次 \(AISessionMonitorEvaluator.formatMoney(rec.fromStepCost)) → \(AISessionMonitorEvaluator.formatMoney(rec.toStepCost))"
    )
    rightMeta.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    rightMeta.textColor = AISessionContextStyle.secondaryInk
    let meta = NSStackView(views: [leftMeta, NSView(), rightMeta])
    meta.orientation = .horizontal
    meta.alignment = .centerY

    let inner = NSStackView(views: [top, bar, meta])
    inner.orientation = .vertical
    inner.alignment = .leading
    inner.spacing = 7
    inner.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(inner)
    NSLayoutConstraint.activate([
      inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 11),
      inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -11),
      inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 9),
      inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -9),
      top.widthAnchor.constraint(equalTo: inner.widthAnchor),
      bar.widthAnchor.constraint(equalTo: inner.widthAnchor),
      meta.widthAnchor.constraint(equalTo: inner.widthAnchor),
    ])
    return box
  }

  private func makeFooter(totalSessionCount: Int) -> NSView {
    let hint = NSTextField(
      labelWithString: isEnglish ? "Compacted · Auto-hides in 4.5s" : "压缩完成 · 4.5 秒后自动收起")
    hint.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    hint.textColor = AISessionContextStyle.secondaryInk

    let allBtn = NSButton(
      title: isEnglish ? "All (\(totalSessionCount))" : "全部会话 (\(totalSessionCount))",
      target: self, action: #selector(handleExpandAll))
    allBtn.isBordered = false
    allBtn.font = PaxTheme.Typography.label(size: 11.5, weight: .semibold)
    allBtn.contentTintColor = AISessionContextStyle.primaryInk

    let row = NSStackView(views: [hint, NSView(), allBtn])
    row.orientation = .horizontal
    row.alignment = .centerY
    return row
  }

  private func makeCheckBadge() -> NSView {
    let badge = NSView()
    badge.wantsLayer = true
    badge.layer?.cornerRadius = 9
    badge.layer?.backgroundColor = PaxTheme.DashboardColor.green.cgColor
    badge.translatesAutoresizingMaskIntoConstraints = false
    let lbl = NSTextField(labelWithString: "✓")
    lbl.font = PaxTheme.Typography.label(size: 10.5, weight: .bold)
    lbl.textColor = .white
    lbl.alignment = .center
    lbl.translatesAutoresizingMaskIntoConstraints = false
    badge.addSubview(lbl)
    NSLayoutConstraint.activate([
      badge.widthAnchor.constraint(equalToConstant: 18),
      badge.heightAnchor.constraint(equalToConstant: 18),
      lbl.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
      lbl.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
    ])
    return badge
  }

  private func makePill(text: String, bg: NSColor, fg: NSColor) -> NSView {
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

  @objc private func handleExpandAll() { onExpandAll?() }
  @objc private func handleClose() { onClose?() }
}
