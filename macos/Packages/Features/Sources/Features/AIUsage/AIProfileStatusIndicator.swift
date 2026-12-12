import AppKit
import PaxCore
import PaxUI

/// Structured health diagnosis shown by the left client card's status icon and hover popover.
struct AIProfileClientDiagnosis {
  enum Severity { case ok, warning, error, neutral }
  let severity: Severity
  let title: String
  let targetDetail: String
  let issueDetail: String?
  let suggestion: String

  var symbol: String {
    switch severity {
    case .ok: return "checkmark.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .error: return "xmark.octagon.fill"
    case .neutral: return "minus.circle"
    }
  }

  @MainActor
  var color: NSColor {
    switch severity {
    case .ok: return PaxTheme.Color.healthy
    case .warning: return PaxTheme.Color.warning
    case .error: return PaxTheme.Color.error
    case .neutral: return PaxTheme.Color.textSecondary
    }
  }
}

/// 15pt semantic status icon on each left client card; hovering opens a Tier-1 diagnostic popover.
@MainActor
final class AIProfileStatusIconView: NSView {
  private let diagnosis: AIProfileClientDiagnosis
  private let iconView = NSImageView()
  private var hoverTask: Task<Void, Never>?
  private var popover: NSPopover?

  init(diagnosis: AIProfileClientDiagnosis) {
    self.diagnosis = diagnosis
    super.init(frame: .zero)
    iconView.image = PaxIcon.image(diagnosis.symbol, size: 14, weight: .semibold)
    iconView.contentTintColor = diagnosis.color
    iconView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(iconView)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(diagnosis.title)
    toolTip = diagnosis.title
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 18),
      heightAnchor.constraint(equalToConstant: 18),
      iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds.insetBy(dx: -3, dy: -3),
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }

  override func mouseEntered(with event: NSEvent) {
    hoverTask?.cancel()
    hoverTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, let self, self.window != nil else { return }
      self.showPopover()
    }
  }

  override func mouseExited(with event: NSEvent) {
    hoverTask?.cancel()
    hoverTask = nil
    closePopover()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      hoverTask?.cancel()
      closePopover()
    }
    super.viewWillMove(toWindow: newWindow)
  }

  private func showPopover() {
    guard popover?.isShown != true else { return }
    let controller = DiagnosisPopoverController(diagnosis: diagnosis)
    let pop = NSPopover()
    pop.behavior = .transient
    pop.animates = !PaxMotion.reducesMotion
    pop.contentViewController = controller
    pop.show(relativeTo: bounds, of: self, preferredEdge: .maxX)
    popover = pop
  }

  private func closePopover() {
    popover?.close()
    popover = nil
  }
}

@MainActor
private final class DiagnosisPopoverController: NSViewController {
  private let diagnosis: AIProfileClientDiagnosis

  init(diagnosis: AIProfileClientDiagnosis) {
    self.diagnosis = diagnosis
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    let popoverWidth: CGFloat = 256
    let horizontalInset: CGFloat = 16
    let verticalInset: CGFloat = 14
    let contentWidth = popoverWidth - horizontalInset * 2

    let icon = PaxIcon.view(diagnosis.symbol, size: 13, weight: .semibold)
    icon.contentTintColor = diagnosis.color
    let title = PaxText.label(
      diagnosis.title, font: PaxTheme.Typography.label(size: 13, weight: .semibold), wrapping: true)
    title.textColor = PaxTheme.Color.text
    let head = AIUsageLayout.stack([icon, title], vertical: false)
    head.alignment = .centerY
    head.spacing = 6

    var items: [NSView] = [head]
    if !diagnosis.targetDetail.isEmpty {
      let isPath = diagnosis.targetDetail.hasPrefix("/")
      let displayTarget =
        isPath
        ? (diagnosis.targetDetail as NSString).abbreviatingWithTildeInPath
        : diagnosis.targetDetail
      let targetFont =
        isPath
        ? NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        : PaxTheme.Typography.caption()
      let target = PaxText.label(displayTarget, font: targetFont, secondary: true, wrapping: true)
      target.preferredMaxLayoutWidth = contentWidth
      items.append(target)
    }
    if let issue = diagnosis.issueDetail, !issue.isEmpty {
      let issueLabel = PaxText.label(
        issue, font: PaxTheme.Typography.caption(), secondary: false, wrapping: true)
      issueLabel.textColor = PaxTheme.Color.text
      issueLabel.preferredMaxLayoutWidth = contentWidth
      items.append(issueLabel)
    }

    let lastHeaderItem = items.last
    if !diagnosis.suggestion.isEmpty {
      let tip = PaxText.label(
        diagnosis.suggestion, font: PaxTheme.Typography.caption(), secondary: true, wrapping: true)
      tip.textColor = PaxTheme.Color.textSecondary
      tip.preferredMaxLayoutWidth = contentWidth
      items.append(tip)
    }

    let stack = AIUsageLayout.stack(items)
    stack.spacing = 4
    if let lastHeaderItem, !diagnosis.suggestion.isEmpty {
      stack.setCustomSpacing(10, after: lastHeaderItem)
    }
    stack.translatesAutoresizingMaskIntoConstraints = false

    let container = NSView()
    container.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: container.topAnchor, constant: verticalInset),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: horizontalInset),
      stack.trailingAnchor.constraint(
        equalTo: container.trailingAnchor, constant: -horizontalInset),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -verticalInset),
      container.widthAnchor.constraint(equalToConstant: popoverWidth),
    ])
    container.layoutSubtreeIfNeeded()
    let fit = container.fittingSize
    preferredContentSize = NSSize(width: popoverWidth, height: max(64, ceil(fit.height)))
    view = container
  }
}

extension AIUsageViewController {
  func clientDiagnosis(for client: AIClient) -> AIProfileClientDiagnosis {
    if !store.preview && !store.configuration.available {
      return AIProfileClientDiagnosis(
        severity: .error,
        title: interfaceCopy.text("profile_wb.diag_err_unavailable"),
        targetDetail: client.rawValue,
        issueDetail: store.configuration.error(context: interfaceCopy.context),
        suggestion: interfaceCopy.text("profile_wb.diag_tip_recheck"))
    }
    let binding = store.bindings[client]
    let bound = store.profiles.first { $0.id == binding?.profileID }
    let targetDetail: String = {
      if let bound {
        if bound.kind == "native" {
          return "\(bound.name) · \(interfaceCopy.text("profile_wb.official_account"))"
        }
        return bound.endpoint.isEmpty ? bound.name : "\(bound.name) · \(bound.endpoint)"
      }
      if let ep = binding?.endpoint, !ep.isEmpty { return ep }
      return binding?.targetPath ?? ""
    }()
    switch binding?.state {
    case "invalid":
      return AIProfileClientDiagnosis(
        severity: .error,
        title: interfaceCopy.text("profile_wb.diag_err_invalid"),
        targetDetail: targetDetail,
        issueDetail: binding?.reason,
        suggestion: interfaceCopy.text("profile_wb.diag_tip_recheck"))
    case "recovery_required":
      return AIProfileClientDiagnosis(
        severity: .error,
        title: interfaceCopy.text("profile_wb.diag_err_recovery"),
        targetDetail: targetDetail,
        issueDetail: binding?.reason,
        suggestion: interfaceCopy.text("profile_wb.diag_tip_recheck"))
    case "changed":
      let diffText =
        binding?.externalDiff.isEmpty == false
        ? binding!.externalDiff.joined(separator: "\n")
        : binding?.reason
      return AIProfileClientDiagnosis(
        severity: .warning,
        title: interfaceCopy.text("profile_wb.diag_warn_changed"),
        targetDetail: targetDetail,
        issueDetail: diffText,
        suggestion: interfaceCopy.text("profile_wb.diag_tip_recheck"))
    case "pending":
      return AIProfileClientDiagnosis(
        severity: .warning,
        title: interfaceCopy.text("profile_wb.diag_warn_pending"),
        targetDetail: targetDetail,
        issueDetail: binding?.reason,
        suggestion: interfaceCopy.text("profile_wb.diag_tip_switch"))
    case "applied":
      if let bound, bound.kind != "native" && !bound.hasKey {
        return AIProfileClientDiagnosis(
          severity: .warning,
          title: interfaceCopy.text("profile_wb.diag_warn_missing_key"),
          targetDetail: targetDetail,
          issueDetail: nil,
          suggestion: interfaceCopy.text("profile_wb.diag_tip_missing_key"))
      }
      if let bound, bound.kind != "native",
        Self.isLikelyProtocolMismatch(endpoint: bound.endpoint, for: client)
      {
        return AIProfileClientDiagnosis(
          severity: .warning,
          title: interfaceCopy.text("profile_wb.diag_warn_protocol"),
          targetDetail: targetDetail,
          issueDetail: interfaceCopy.text(
            "profile_wb.diag_warn_protocol_detail", ["client": client.rawValue]),
          suggestion: interfaceCopy.text("profile_wb.diag_tip_protocol"))
      }
      return AIProfileClientDiagnosis(
        severity: .ok,
        title: interfaceCopy.text(
          "profile_wb.diag_ok_applied",
          ["name": bound?.name ?? interfaceCopy.text("profile_wb.official_account")]),
        targetDetail: targetDetail,
        issueDetail: nil,
        suggestion: interfaceCopy.text("profile_wb.diag_tip_ok"))
    case "account":
      if binding?.validationState == "expired" || binding?.validationState == "invalid" {
        return AIProfileClientDiagnosis(
          severity: .warning,
          title: interfaceCopy.text("profile_wb.validate_failed_title"),
          targetDetail: targetDetail,
          issueDetail: binding?.validationDetail,
          suggestion: interfaceCopy.text("profile_wb.diag_tip_recheck"))
      }
      return AIProfileClientDiagnosis(
        severity: .ok,
        title: interfaceCopy.text("profile_wb.diag_ok_account"),
        targetDetail: targetDetail,
        issueDetail: binding?.validationDetail.isEmpty == false ? binding?.validationDetail : nil,
        suggestion: interfaceCopy.text("profile_wb.diag_tip_ok"))
    default:
      return AIProfileClientDiagnosis(
        severity: .neutral,
        title: interfaceCopy.text("profile_wb.diag_neutral_empty"),
        targetDetail: targetDetail,
        issueDetail: binding?.reason,
        suggestion: interfaceCopy.text("profile_wb.diag_tip_switch"))
    }
  }

  func buildExternalDiffCard(_ binding: AIBinding, client: AIClient) -> NSView {
    let icon = PaxIcon.view("exclamationmark.triangle.fill", size: 14, weight: .semibold)
    icon.contentTintColor = PaxTheme.Color.warning
    let title = PaxText.label(
      interfaceCopy.text("profile_wb.ext_diff_title", ["client": client.rawValue]),
      font: PaxTheme.Typography.label(size: 13, weight: .semibold), wrapping: false)
    title.textColor = PaxTheme.Color.warning
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let head = AIUsageLayout.stack([icon, title, spacer], vertical: false)
    head.spacing = 6

    var items: [NSView] = [head]
    let diffs = binding.externalDiff.isEmpty ? [binding.reason] : binding.externalDiff
    for line in diffs where !line.isEmpty {
      let lbl = PaxText.label("• \(line)", font: PaxTheme.Typography.caption(), wrapping: true)
      lbl.textColor = PaxTheme.Color.text
      items.append(lbl)
    }

    let keepBtn = actions.button(interfaceCopy.text("profile_wb.ext_diff_keep")) { [weak self] in
      guard let self else { return }
      self.presentWorkbenchModal(AIBindingController(store: self.store, client: client))
    }
    keepBtn.capsule = false
    let restoreBtn = actions.button(
      interfaceCopy.text("profile_wb.ext_diff_restore_pax"), primary: true
    ) { [weak self] in
      guard let self else { return }
      self.presentWorkbenchModal(AIBindingController(store: self.store, client: client))
    }
    restoreBtn.capsule = false
    let ignoreBtn = actions.button(interfaceCopy.text("profile_wb.ext_diff_ignore")) {
      [weak self] in
      self?.refreshConfiguration()
    }
    ignoreBtn.compactStyle = .text
    let btnSpacer = NSView()
    btnSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let btnRow = AIUsageLayout.stack(
      [keepBtn, restoreBtn, ignoreBtn, btnSpacer], vertical: false)
    btnRow.spacing = PaxTheme.Spacing.tight
    items.append(btnRow)

    let stack = AIUsageLayout.stack(items)
    stack.spacing = 6
    let card = PaxCard(
      insets: NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14), style: .inset)
    card.contentView = stack
    card.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: 20).isActive = true
    return card
  }

  func buildLocalDetectionBanner(
    _ detection: LocalConfigDetection, client: AIClient
  ) -> NSView {
    let status = PaxInlineStatus()
    switch detection {
    case .matched(let profile):
      status.apply(
        .warning,
        text: interfaceCopy.text(
          "profile_wb.detected_match", ["client": client.rawValue, "name": profile.name]),
        action: interfaceCopy.text("profile_wb.bind_now"))
      status.onAction = { [weak self] in
        self?.switchProfileDirectly(profile, to: client)
      }
    case .unimported(let endpoint):
      status.apply(
        .idle,
        text: interfaceCopy.text(
          "profile_wb.detected_import", ["client": client.rawValue, "url": endpoint]),
        action: interfaceCopy.text("profile_wb.import_now"))
      status.onAction = { [weak self] in
        guard let self else { return }
        self.presentWorkbenchModal(AIBindingController(store: self.store, client: client))
      }
    }
    return status
  }
}
