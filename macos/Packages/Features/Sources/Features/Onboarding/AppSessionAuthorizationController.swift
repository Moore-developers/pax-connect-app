import AppKit
import Observation
import PaxCore
import PaxUI

/// Explicit local sudo authorization. No password is retained in a Store or preferences.
@MainActor
public final class AppSessionAuthorizationController: NSViewController {
  private let store: AppSessionStore
  private let context: PresentationContext
  private let onReady: () -> Void
  private let onCancel: () -> Void
  private let password = NSSecureTextField()
  private let message = NSTextField(wrappingLabelWithString: "")
  private let detailLabel = NSTextField(wrappingLabelWithString: "")
  private let copyDiagnostics = NSButton(title: "", target: nil, action: nil)
  private let submit = NSButton(title: "", target: nil, action: nil)
  private let cancel = NSButton(title: "", target: nil, action: nil)
  private var copiedFeedbackTask: Task<Void, Never>?
  public init(
    store: AppSessionStore, context: PresentationContext,
    onReady: @escaping () -> Void, onCancel: @escaping () -> Void
  ) {
    self.store = store
    self.context = context
    self.onReady = onReady
    self.onCancel = onCancel
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override func loadView() {
    let title = NSTextField(labelWithString: context.text("app_session.title"))
    title.font = PaxTheme.Typography.section
    let detailKey =
      store.isPersistentInstall ? "app_session.detail.persistent" : "app_session.detail.isolated"
    let explanation = NSTextField(wrappingLabelWithString: context.text(detailKey))
    explanation.font = PaxTheme.Typography.caption()
    explanation.textColor = PaxTheme.Color.textSecondary
    password.placeholderString = context.text("app_session.password")
    password.setAccessibilityLabel(context.text("app_session.password"))
    password.setAccessibilityIdentifier("session-password")
    password.target = self
    password.action = #selector(authorize)
    detailLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    detailLabel.textColor = PaxTheme.Color.textSecondary
    detailLabel.maximumNumberOfLines = 3
    detailLabel.lineBreakMode = .byTruncatingTail
    detailLabel.isHidden = true
    copyDiagnostics.title = context.text("app_session.copy_diagnostics")
    copyDiagnostics.target = self
    copyDiagnostics.action = #selector(copyDiagnosticDetails)
    copyDiagnostics.bezelStyle = .rounded
    copyDiagnostics.isHidden = true
    submit.target = self
    submit.action = #selector(authorize)
    submit.bezelStyle = .rounded
    submit.keyEquivalent = "\r"
    cancel.target = self
    cancel.title = context.text("common.cancel")
    cancel.action = #selector(cancelAuthorization)
    cancel.bezelStyle = .rounded
    let actions = NSStackView(views: [cancel, submit, copyDiagnostics])
    let stack = NSStackView(views: [title, explanation, password, message, detailLabel, actions])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = PaxTheme.Spacing.regular
    stack.edgeInsets = NSEdgeInsets(
      top: PaxTheme.Spacing.roomy, left: PaxTheme.Spacing.roomy,
      bottom: PaxTheme.Spacing.roomy, right: PaxTheme.Spacing.roomy)
    stack.widthAnchor.constraint(equalToConstant: PaxTheme.Layout.sheet.width / 2).isActive = true
    for label in [explanation, message, detailLabel] {
      label.widthAnchor.constraint(
        equalTo: stack.widthAnchor, constant: -2 * PaxTheme.Spacing.roomy
      ).isActive = true
    }
    password.widthAnchor.constraint(equalToConstant: PaxTheme.Layout.searchWidth).isActive = true
    view = stack
  }
  public override func viewDidAppear() {
    super.viewDidAppear()
    if !password.isHidden {
      view.window?.makeFirstResponder(password)
    }
  }
  public override func viewDidLoad() {
    super.viewDidLoad()
    observe()
  }
  private func observe() {
    withObservationTracking {
      let starting = store.state == .starting
      let blocksPassword = store.failure?.blocksPasswordInput == true
      message.stringValue =
        starting
        ? context.text("app_session.starting") : store.failure?.message(context: context) ?? ""
      message.font = PaxTheme.Typography.caption()
      message.textColor = starting ? PaxTheme.Color.textSecondary : PaxTheme.Color.error
      let diag = starting ? nil : store.diagnosticDetail
      detailLabel.stringValue = diag ?? ""
      detailLabel.isHidden = diag == nil || diag?.isEmpty == true
      copyDiagnostics.isHidden = detailLabel.isHidden
      submit.isEnabled = !starting
      cancel.isEnabled = !starting
      password.isEnabled = !starting
      // Keep the password field visible for all retryable failures so the user can retry in one step.
      password.isHidden = blocksPassword
      submit.title = context.text(
        store.state == .needsPassword ? "app_session.submit" : "app_session.retry")
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observe() }
    }
  }
  @objc private func authorize() {
    guard submit.isEnabled else { return }
    let needsPassword = store.state == .needsPassword
    let entered = password.stringValue
    guard !needsPassword || !entered.isEmpty else { return }
    let value: String? = entered.isEmpty ? nil : entered
    password.stringValue = ""
    Task { [weak self, store] in
      await store.start(password: value)
      if store.state == .running {
        self?.onReady()
      } else if let self, !self.password.isHidden {
        self.view.window?.makeFirstResponder(self.password)
      }
    }
  }
  @objc private func copyDiagnosticDetails() {
    guard let diag = store.diagnosticDetail, !diag.isEmpty else { return }
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(diag, forType: .string)
    copyDiagnostics.title = context.text("app_session.copied_diagnostics")
    copiedFeedbackTask?.cancel()
    copiedFeedbackTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(2))
      guard let self, !Task.isCancelled else { return }
      self.copyDiagnostics.title = self.context.text("app_session.copy_diagnostics")
    }
  }
  public override func cancelOperation(_ sender: Any?) { cancelAuthorization() }
  @objc private func cancelAuthorization() {
    guard cancel.isEnabled else { return }
    copiedFeedbackTask?.cancel()
    password.stringValue = ""
    onCancel()
    dismiss(self)
  }
}
