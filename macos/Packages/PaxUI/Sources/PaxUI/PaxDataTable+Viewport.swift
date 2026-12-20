import AppKit

extension PaxDataTable {
  struct ViewportSnapshot {
    let origin: NSPoint
    let revokedAnchorID: String?
    let revokedAnchorOffset: CGFloat
  }

  /// Captures the current scroll origin before rows mutate.
  ///
  /// Only privacy-revoked restores track a semantic `anchorID`; ordinary live updates and
  /// rank reorders strictly preserve the user's pixel viewport origin so the scrollbar never
  /// drifts or chases a demoted row downward.
  func captureViewport(nextRows: [Row], previousIDs: [String]) -> ViewportSnapshot {
    if let saved = rows.isEmpty ? nil : revokedViewport {
      let anchorIndex = max(0, saved.top)
      let candidates =
        Array(saved.ids.dropFirst(anchorIndex))
        + Array(saved.ids.prefix(anchorIndex).reversed())
      let nextIDs = Set(nextRows.map(\.id))
      return ViewportSnapshot(
        origin: saved.origin,
        revokedAnchorID: candidates.first { nextIDs.contains($0) },
        revokedAnchorOffset: saved.offset)
    }
    return ViewportSnapshot(
      origin: scroll.contentView.bounds.origin,
      revokedAnchorID: nil,
      revokedAnchorOffset: 0)
  }

  /// Restores the scroll origin after row/cell mutations while keeping scrollbar position invariant.
  func restoreViewport(_ snapshot: ViewportSnapshot, structureChanged: Bool) {
    guard scrollMode == .fixedHeader else { return }
    let clip = scroll.contentView
    if structureChanged, let anchorID = snapshot.revokedAnchorID,
      let index = rows.firstIndex(where: { $0.id == anchorID })
    {
      needsLayout = true
      layoutSubtreeIfNeeded()
      var origin = snapshot.origin
      origin.y = table.rect(ofRow: index).minY + snapshot.revokedAnchorOffset
      let clamped = clip.constrainBoundsRect(.init(origin: origin, size: clip.bounds.size)).origin
      clip.scroll(to: clamped)
      scroll.reflectScrolledClipView(clip)
      return
    }
    if structureChanged {
      needsLayout = true
      layoutSubtreeIfNeeded()
    }
    let clamped = clip.constrainBoundsRect(
      .init(origin: snapshot.origin, size: clip.bounds.size)
    ).origin
    if clip.bounds.origin != clamped {
      clip.scroll(to: clamped)
      scroll.reflectScrolledClipView(clip)
    }
  }

  /// Pins `scroll.contentView.bounds.origin` to `origin` unless the user scrolled manually since `token`.
  func pinViewportOrigin(_ origin: NSPoint, expectedUserScrollToken token: UInt64) {
    guard scrollMode == .fixedHeader, userScrollToken == token else { return }
    let clip = scroll.contentView
    let clamped = clip.constrainBoundsRect(.init(origin: origin, size: clip.bounds.size)).origin
    if clip.bounds.origin != clamped {
      let wasApplying = applying
      applying = true
      clip.scroll(to: clamped)
      scroll.reflectScrolledClipView(clip)
      applying = wasApplying
    }
  }

  /// Revoke private row contents immediately while keeping only an opaque reading anchor.
  public func revokeRows(emptyMessage: String) {
    if revokedViewport == nil, !rows.isEmpty, scrollMode == .fixedHeader {
      let origin = scroll.contentView.bounds.origin
      let top = table.row(at: NSPoint(x: 0, y: origin.y))
      revokedViewport = (
        rows.map(\.id), origin, max(0, top),
        top >= 0 ? origin.y - table.rect(ofRow: top).minY : 0
      )
    }
    apply(rows: [], emptyMessage: emptyMessage, reloading: [])
  }

  func installPointerTracking() {
    if let existing = hoverTrackingArea {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil)
    addTrackingArea(area)
    hoverTrackingArea = area
  }

  func setPointerInside(_ inside: Bool) {
    guard isPointerInside != inside else { return }
    isPointerInside = inside
    onHoverChange?(inside)
  }

  /// Current vertical scroll origin in document coordinates (for diagnostics and tests).
  public var verticalScrollOffset: CGFloat {
    scrollMode == .fixedHeader ? scroll.contentView.bounds.origin.y : 0
  }
}
