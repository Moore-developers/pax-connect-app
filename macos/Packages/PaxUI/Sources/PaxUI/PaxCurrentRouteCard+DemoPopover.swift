#if DEBUG
  import AppKit

  @MainActor
  extension PaxCurrentRouteCard {
    /// Debug-only helper for deterministic in-window screenshot capture of the real
    /// `PaxShieldPopoverView` (since `cacheDisplay` omits child floating `NSPanel` windows).
    public func setDemoShieldPopoverVisible(_ visible: Bool) {
      demoShieldOverlay?.removeFromSuperview()
      demoShieldOverlay = nil
      guard visible, !shieldBadge.isHidden else { return }
      let host: NSView = superview ?? self
      let overlay = PaxShieldPopoverView(
        model: model.shieldStatus, onAudit: {}, onSettings: {}, onHoverChanged: { _ in })
      overlay.wantsLayer = true
      overlay.layer?.masksToBounds = false
      overlay.layer?.shadowColor = NSColor.black.cgColor
      overlay.layer?.shadowOpacity = 0.16
      overlay.layer?.shadowRadius = 18
      overlay.layer?.shadowOffset = NSSize(width: 0, height: -8)
      host.addSubview(overlay, positioned: .above, relativeTo: nil)
      demoShieldOverlay = overlay
      layoutDemoShieldOverlay()
    }

    func layoutDemoShieldOverlay() {
      guard let overlay = demoShieldOverlay, let host = overlay.superview else { return }
      let size = overlay.intrinsicContentSize
      let badgeRect = shieldBadge.convert(shieldBadge.bounds, to: host)
      let x = round(badgeRect.maxX - size.width)
      let y =
        host.isFlipped
        ? round(badgeRect.maxY + 6)
        : round(badgeRect.minY - size.height - 6)
      overlay.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
      overlay.layoutSubtreeIfNeeded()
    }
  }
#endif
