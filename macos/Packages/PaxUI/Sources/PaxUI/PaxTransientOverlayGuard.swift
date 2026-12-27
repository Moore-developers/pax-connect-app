import AppKit

extension Notification.Name {
  /// Posted when a modal overlay or sheet is presented/dismissed in a window (`object: NSWindow`),
  /// signaling all hover popovers, floating panels, and chart readouts in that window to dismiss.
  public static let paxDismissTransientOverlays = Notification.Name(
    "dev.moore.PaxConnect.dismissTransientOverlays")
}

/// Coordinates modal overlays against hover-triggered popovers, floating panels, and chart readouts
/// so background `NSTrackingArea` events can never pierce a modal dialog or sheet.
@MainActor
public enum PaxTransientOverlayGuard {
  private static var modalStacks = NSMapTable<NSWindow, NSMutableArray>.weakToStrongObjects()

  /// Registers an in-window modal overlay and immediately dismisses any transient overlays in it.
  public static func registerModalOverlay(_ overlay: NSView, in window: NSWindow?) {
    guard let window else { return }
    let stack =
      modalStacks.object(forKey: window)
      ?? {
        let created = NSMutableArray()
        modalStacks.setObject(created, forKey: window)
        return created
      }()
    if !stack.contains(overlay) {
      stack.add(overlay)
    }
    dismissAll(in: window)
  }

  /// Unregisters a modal overlay when dismissed and clears any transient overlays opened inside it.
  public static func unregisterModalOverlay(_ overlay: NSView, in window: NSWindow?) {
    guard let window else { return }
    if let stack = modalStacks.object(forKey: window) {
      stack.remove(overlay)
      if stack.count == 0 {
        modalStacks.removeObject(forKey: window)
      }
    }
    dismissAll(in: window)
  }

  /// Broadcasts immediate dismissal to all transient overlays attached to `window`.
  public static func dismissAll(in window: NSWindow?) {
    guard let window else { return }
    NotificationCenter.default.post(name: .paxDismissTransientOverlays, object: window)
  }

  /// Subscribes `view` to immediate dismissal whenever a modal overlay opens/closes in its window.
  public static func observeDismissal(
    for view: NSView,
    onDismiss: @escaping @MainActor () -> Void
  ) -> NSObjectProtocol {
    NotificationCenter.default.addObserver(
      forName: .paxDismissTransientOverlays, object: nil, queue: .main
    ) { [weak view] note in
      let target = note.object as? NSWindow
      MainActor.assumeIsolated {
        guard let view else { return }
        if target == nil || view.window === target { onDismiss() }
      }
    }
  }

  /// Returns `true` only when `view` is visible in an active window without a covering sheet or
  /// higher modal overlay. When `requirePointerHit` is `true`, also verifies via `hitTest` that
  /// the pointer is actually hitting `view` (blocking `NSTrackingArea` bleed through drawers/overlays).
  public static func isAllowedToPresent(
    from view: NSView,
    requirePointerHit: Bool = false
  ) -> Bool {
    guard let window = view.window, window.isVisible, window.attachedSheet == nil else {
      return false
    }
    if let stack = modalStacks.object(forKey: window) {
      var topmost: NSView?
      for case let candidate as NSView in stack.reverseObjectEnumerator()
      where candidate.superview != nil && !candidate.isHidden {
        topmost = candidate
        break
      }
      if let topmost, !view.isDescendant(of: topmost) {
        return false
      }
    }
    guard requirePointerHit else { return true }
    guard let contentView = window.contentView else { return false }
    let winPt = window.convertPoint(fromScreen: NSEvent.mouseLocation)
    let hitPt = contentView.superview?.convert(winPt, from: nil) ?? winPt
    guard let hit = contentView.hitTest(hitPt) else { return false }
    return hit.isDescendant(of: view)
  }
}
