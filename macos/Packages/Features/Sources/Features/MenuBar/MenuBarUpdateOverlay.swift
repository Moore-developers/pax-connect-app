import AppKit
import PaxCore
import PaxUI
import QuartzCore

/// Three-tier progressive update overlay anchored beneath the macOS menu bar status item:
/// - L0: Resident low-noise entry inside the native menu bar dropdown (handled by MenuBarController).
/// - L1: Non-activating, system-adaptive Liquid Glass pill (`NSPanel`) with 10s hover-pausable
///       auto-retreat and full-screen deference.
/// - L2: Persistent editorial `PaxPopover` with expandable single-line highlights, network-tool
///       engine pre-flight hints, and zero-teardown 120fps in-place progress morphing.
@MainActor
public final class MenuBarUpdateOverlay: NSObject, NSPopoverDelegate {
  private static let popoverInsets = NSEdgeInsets(top: 18, left: 18, bottom: 16, right: 18)
  private static let bannerAutoHideDuration: TimeInterval = 10.0
  private static let bannerTickInterval: TimeInterval = 0.05

  private let popover = PaxPopover(behavior: .transient)
  private var popoverView: MenuBarUpdatePopoverView?
  private var bannerPanel: NSPanel?
  private weak var bannerView: MenuBarUpdateBannerView?
  private var bannerTimer: DispatchSourceTimer?
  private var bannerRemaining: TimeInterval = 0
  private var bannerHovered = false

  private var shownAvailableBannerVersion: String?
  private var shownReadyBannerVersion: String?
  private weak var lastStatusButton: NSStatusBarButton?
  private weak var lastStore: AppUpdateStore?
  private var lastContext: PresentationContext = .chinese

  public override init() {
    super.init()
    popover.delegate = self
  }

  public var isPopoverShown: Bool { popover.isShown }
  public var isBannerVisible: Bool { bannerPanel != nil }

  public func dismissBannerIfNeeded() {
    dismissBanner(animated: false)
  }

  public func popoverDidClose(_ notification: Notification) {
    popoverView = nil
  }

  public func closeAll() {
    dismissBanner(animated: false)
    popover.close()
    popoverView = nil
  }

  /// Syncs L1 pill & L2 persistent popover whenever `AppUpdateStore` changes.
  public func sync(
    store: AppUpdateStore, statusButton: NSStatusBarButton?, context: PresentationContext
  ) {
    lastStore = store
    lastStatusButton = statusButton
    lastContext = context

    if popover.isShown, let button = statusButton {
      if store.activeFeed() == nil {
        popover.close()
        popoverView = nil
      } else {
        updateOrOpenPopover(store: store, anchor: button, context: context, openIfClosed: false)
      }
      return
    }

    // Background download finished & verified: gently present one ready-to-install glass pill.
    if let readyFeed = store.shouldPromptForReadyUpdate(), let button = statusButton {
      if shownReadyBannerVersion != readyFeed.version {
        shownReadyBannerVersion = readyFeed.version
        if !isFullScreenOrObscured(anchor: button) {
          showBanner(
            feed: readyFeed, kind: .ready, store: store, anchor: button, context: context)
        }
      }
      return
    }

    if let feed = store.shouldPromptForAvailableUpdate(), let button = statusButton {
      if shownAvailableBannerVersion != feed.version {
        shownAvailableBannerVersion = feed.version
        if !isFullScreenOrObscured(anchor: button) {
          showBanner(
            feed: feed, kind: .available, store: store, anchor: button, context: context)
        }
      }
    } else if bannerPanel != nil {
      dismissBanner(animated: true)
    }
  }

  /// Opens the persistent L2 editorial confirmation & in-place progress popover under the menu bar.
  public func openConfirmationPopover(
    store: AppUpdateStore, statusButton: NSStatusBarButton, context: PresentationContext
  ) {
    lastStore = store
    lastStatusButton = statusButton
    lastContext = context
    if case .readyToInstall(let feed, _, _) = store.state {
      store.dismissReadyPrompt(for: feed.version)
      shownReadyBannerVersion = feed.version
    }
    dismissBanner(animated: false)
    updateOrOpenPopover(store: store, anchor: statusButton, context: context, openIfClosed: true)
  }

  // MARK: - L1: System-Adaptive Ephemeral Glass Pill

  private func isFullScreenOrObscured(anchor: NSStatusBarButton) -> Bool {
    if NSApp.currentSystemPresentationOptions.contains(.fullScreen) {
      return true
    }
    guard let anchorWindow = anchor.window, anchorWindow.isVisible else {
      return true
    }
    if let screen = anchorWindow.screen ?? NSScreen.main {
      // When a full-screen Space hides the menu bar, visibleFrame reaches the top edge.
      if screen.frame.maxY - screen.visibleFrame.maxY < 2 {
        return true
      }
    }
    return false
  }

  private func showBanner(
    feed: AppUpdateFeed,
    kind: MenuBarUpdateBannerView.Kind,
    store: AppUpdateStore,
    anchor: NSStatusBarButton,
    context: PresentationContext
  ) {
    dismissBanner(animated: false)
    guard let anchorWindow = anchor.window else { return }

    let isEnglish = context.language == .english
    let headline =
      feed.asHistoryEntry()?.localizedNotes(isEnglish: isEnglish).headline
      ?? (isEnglish ? "A new version is ready to install" : "发现新版本，点击查看更新要点")

    let content = MenuBarUpdateBannerView(
      version: feed.version,
      sizeBytes: feed.size,
      headline: headline,
      kind: kind,
      context: context,
      onOpen: { [weak self, weak store, weak anchor] in
        guard let self, let store, let anchor else { return }
        self.openConfirmationPopover(store: store, statusButton: anchor, context: self.lastContext)
      },
      onDismiss: { [weak self, weak store] in
        if kind == .ready {
          store?.dismissReadyPrompt(for: feed.version)
        } else {
          store?.snoozePrompt(for: feed.version)
        }
        self?.dismissBanner(animated: true)
      },
      onHoverChanged: { [weak self] hovered in
        self?.bannerHovered = hovered
      })

    content.layoutSubtreeIfNeeded()
    let fit = content.fittingSize
    let width = ceil(max(336, fit.width))
    let height = ceil(max(56, fit.height))

    let buttonFrame = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    let screenFrame =
      anchorWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let x = min(
      max(screenFrame.minX + 10, buttonFrame.midX - width / 2),
      screenFrame.maxX - width - 10)
    let y = buttonFrame.minY - height - 6

    let panel = NSPanel(
      contentRect: NSRect(x: x, y: y, width: width, height: height),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.appearance = UpdateLightPalette.appearance
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .transient]
    panel.contentView = content
    panel.alphaValue = 0
    panel.orderFrontRegardless()

    bannerPanel = panel
    bannerView = content
    bannerHovered = false
    bannerRemaining = Self.bannerAutoHideDuration

    if !PaxMotion.reducesMotion {
      panel.setFrameOrigin(NSPoint(x: x, y: y + 6))
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = PaxTheme.Motion.standard
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1.0)
        panel.animator().alphaValue = 1
        panel.animator().setFrameOrigin(NSPoint(x: x, y: y))
      }
    } else {
      panel.alphaValue = 1
    }

    startBannerAutoRetreatTimer()
  }

  private func startBannerAutoRetreatTimer() {
    stopBannerTimer()
    let timer = DispatchSource.makeTimerSource(queue: .main)
    let step = Self.bannerTickInterval
    timer.schedule(
      deadline: .now() + step, repeating: step, leeway: .milliseconds(25))
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.bannerPanel != nil else {
          self?.stopBannerTimer()
          return
        }
        guard !self.bannerHovered else { return }
        self.bannerRemaining = max(0, self.bannerRemaining - step)
        if !PaxMotion.reducesMotion {
          let frac = CGFloat(self.bannerRemaining / Self.bannerAutoHideDuration)
          self.bannerView?.updateCountdownFraction(frac)
        }
        if self.bannerRemaining <= 0 {
          self.dismissBanner(animated: true)
        }
      }
    }
    bannerTimer = timer
    timer.resume()
  }

  private func stopBannerTimer() {
    bannerTimer?.cancel()
    bannerTimer = nil
  }

  private func dismissBanner(animated: Bool) {
    stopBannerTimer()
    bannerView = nil
    bannerHovered = false
    guard let panel = bannerPanel else { return }
    bannerPanel = nil
    if animated && !PaxMotion.reducesMotion {
      NSAnimationContext.runAnimationGroup(
        { ctx in
          ctx.duration = PaxTheme.Motion.fast
          ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
          panel.animator().alphaValue = 0
        },
        completionHandler: {
          Task { @MainActor in panel.orderOut(nil) }
        })
    } else {
      panel.orderOut(nil)
    }
  }

  // MARK: - L2: Persistent Zero-Teardown Editorial Popover

  private func updateOrOpenPopover(
    store: AppUpdateStore,
    anchor: NSStatusBarButton,
    context: PresentationContext,
    openIfClosed: Bool
  ) {
    // Always stay transient so users can dismiss the popover at any time while
    // downloads continue in the background (progress stays visible in L0 menu).
    popover.popover.behavior = .transient

    let isNewView = (popoverView == nil)
    let view =
      popoverView
      ?? MenuBarUpdatePopoverView(
        onDismissPopover: { [weak self] in
          self?.popover.close()
          self?.popoverView = nil
        },
        onRequestResize: { [weak self] in
          self?.resizePopoverToFit()
        })
    popoverView = view

    let layoutChanged = view.apply(store: store, context: context)
    if isNewView || !popover.isShown {
      let targetSize = view.measuredPopoverSize(insets: Self.popoverInsets)
      popover.installContent(view, insets: Self.popoverInsets, maxHeight: targetSize.height)
      popover.resize(to: targetSize)
    } else if layoutChanged {
      resizePopoverToFit()
    }

    if openIfClosed && !popover.isShown {
      popover.show(
        relativeTo: anchor.bounds,
        of: anchor,
        preferredEdge: .minY,
        appearance: UpdateLightPalette.appearance,
        glassTintColor: UpdateLightPalette.popoverGlassTint,
        activateForKeyPresentation: true)
    }
  }

  private func resizePopoverToFit() {
    guard let view = popoverView else { return }
    let size = view.measuredPopoverSize(insets: Self.popoverInsets)
    popover.resize(to: size)
  }
}
