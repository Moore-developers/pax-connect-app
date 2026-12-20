import AppKit
import Observation
import PaxCore
import PaxUI

/// One feedback surface for both proxy switches, with actions owned by each problem.
@MainActor
final class ProxyStatusAccessory: NSView {
  private let interfaceCopy: InterfaceCopyBindings
  private var context: PresentationContext { interfaceCopy.context }
  private let connection: ConnectionStore?
  private weak var presenter: NSViewController?
  private let mode: NSView
  private let status = PaxInlineStatus()
  private let popover = PaxPopover()
  private var primary: ConnectionFeedback?
  private var previousStatus: ProtectionStatus?
  private var successVisible = false
  private var successTask: Task<Void, Never>?
  private var initialLaunchGraceElapsed = false
  private var initialLaunchGraceTask: Task<Void, Never>?
  init(mode: NSView, connection: ConnectionStore?, presenter: NSViewController) {
    interfaceCopy =
      (presenter as? any InterfaceLanguageConsumer)?.interfaceCopy ?? InterfaceCopyBindings()
    self.mode = mode
    self.connection = connection
    self.presenter = presenter
    super.init(frame: .zero)
    addSubview(status)
    addSubview(mode)
    status.isHidden = connection == nil
    status.onAction = { [weak self] in self?.performStatusAction() }
    status.onMore = { [weak self] in self?.showProblems() }
    status.onDismiss = { [weak self] in
      guard let self else { return }
      connection?.dismissAllFeedback()
      popover.close()
    }
    observe()
    interfaceCopy.bind(self) { view, _ in view.renderPresentation() }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var intrinsicContentSize: NSSize {
    let size = mode.intrinsicContentSize
    return NSSize(
      width: size.width
        + (connection == nil ? 0 : status.intrinsicContentSize.width + PaxTheme.Spacing.tight),
      height: max(size.height, status.intrinsicContentSize.height))
  }
  override func layout() {
    super.layout()
    let size = mode.intrinsicContentSize
    mode.frame = NSRect(
      x: max(0, bounds.width - size.width), y: (bounds.height - size.height) / 2,
      width: size.width, height: size.height)
    status.frame = NSRect(
      x: 0, y: 0, width: max(0, mode.frame.minX - PaxTheme.Spacing.tight), height: bounds.height)
  }
  private func observe() {
    guard connection != nil else { return }
    withObservationTracking {
      renderPresentation()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observe() }
    }
  }
  private func renderPresentation() {
    guard let connection else { return }
    if previousStatus != connection.status {
      successTask?.cancel()
      successVisible = previousStatus != nil && connection.status == .protected
      previousStatus = connection.status
      if successVisible {
        successTask = Task { @MainActor [weak self] in
          do { try await Task.sleep(for: .seconds(PaxTheme.InlineStatus.successDuration)) } catch {
            return
          }
          self?.successVisible = false
          self?.observe()
        }
      }
    }
    let routes = connection.routesStore
    let busy =
      connection.requesting || (connection.proxyEnabled && connection.pendingOperationID != nil)
      || connection.proxyStarting || connection.connectionTransitioning
      || routes?.selecting == true
    let issues = connection.feedback(context: context)
    primary = busy ? nil : issues.first
    if connection.connection == .connected || !connection.initialBackendLaunchInProgress {
      initialLaunchGraceTask?.cancel()
      initialLaunchGraceTask = nil
      initialLaunchGraceElapsed = false
    }
    if connection.engineUpgrading {
      primary = nil
      status.setVisible(true)
      applyStatus(
        .working,
        text: context.text("network_controls.enabling_service"),
        action: nil,
        additionalCount: 0, detail: nil)
    } else if connection.connection != .connected {
      if connection.initialBackendLaunchInProgress {
        if !initialLaunchGraceElapsed {
          if initialLaunchGraceTask == nil {
            initialLaunchGraceTask = Task { @MainActor [weak self] in
              do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
              guard let self else { return }
              self.initialLaunchGraceElapsed = true
              self.initialLaunchGraceTask = nil
              self.observe()
            }
          }
          status.setVisible(false)
          needsLayout = true
          return
        }
        primary = nil
        status.setVisible(true)
        applyStatus(
          .working,
          text: context.text("app.backend_starting"),
          action: nil,
          additionalCount: 0, detail: nil)
      } else {
        primary = issues.first { $0.id == "connection" }
        status.setVisible(true)
        let working =
          connection.backendRecoveryInProgress
          || [.connecting, .retrying].contains(connection.connection)
        applyStatus(
          working ? .working : .failure,
          text: working
            ? context.text("network_controls.ee7a2a5cb4")
            : context.text("network_controls.d2d1752a0b"),
          action: connection.canRecoverBackend ? context.text("network_controls.2f13cbac4d") : nil,
          additionalCount: issues.count, detail: primary?.detail)
      }
    } else if busy {
      status.setVisible(true)
      applyStatus(
        .working,
        text: connection.proxyProgressText(context: context),
        action: connection.proxyStarting || connection.connectionTransitioning
          ? context.text("network_controls.2cd0f3be87") : nil,
        additionalCount: issues.count)
    } else if let primary {
      status.setVisible(true)
      applyStatus(
        primary.action == .authorize || primary.id == "degraded" ? .warning : .failure,
        text: primary.title,
        action: context.text(
          "network_controls.c149957073", ["arg0": String(describing: issues.count)]),
        dismissible: true, detail: primary.detail)
    } else if connection.proxyEnabled && connection.currentPathSupported
      && !connection.currentPathSummary(context: context).isEmpty
    {
      status.setVisible(true)
      let pathState = connection.currentPathCheck.state
      let pathCause = connection.currentPathCheck.cause
      let isOffline =
        (pathState == "waiting_network" && pathCause != "captive_portal")
        || (pathState == "inconclusive"
          && ["physical_network_wait", "wifi_disconnected"].contains(pathCause))
      let inlineState: PaxInlineStatus.State =
        switch connection.currentPathBadgeState {
        case .warning: .warning
        case .working: .working
        case .success: .success
        case .idle: .idle
        }
      applyStatus(
        inlineState,
        text: connection.currentPathSummary(context: context),
        action: (!isOffline && connection.canCheckCurrentPath)
          ? context.text("network_controls.73224d5fe5") : nil,
        detail: connection.currentPathVerificationTime(context: context)
      )
    } else if successVisible {
      status.setVisible(true)
      applyStatus(.success, text: context.text("network_controls.5be0323e8a"))
    } else {
      status.setVisible(false)
    }
    if primary != nil || popover.isShown {
      // Pre-warm content as soon as the status pill appears (with O(1) fingerprint diff),
      // so the click frame executes popover.show(...) with zero view/layout work at 120fps.
      updateProblems()
    }
  }
  private func applyStatus(
    _ state: PaxInlineStatus.State, text: String, action: String? = nil,
    additionalCount: Int = 0, dismissible: Bool = false, detail: String? = nil
  ) {
    status.apply(
      state, text: text, action: action, additionalCount: additionalCount,
      dismissible: dismissible, detail: detail,
      moreTitle: context.text("status.more", ["count": String(additionalCount)]),
      dismissTitle: context.text("status.dismiss"), dismissHelp: context.text("status.dismiss_help")
    )
  }
  private func performStatusAction() {
    guard let connection, let presenter else { return }
    if connection.engineUpgrading { return }
    if connection.connection != .connected {
      connection.recoverBackend()
      return
    }
    if primary != nil {
      showProblems()
      return
    }
    if connection.canCheckCurrentPath {
      Task { await connection.recheckCurrentPath() }
      return
    }
    if connection.proxyStarting || connection.connectionTransitioning {
      ProxyTransitionPresenter.request(from: presenter, connection: connection, enabled: false)
    }
  }
  private func perform(_ issue: ConnectionFeedback) {
    guard let connection, let presenter, connection.feedback(context: context).contains(issue)
    else { return }
    switch issue.action {
    case .recoverBackend:
      popover.close()
      connection.recoverBackend()
    case .authorize:
      popover.close()
      ProxyTransitionPresenter.request(from: presenter, connection: connection, enabled: true)
    case .recheckCurrentPath:
      popover.close()
      Task { await connection.recheckCurrentPath() }
    case .retryConnection:
      popover.close()
      if connection.proxyEnabled, connection.canReconnect {
        Task { await connection.reconnectProxy() }
      } else if !connection.proxyEnabled {
        ProxyTransitionPresenter.request(from: presenter, connection: connection, enabled: true)
      }
    case .retrySelection(let id):
      popover.close()
      Task { await connection.selectRoute(id) }
    case .conflict:
      popover.close()
      if let error = issue.id == "selection"
        ? connection.routesStore?.selectionError : connection.operationError
      {
        ProxyTransitionPresenter.presentConflict(
          from: presenter, connection: connection, error: error)
      }
    case .service, .details: showProblems()
    }
  }
  private func showProblems() {
    updateProblems()
    popover.show(relativeTo: status.bounds, of: status, preferredEdge: .minY)
  }

  private struct ProblemsFingerprint: Hashable {
    let issues: [ConnectionFeedback]
    let canReconnect: Bool
    let locale: String
  }

  private static let headerSymbolConfig = NSImage.SymbolConfiguration(
    pointSize: 13, weight: .semibold)

  private func updateProblems() {
    guard let connection else { return }
    let issues = connection.feedback(context: context)
    guard !issues.isEmpty else {
      popover.close()
      popover.invalidate()
      return
    }
    let canReconnect = connection.canReconnect
    let fingerprint = ProblemsFingerprint(
      issues: issues,
      canReconnect: canReconnect,
      locale: context.language.rawValue)

    let popoverWidth: CGFloat = 296
    let horizontalInset: CGFloat = PaxTheme.Spacing.regular
    let contentWidth = popoverWidth - horizontalInset * 2

    popover.prepare(
      fingerprint: fingerprint,
      width: popoverWidth,
      maxHeight: PaxTheme.InlineStatus.detailsMaximumHeight
    ) { [weak self] in
      guard let self else { return NSView() }
      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = PaxTheme.Spacing.medium
      root.edgeInsets = NSEdgeInsets(
        top: 14, left: horizontalInset, bottom: 12, right: horizontalInset)

      let singleIssue = issues.count == 1 ? issues[0] : nil
      for (index, issue) in issues.enumerated() {
        if index > 0 {
          root.addArrangedSubview(self.makePopoverSeparator(width: contentWidth))
        }
        let block = NSStackView()
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = PaxTheme.Spacing.xs

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        let isWarning = issue.action == .authorize || issue.id == "degraded"
        let symbolName = isWarning ? "exclamationmark.triangle.fill" : "xmark.circle.fill"
        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
          .withSymbolConfiguration(Self.headerSymbolConfig)
        {
          let icon = NSImageView(image: symbol)
          icon.contentTintColor = isWarning ? .systemOrange : .systemRed
          header.addArrangedSubview(icon)
        }
        let title = NSTextField(wrappingLabelWithString: issue.title)
        title.font = PaxTheme.Typography.label(size: 13, weight: .semibold)
        title.textColor = .labelColor
        header.addArrangedSubview(title)
        block.addArrangedSubview(header)

        let detail = NSTextField(wrappingLabelWithString: issue.detail)
        detail.font = PaxTheme.Typography.caption()
        detail.textColor = PaxTheme.Color.textSecondary
        detail.preferredMaxLayoutWidth = contentWidth
        block.addArrangedSubview(detail)

        if singleIssue == nil && issue.action != .details && issue.action != .service {
          let row = NSStackView()
          row.orientation = .horizontal
          row.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 0, right: 0)
          row.addArrangedSubview(
            FeedbackActionButton(title: issue.actionTitle(context: self.context), prominent: false) {
              [weak self] in self?.perform(issue)
            })
          block.addArrangedSubview(row)
        }
        root.addArrangedSubview(block)
      }

      var primaryButton: NSView?
      if let issue = singleIssue, issue.action != .details && issue.action != .service {
        primaryButton = FeedbackActionButton(
          title: issue.actionTitle(context: self.context), prominent: true
        ) { [weak self] in self?.perform(issue) }
      }
      if primaryButton == nil, canReconnect {
        let reconnect = FeedbackActionButton(
          title: self.context.text("network_controls.08a29d58a2"), prominent: true
        ) { [weak self] in
          self?.popover.close()
          Task { await connection.reconnectProxy() }
        }
        reconnect.setAccessibilityIdentifier("proxy-reconnect")
        primaryButton = reconnect
      }

      if let primaryButton {
        root.addArrangedSubview(self.makePopoverSeparator(width: contentWidth))
        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = PaxTheme.Spacing.tight
        footer.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(primaryButton)
        root.addArrangedSubview(footer)
      }
      return root
    }
  }

  private func makePopoverSeparator(width: CGFloat) -> NSBox {
    let box = NSBox()
    box.boxType = .separator
    box.widthAnchor.constraint(equalToConstant: width).isActive = true
    return box
  }
}

@MainActor
private final class FeedbackActionButton: NSButton {
  private let invoke: () -> Void
  init(title: String, prominent: Bool, invoke: @escaping () -> Void) {
    self.invoke = invoke
    super.init(frame: .zero)
    self.title = title
    controlSize = .small
    if prominent {
      bezelStyle = .push
      isBordered = true
      bezelColor = .controlAccentColor
      keyEquivalent = "\r"
      font = PaxTheme.Typography.label(size: 12, weight: .medium)
    } else {
      isBordered = false
      contentTintColor = PaxTheme.Color.textSecondary
      font = PaxTheme.Typography.caption()
    }
    target = self
    action = #selector(performAction)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  @objc private func performAction() { invoke() }
}
