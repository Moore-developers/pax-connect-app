import AppKit
import PaxCore
import PaxUI
import UniformTypeIdentifiers

/// Bridges `NetworkDiagnosticStore` evidence to `PaxCore.DiagnosticShareCardSnapshot` and `PaxUI` rendering.
@MainActor
enum DiagnosticShareCardPresenter {
  static func snapshot(
    store: NetworkDiagnosticStore,
    fallbackProxyMode: String,
    options: DiagnosticShareCardOptions = .init(redaction: .standard, includeBill: nil),
    context: PresentationContext
  ) -> DiagnosticShareCardSnapshot? {
    let environment = store.currentEnvironment
    let envReport = environment?.report
    guard envReport != nil || store.report != nil else { return nil }

    let overview = EnvironmentDiagnosticPresentation.overview(envReport, context: context)
    let fallbackIP = store.report?.exit?.ip ?? ""
    let effectiveIP = overview.address.isEmpty ? fallbackIP : overview.address
    let intel = overview.intelligence ?? store.intelligenceReport
    let hasIPv6 = envReport.map { !$0.browser.ipv6.isEmpty || !$0.mac.ipv6.isEmpty }
    let sampledAt = envReport?.at ?? store.report?.at
    let isStale = (environment?.stale == true) || (envReport == nil && store.stale)

    let passport = NetworkDiagnosticPurityPresentation.model(
      ip: effectiveIP,
      report: intel,
      hasIPv6: hasIPv6,
      at: sampledAt,
      context: context)

    let splitVerdict = EnvironmentDiagnosticPresentation.splitExitVerdict(
      envReport,
      fallbackProxyMode: fallbackProxyMode,
      context: context)

    let envRows = EnvironmentDiagnosticPresentation.assessedRows(
      envReport,
      local: environment?.local,
      waiting: false,
      includePhysical: false,
      context: context)

    let freshRouteReport =
      (store.stale && envReport != nil && environment?.stale != true) ? nil : store.report
    let aiWaiting = environment?.busy == true && envReport?.browser.complete != true
    let aiTabs = EnvironmentAIReadinessPresentation.tabs(
      sample: envReport?.browser,
      macSample: envReport?.mac,
      keychain: nil,
      checkingKeychain: false,
      routeReport: freshRouteReport,
      waiting: aiWaiting,
      context: context)

    return DiagnosticShareCardBuilder.build(
      passport: passport,
      splitVerdict: splitVerdict,
      environmentRows: envRows,
      aiTabs: aiTabs,
      at: sampledAt,
      isStale: isStale,
      options: options,
      context: context)
  }

  static func uiModel(
    from snapshot: DiagnosticShareCardSnapshot,
    context: PresentationContext
  ) -> PaxDiagnosticShareCardModel {
    let metaParts = [
      snapshot.sourceCount > 0
        ? context.text(
          "diagnostic.passport.verified_sources", ["count": String(snapshot.sourceCount)])
        : "",
      snapshot.timestampText,
    ].filter { !$0.isEmpty }.joined(separator: " · ")

    let riskCaption =
      snapshot.score.map {
        context.text(
          "diagnostic.passport.risk_value",
          ["risk": String(100 - $0), "band": snapshot.riskLabel])
      } ?? snapshot.riskLabel

    let redactionBadge: String? =
      switch snapshot.redaction {
      case .standard: context.text("diagnostic.share.badge_standard")
      case .strict: context.text("diagnostic.share.badge_strict")
      case .fullIP: nil
      }

    return PaxDiagnosticShareCardModel(
      cardTitle: context.text("diagnostic.share.card_title"),
      metaText: metaParts,
      score: snapshot.score,
      tierLabel: snapshot.tierLabel,
      riskCaption: riskCaption,
      displayIP: snapshot.displayIP,
      redactionBadge: redactionBadge,
      locationASN: snapshot.locationASN,
      verdictLine: snapshot.verdictLine,
      facts: snapshot.facts4.map {
        .init(title: $0.title, value: $0.value, tone: mapTone($0.tone))
      },
      splitExit: .init(
        title: snapshot.splitExit.title,
        badge: snapshot.splitExit.badge,
        detail: snapshot.splitExit.detail,
        rows: snapshot.splitExit.rows.map {
          .init(name: $0.name, status: $0.status, tone: mapTone($0.tone))
        },
        tone: mapTone(snapshot.splitExit.tone)),
      leakGuard: .init(
        title: snapshot.leakGuard.title,
        badge: snapshot.leakGuard.badge,
        detail: snapshot.leakGuard.detail,
        rows: snapshot.leakGuard.rows.map {
          .init(name: $0.name, status: $0.status, tone: mapTone($0.tone))
        },
        tone: mapTone(snapshot.leakGuard.tone)),
      aiTitle: context.text("diagnostic.share.triplet.ai"),
      aiItems: snapshot.aiStatuses.map {
        .init(name: $0.name, badge: $0.badge, tone: mapTone($0.tone))
      },
      billTitle: context.text("diagnostic.share.bill_title"),
      billItems: snapshot.billItems.map {
        .init(
          title: $0.title,
          deltaText: $0.deltaText,
          capBadge: $0.capBadge,
          tone: mapTone($0.tone))
      },
      footerBrand: snapshot.footerBrand,
      footerCommand: snapshot.footerCommand,
      footerURL: snapshot.footerURL)
  }

  static func render(
    snapshot: DiagnosticShareCardSnapshot,
    appearance: PaxShareAppearance = .light,
    context: PresentationContext
  ) -> PaxShareRenderResult? {
    let view = PaxDiagnosticShareCardView(model: uiModel(from: snapshot, context: context))
    return PaxShareCanvas.render(cardView: view, appearance: appearance)
  }

  static func savePNG(
    rendered: PaxShareRenderResult,
    filename: String,
    window: NSWindow?,
    onSaved: @escaping () -> Void
  ) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.canCreateDirectories = true
    panel.nameFieldStringValue = filename
    let finish: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .OK, let url = panel.url else { return }
      do {
        try rendered.pngData.write(to: url, options: .atomic)
        onSaved()
      } catch {}
    }
    if let window {
      panel.beginSheetModal(for: window, completionHandler: finish)
    } else {
      finish(panel.runModal())
    }
  }

  private static func mapTone(_ tone: EnvironmentDiagnosticPresentation.Tone) -> PaxToneBadge.Tone {
    switch tone {
    case .matching: .success
    case .difference: .warning
    case .failure: .error
    case .information, .pending: .neutral
    }
  }
}

/// Streamlined share preview popover: fixed light appearance + standard IP masking + Copy / Save actions.
@MainActor
final class NetworkDiagnosticSharePopover: NSViewController {
  private let store: NetworkDiagnosticStore
  private let fallbackProxyMode: String
  private let context: PresentationContext
  private let onDidShare: (String) -> Void

  private var renderedSnapshot: DiagnosticShareCardSnapshot?
  private var renderedCard: PaxShareRenderResult?
  private let previewImageView = NSImageView()
  private var previewHeightConstraint: NSLayoutConstraint?

  init(
    store: NetworkDiagnosticStore,
    fallbackProxyMode: String,
    context: PresentationContext,
    onDidShare: @escaping (String) -> Void
  ) {
    self.store = store
    self.fallbackProxyMode = fallbackProxyMode
    self.context = context
    self.onDidShare = onDidShare
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    let root = NSView()
    root.translatesAutoresizingMaskIntoConstraints = false

    let title = PaxRouteText.label(
      context.text("diagnostic.share.popover_title"),
      font: PaxTheme.Typography.label(size: 13.5, weight: .semibold))

    previewImageView.imageScaling = .scaleProportionallyUpOrDown
    previewImageView.wantsLayer = true
    previewImageView.layer?.cornerRadius = 8
    previewImageView.layer?.masksToBounds = true
    previewImageView.layer?.borderWidth = 1
    previewImageView.layer?.borderColor = PaxTheme.DashboardColor.divider.cgColor
    previewImageView.translatesAutoresizingMaskIntoConstraints = false
    let previewHeight = previewImageView.heightAnchor.constraint(equalToConstant: 240)
    previewHeight.isActive = true
    previewHeightConstraint = previewHeight

    let saveBtn = PaxRouteButton(
      context.text("diagnostic.share.action_save"),
      style: .secondary, target: self, action: #selector(savePNG))
    let copyBtn = PaxRouteButton(
      context.text("diagnostic.share.action_copy_image"),
      style: .primary, target: self, action: #selector(copyImage))
    let actionRow = NSStackView(views: [NSView(), saveBtn, copyBtn])
    actionRow.orientation = .horizontal
    actionRow.alignment = .centerY
    actionRow.spacing = PaxTheme.Spacing.tight

    let stack = NSStackView(views: [title, previewImageView, actionRow])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    for item in stack.arrangedSubviews {
      item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    stack.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(stack)

    NSLayoutConstraint.activate([
      root.widthAnchor.constraint(equalToConstant: 468),
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
    ])

    self.view = root
    renderPreview()
  }

  private func renderPreview() {
    guard
      let snap = DiagnosticShareCardPresenter.snapshot(
        store: store,
        fallbackProxyMode: fallbackProxyMode,
        options: .init(redaction: .standard, includeBill: nil),
        context: context),
      let rendered = DiagnosticShareCardPresenter.render(
        snapshot: snap, appearance: .light, context: context)
    else { return }
    renderedSnapshot = snap
    renderedCard = rendered
    previewImageView.image = rendered.image
    let ratio = rendered.logicalSize.height / max(1, rendered.logicalSize.width)
    previewHeightConstraint?.constant = min(320, max(200, (436 * ratio).rounded()))
  }

  @objc private func copyImage() {
    guard let rendered = renderedCard else { return }
    if PaxShareCanvas.copyImageToPasteboard(rendered) {
      onDidShare(context.text("diagnostic.share.copied"))
      dismiss(nil)
    }
  }

  @objc private func savePNG() {
    guard let rendered = renderedCard, let snap = renderedSnapshot else { return }
    DiagnosticShareCardPresenter.savePNG(
      rendered: rendered,
      filename: snap.suggestedFilename,
      window: view.window
    ) { [weak self] in
      guard let self else { return }
      self.onDidShare(self.context.text("diagnostic.share.saved_png"))
      self.dismiss(nil)
    }
  }
}

/// One-time non-intrusive GitHub Star hint bar shown once after the user's first share copy.
@MainActor
final class DiagnosticShareStarHintBar: NSView {
  private let onOpenGitHub: () -> Void
  private let onDismiss: () -> Void

  init(
    context: PresentationContext,
    onOpenGitHub: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.onOpenGitHub = onOpenGitHub
    self.onDismiss = onDismiss
    super.init(frame: .zero)

    let star = NSImageView()
    if let img = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil) {
      let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
      star.image = img.withSymbolConfiguration(cfg)
      star.contentTintColor = PaxTheme.Color.amberLabel
    }
    star.setContentHuggingPriority(.required, for: .horizontal)

    let text = PaxRouteText.label(
      context.text("diagnostic.share.star_hint"),
      font: PaxTheme.Typography.caption(), secondary: false, wrapping: true)
    text.maximumNumberOfLines = 2
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let openBtn = PaxRouteButton(
      context.text("diagnostic.share.star_cta"),
      style: .quiet, target: self, action: #selector(openTapped))
    openBtn.controlSize = .small
    openBtn.setContentHuggingPriority(.required, for: .horizontal)

    let closeBtn = PaxRouteButton(
      "", symbol: "xmark", style: .quiet, target: self, action: #selector(dismissTapped))
    closeBtn.imagePosition = .imageOnly
    closeBtn.controlSize = .small
    closeBtn.setAccessibilityLabel(context.text("common.close"))
    closeBtn.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [star, text, NSView(), openBtn, closeBtn])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = PaxTheme.Spacing.tight

    let card = PaxCard(
      insets: NSEdgeInsets(top: 7, left: 11, bottom: 7, right: 9),
      style: .inset)
    card.contentView = row
    card.heightAnchor.constraint(equalTo: row.heightAnchor, constant: 14).isActive = true
    card.translatesAutoresizingMaskIntoConstraints = false
    addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: leadingAnchor),
      card.trailingAnchor.constraint(equalTo: trailingAnchor),
      card.topAnchor.constraint(equalTo: topAnchor),
      card.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    setAccessibilityIdentifier("diagnostic-share-star-hint")
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  @objc private func openTapped() { onOpenGitHub() }
  @objc private func dismissTapped() { onDismiss() }
}
