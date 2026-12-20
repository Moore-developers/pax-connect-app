import AppKit
import PaxCore

/// Observes app activation and main-window key focus, presenting a native sheet dialog when the
/// clipboard holds a high-confidence proxy link, subscription URL, or config file.
/// Deduplicates by NSPasteboard.changeCount so identical content is prompted at most once.
@MainActor
final class WorkbenchClipboardMonitor {
  private var tracker = RouteClipboardTracker()
  nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
  nonisolated(unsafe) private var keyObserver: NSObjectProtocol?
  private weak var hostWindow: NSWindow?
  private var isShowingPrompt = false
  private let canImport: () -> Bool
  private let onImport: (RouteClipboardDetector.Match) -> Void

  init(
    canImport: @escaping () -> Bool,
    onImport: @escaping (RouteClipboardDetector.Match) -> Void
  ) {
    self.canImport = canImport
    self.onImport = onImport
  }

  func attach(to window: NSWindow?) {
    guard let window else { return }
    if hostWindow !== window {
      removeObservers()
      hostWindow = window
      activeObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.probeIfEligible()
        }
      }
      keyObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didBecomeKeyNotification,
        object: window,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.probeIfEligible()
        }
      }
    }
    probeIfEligible()
  }

  func probeIfEligible() {
    guard !isShowingPrompt,
      canImport(),
      NSApp.isActive,
      let window = hostWindow,
      window.isVisible,
      window.attachedSheet == nil
    else { return }

    let pasteboard = NSPasteboard.general
    guard
      let match = tracker.inspect(
        changeCount: pasteboard.changeCount,
        content: { pasteboard.string(forType: .string) })
    else { return }

    presentPrompt(for: match, on: window)
  }

  private func presentPrompt(for match: RouteClipboardDetector.Match, on window: NSWindow) {
    isShowingPrompt = true
    let alert = NSAlert()
    alert.alertStyle = .informational
    alert.messageText = match.summary
    alert.informativeText = "是否立即打开导入窗口并自动识别？"
    alert.addButton(withTitle: "立即导入")
    alert.addButton(withTitle: "暂不")
    alert.beginSheetModal(for: window) { [weak self] response in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isShowingPrompt = false
        if response == .alertFirstButtonReturn {
          self.onImport(match)
        }
      }
    }
  }

  func detach() {
    removeObservers()
    hostWindow = nil
  }

  private func removeObservers() {
    if let activeObserver {
      NotificationCenter.default.removeObserver(activeObserver)
      self.activeObserver = nil
    }
    if let keyObserver {
      NotificationCenter.default.removeObserver(keyObserver)
      self.keyObserver = nil
    }
  }

  deinit {
    if let activeObserver {
      NotificationCenter.default.removeObserver(activeObserver)
    }
    if let keyObserver {
      NotificationCenter.default.removeObserver(keyObserver)
    }
  }
}
