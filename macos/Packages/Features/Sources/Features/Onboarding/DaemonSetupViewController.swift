import AppKit
import Observation
import PaxCore
import PaxUI

/// 最小后台服务引导；不触及 ServiceManagement。
@MainActor
public final class DaemonSetupViewController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  private let store: DaemonSetupStore
  private let onEnable: @MainActor () -> Void
  private let onCancel: (@MainActor () -> Void)?
  private let onCheck: @MainActor () -> Void
  private let label = NSTextField(wrappingLabelWithString: "")
  private let enable = NSButton(title: "", target: nil, action: nil)

  public init(
    store: DaemonSetupStore, onEnable: @escaping @MainActor () -> Void,
    onCheck: @escaping @MainActor () -> Void, onCancel: (@MainActor () -> Void)? = nil
  ) {
    self.store = store
    self.onEnable = onEnable
    self.onCheck = onCheck
    self.onCancel = onCancel
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }

  public override func loadView() {
    view = NSView(
      frame: NSRect(
        x: 0, y: 0, width: PaxTheme.InlineStatus.detailsWidth,
        height: PaxTheme.InlineStatus.detailsMaximumHeight))
    let title = interfaceCopy.label("daemon_setup.title", font: PaxTheme.Typography.metric(size: 24))
    label.setAccessibilityIdentifier("daemon-setup-state")
    enable.title = interfaceCopy.text("daemon_setup.enable")
    enable.target = self
    enable.action = #selector(enableService)
    let explanation = NSTextField(wrappingLabelWithString: "")
    interfaceCopy.bind(explanation, key: "daemon_setup.explanation") { $0.stringValue = $1 }
    var contents: [NSView] = [title, explanation, label, enable]
    if onCancel != nil {
      let cancel = NSButton(title: "", target: self, action: #selector(cancelSetup))
      interfaceCopy.bind(cancel, key: "common.cancel") { $0.title = $1 }
      contents.append(cancel)
    }
    interfaceCopy.onChange = { [weak self] in self?.renderEnableTitle() }
    let stack = NSStackView(views: contents)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = PaxTheme.Spacing.roomy
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PaxTheme.Spacing.roomy),
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: PaxTheme.Spacing.roomy),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: view.trailingAnchor, constant: -PaxTheme.Spacing.roomy),
    ])
  }
  public override func viewDidLoad() {
    super.viewDidLoad()
    observe()
  }
  private func renderEnableTitle() {
    switch store.state {
    case .requiresApproval: enable.title = interfaceCopy.text("daemon_setup.open_settings")
    case .enabled: enable.title = interfaceCopy.text("daemon_setup.recheck")
    default: enable.title = interfaceCopy.text("daemon_setup.authorize_connect")
    }
    if store.error == .serviceIdentityUnknown {
      enable.title = interfaceCopy.text("daemon_setup.reregister")
    }
    if store.error == .updateFailed {
      enable.title = interfaceCopy.text("daemon_setup.retry_update")
    }
  }
  private func observe() {
    withObservationTracking {
      label.stringValue = store.message
      renderEnableTitle()
      enable.isEnabled = !store.busy
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observe() }
    }
  }
  public override func cancelOperation(_ sender: Any?) { cancelSetup() }
  @objc private func cancelSetup() {
    onCancel?()
    dismiss(self)
  }
  @objc private func enableService() {
    if store.error == .serviceIdentityUnknown || store.error == .updateFailed {
      onEnable()
      return
    }
    switch store.state {
    case .requiresApproval: store.openSettings()
    case .enabled: onCheck()
    default: onEnable()
    }
  }
}
