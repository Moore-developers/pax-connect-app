import AppKit
import PaxCore
import PaxUI

/// Snapshot of system `/Library/LaunchDaemons` `pax-engine` installation state.
public struct EngineServiceStatus: Equatable, Sendable {
  public let installed: Bool
  public let current: Bool
  public let socketAvailable: Bool
  public let plistPath: String
  public let upgradeKind: EngineUpgradeKind

  public init(
    installed: Bool, current: Bool, socketAvailable: Bool, plistPath: String,
    upgradeKind: EngineUpgradeKind? = nil
  ) {
    self.installed = installed
    self.current = current
    self.socketAvailable = socketAvailable
    self.plistPath = plistPath
    self.upgradeKind = upgradeKind ?? (current ? .upToDate : .requiredUpgrade)
  }
}

/// Host-supplied callbacks for inspecting, installing/upgrading, and uninstalling `pax-engine`.
public struct EngineServiceActions: Sendable {
  public let status: @MainActor @Sendable () -> EngineServiceStatus
  public let installOrUpgrade: @MainActor @Sendable (_ password: String?) async throws -> Void
  public let uninstall: @MainActor @Sendable (_ password: String?) async throws -> Void

  public init(
    status: @escaping @MainActor @Sendable () -> EngineServiceStatus,
    installOrUpgrade: @escaping @MainActor @Sendable (_ password: String?) async throws -> Void,
    uninstall: @escaping @MainActor @Sendable (_ password: String?) async throws -> Void
  ) {
    self.status = status
    self.installOrUpgrade = installOrUpgrade
    self.uninstall = uninstall
  }
}

/// Native Settings section for managing the zero-cert `/Library/LaunchDaemons` `pax-engine` service.
@MainActor
final class EngineServiceSettingsController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  private let actions: EngineServiceActions
  private var group: PaxPreferenceGroup?
  private var serviceRow: PaxPreferenceRow?
  private var feedback = ""
  private var busy = false
  private var currentStatus: EngineServiceStatus

  private enum Operation {
    case install
    case upgrade
    case uninstall
  }

  private lazy var actionButton: PaxRouteButton = {
    let button = PaxRouteButton("", style: .secondary, target: self, action: #selector(handlePrimaryAction))
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    return button
  }()
  private lazy var secondaryButton: PaxRouteButton = {
    let button = PaxRouteButton("", style: .secondary, target: self, action: #selector(handleSecondaryAction))
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    return button
  }()
  private lazy var buttonStack: NSStackView = {
    let stack = NSStackView(views: [secondaryButton, actionButton])
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = PaxTheme.Spacing.tight
    stack.detachesHiddenViews = true
    stack.setHuggingPriority(.required, for: .horizontal)
    stack.setContentHuggingPriority(.required, for: .horizontal)
    stack.setContentCompressionResistancePriority(.required, for: .horizontal)
    return stack
  }()

  init(actions: EngineServiceActions) {
    self.actions = actions
    self.currentStatus = actions.status()
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    actionButton.setAccessibilityIdentifier("settings-engine-service-action")
    secondaryButton.setAccessibilityIdentifier("settings-engine-service-secondary")
    let row = PaxPreferenceRow(title: "", detail: "", control: buttonStack, style: .compact)
    serviceRow = row
    let group = PaxPreferenceGroup(
      title: "", symbol: "gearshape.2", rows: [row], style: .compact)
    self.group = group
    view = group
    interfaceCopy.onChange = { [weak self] in self?.render() }
    render()
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    refreshStatus()
  }

  func refreshStatus() {
    currentStatus = actions.status()
    render()
  }

  private var isEnglish: Bool {
    interfaceCopy.context.language == .english
  }

  private func render() {
    let en = isEnglish
    group?.apply(title: en ? "Background Engine Service" : "后台引擎服务")
    let title = en ? "System Background Engine" : "系统后台引擎"
    let detail: String
    let buttonTitle: String
    let primaryStyle: PaxRouteButton.Style
    let showSecondaryUninstall: Bool
    if currentStatus.installed {
      if currentStatus.current && currentStatus.socketAvailable {
        detail =
          en
          ? "Ready · On-demand wake, releases UI memory on window close"
          : "已安装并就绪 · 按需唤醒，关窗释放主界面内存"
        buttonTitle = en ? "Uninstall Service" : "卸载后台服务"
        primaryStyle = .secondary
        showSecondaryUninstall = false
      } else if currentStatus.upgradeKind == .compatibleUpdate {
        detail =
          en
          ? "Engine update available (current version still works) · Update in place"
          : "有可用引擎更新（当前版本可继续使用）· 点「更新服务」原地升级"
        buttonTitle = en ? "Update Service" : "更新服务"
        primaryStyle = .primary
        showSecondaryUninstall = true
      } else if currentStatus.upgradeKind == .requiredUpgrade {
        detail =
          en
          ? "Incompatible with current app · Update in place with one prompt"
          : "版本与当前应用不兼容 · 点「更新服务」一次授权原地升级"
        buttonTitle = en ? "Update Service" : "更新服务"
        primaryStyle = .primary
        showSecondaryUninstall = true
      } else {
        detail =
          en
          ? "Registered · Wakes on demand"
          : "已注册 · 按需唤醒"
        buttonTitle = en ? "Uninstall Service" : "卸载后台服务"
        primaryStyle = .secondary
        showSecondaryUninstall = false
      }
    } else {
      detail =
        en
        ? "Not installed · Install once to avoid repeated prompts"
        : "未安装 · 安装一次后免重复输入密码"
      buttonTitle = en ? "Install Service" : "安装后台服务"
      primaryStyle = .primary
      showSecondaryUninstall = false
    }
    serviceRow?.apply(title: title, detail: detail)
    serviceRow?.apply(feedback: feedback)
    actionButton.style = primaryStyle
    actionButton.title = buttonTitle
    actionButton.isEnabled = !busy
    secondaryButton.title = en ? "Uninstall" : "卸载"
    secondaryButton.isHidden = !showSecondaryUninstall
    secondaryButton.isEnabled = !busy
  }

  @objc private func handlePrimaryAction() {
    guard !busy else { return }
    if currentStatus.installed && currentStatus.current {
      confirmWithPassword(operation: .uninstall)
    } else if currentStatus.installed {
      confirmWithPassword(operation: .upgrade)
    } else {
      confirmWithPassword(operation: .install)
    }
  }

  @objc private func handleSecondaryAction() {
    guard !busy, currentStatus.installed else { return }
    confirmWithPassword(operation: .uninstall)
  }

  private func confirmWithPassword(operation: Operation) {
    guard let window = view.window else { return }
    let en = isEnglish
    let alert = NSAlert()
    let isUninstall = operation == .uninstall
    alert.alertStyle = isUninstall ? .warning : .informational
    switch operation {
    case .uninstall:
      alert.messageText = en ? "Uninstall Background Engine Service?" : "卸载后台引擎服务？"
      alert.informativeText =
        en
        ? "This stops pax-engine, restores system network settings, and removes /Library/LaunchDaemons/dev.moore.pax-engine.plist. Enter administrator password to confirm."
        : "将停止后台引擎、恢复系统网络，并移除 /Library/LaunchDaemons/dev.moore.pax-engine.plist 与特权核心文件。请输入管理员密码确认。"
      alert.addButton(withTitle: en ? "Uninstall" : "卸载")
    case .upgrade:
      alert.messageText = en ? "Update Background Engine Service" : "更新后台引擎服务"
      alert.informativeText =
        en
        ? "Replaces /Library/PrivilegedHelperTools/dev.moore.pax-engine in place and reloads the LaunchDaemon to match the current app."
        : "原地更新 /Library/PrivilegedHelperTools/dev.moore.pax-engine 并重载系统服务，与当前应用版本保持一致。"
      alert.addButton(withTitle: en ? "Update" : "更新")
    case .install:
      alert.messageText = en ? "Install Background Engine Service" : "安装后台引擎服务"
      alert.informativeText =
        en
        ? "Installs pax-engine to /Library/PrivilegedHelperTools with launchd Socket Activation so closing the window leaves zero UI memory and avoids repeated prompts."
        : "将引擎安装至 /Library/PrivilegedHelperTools 并注册 launchd 按需唤醒，关闭窗口后主界面零常驻且无需重复输入密码。"
      alert.addButton(withTitle: en ? "Install" : "安装")
    }
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.placeholderString = en ? "Administrator password" : "管理员密码"
    alert.accessoryView = field
    alert.addButton(withTitle: en ? "Cancel" : "取消")

    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn, let self else { return }
      let pwd = field.stringValue
      field.stringValue = ""
      guard !pwd.isEmpty else {
        self.feedback = en ? "Password is required." : "请输入管理员密码。"
        self.render()
        return
      }
      self.runOperation(operation, password: pwd)
    }
    window.makeFirstResponder(field)
  }

  private func runOperation(_ operation: Operation, password: String) {
    let en = isEnglish
    busy = true
    switch operation {
    case .uninstall:
      feedback = en ? "Uninstalling service…" : "正在卸载后台引擎服务…"
    case .upgrade:
      feedback = en ? "Updating service…" : "正在更新后台引擎服务…"
    case .install:
      feedback = en ? "Installing service…" : "正在安装后台引擎服务…"
    }
    render()

    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        switch operation {
        case .uninstall:
          try await self.actions.uninstall(password)
          self.feedback = en ? "Background service uninstalled." : "后台引擎服务已卸载。"
        case .upgrade:
          try await self.actions.installOrUpgrade(password)
          self.feedback = en ? "Background service updated." : "后台引擎服务已更新并就绪。"
        case .install:
          try await self.actions.installOrUpgrade(password)
          self.feedback = en ? "Background service installed." : "后台引擎服务已安装并就绪。"
        }
      } catch {
        self.feedback =
          en
          ? "Operation failed: \(error.localizedDescription)"
          : "操作失败：请检查管理员密码后重试。"
      }
      self.busy = false
      self.refreshStatus()
    }
  }
}
