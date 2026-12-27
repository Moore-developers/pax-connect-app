import AppKit

extension PaxDataTable {
  /// Identity-based incremental row updates (`removeRows` / `moveRow` / `insertRows`) so
  /// untouched rows keep their exact NSView & CALayer instances without redrawing or morphing.
  func applyIdentityDiff(
    from previousIDs: [String], to nextIDs: [String], animated: Bool,
    pinOrigin: NSPoint? = nil, userScrollToken: UInt64 = 0
  ) {
    let nextSet = Set(nextIDs)
    var working = previousIDs
    var removals = IndexSet()
    for (index, id) in previousIDs.enumerated() where !nextSet.contains(id) {
      removals.insert(index)
    }
    let shouldAnimate = animated && !PaxMotion.reducesMotion
    var promotedIndexes: [Int] = []
    let applyUpdates = {
      self.table.beginUpdates()
      if !removals.isEmpty {
        for index in removals.reversed() { working.remove(at: index) }
        self.table.removeRows(at: removals, withAnimation: shouldAnimate ? .effectFade : [])
      }
      var indexByID = Dictionary<String, Int>(minimumCapacity: working.count)
      for (i, id) in working.enumerated() { indexByID[id] = i }
      for (targetIndex, id) in nextIDs.enumerated() {
        if let currentIndex = indexByID[id] {
          if currentIndex != targetIndex {
            if targetIndex < currentIndex { promotedIndexes.append(targetIndex) }
            working.remove(at: currentIndex)
            working.insert(id, at: targetIndex)
            let lo = min(currentIndex, targetIndex)
            let hi = max(currentIndex, targetIndex)
            for i in lo...hi { indexByID[working[i]] = i }
            self.table.moveRow(at: currentIndex, to: targetIndex)
          }
        } else {
          working.insert(id, at: targetIndex)
          for i in targetIndex..<working.count { indexByID[working[i]] = i }
          self.table.insertRows(
            at: IndexSet(integer: targetIndex), withAnimation: shouldAnimate ? .effectFade : [])
        }
      }
      self.table.endUpdates()
    }
    if shouldAnimate {
      NSAnimationContext.runAnimationGroup(
        { ctx in
          ctx.duration = 0.30 * PaxMotion.durationScale
          ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.20, 1.0, 0.32, 1.0)
          applyUpdates()
        },
        completionHandler: { [weak self] in
          guard let self, let pinOrigin else { return }
          Task { @MainActor [weak self] in
            self?.pinViewportOrigin(pinOrigin, expectedUserScrollToken: userScrollToken)
          }
        })
      for idx in promotedIndexes {
        if let rowView = table.rowView(atRow: idx, makeIfNecessary: false) as? PaxDataRowView {
          rowView.flashPromotion()
        }
      }
    } else {
      applyUpdates()
    }
  }

  /// 120Hz GPU scope transition (subtle 4pt lift + opacity fade) when switching tabs or filters.
  public func animateScopeTransition() {
    PaxDataRowView.clearHover(in: table, animated: false)
    guard window != nil, !PaxMotion.reducesMotion, PaxMotion.durationScale > 0 else { return }
    table.wantsLayer = true
    guard let layer = table.layer else { return }
    let fromTransform = CATransform3DMakeTranslation(0, 4, 0)
    PaxMotion.animateLayer(
      layer, keyPath: "transform", from: fromTransform, to: CATransform3DIdentity,
      preset: .snappy, key: "pax.scope.lift")
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = Float(0.72)
    fade.toValue = Float(1.0)
    fade.duration = 0.14 * PaxMotion.durationScale
    fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    fade.preferredFrameRateRange = PaxMotion.frameRateRange120
    layer.add(fade, forKey: "pax.scope.fade")
  }

  /// Update the given cells from their provider's current values. Column indexes are
  /// from the table's column configuration, even if the user moves a column.
  public func updateCells(_ changes: [String: IndexSet]) {
    guard !changes.isEmpty else { return }
    var reloadByColumn: [Int: IndexSet] = [:]
    for (row, item) in rows.enumerated() {
      guard let columns = changes[item.id] else { continue }
      for column in columns {
        let nativeColumn = table.column(withIdentifier: .init(String(column)))
        guard nativeColumn >= 0 else { continue }
        if let cellUpdater,
          updateMaterializedCell(
            row: row, nativeColumn: nativeColumn, column: column, using: cellUpdater)
        {
          continue
        }
        reloadByColumn[nativeColumn, default: []].insert(row)
      }
    }
    // Group by column so AppKit only reloads the requested row-column pairs.
    for (column, rows) in reloadByColumn {
      table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: column))
    }
  }

  func updateMaterializedCell(
    row: Int, nativeColumn: Int, column: Int, using update: (NSView, String, Int) -> Bool
  ) -> Bool {
    guard let cell = table.view(atColumn: nativeColumn, row: row, makeIfNecessary: false),
      let content = cell.subviews.first
    else { return false }
    return update(content, rows[row].id, column)
  }

  /// Opt-in stable content host used by history/analysis cellUpdater consumers.
  public static func reusableContent(_ content: NSView, reuseKey: AnyHashable? = nil) -> NSView {
    PaxTableContentHost(content, reuseKey: reuseKey)
  }
  /// Preserve unchanged content and optionally update the current child for a new key.
  public static func updateContent(
    _ existing: NSView, reusing key: AnyHashable, updating update: ((NSView) -> Bool)? = nil,
    makeContent: () -> NSView
  ) -> Bool {
    guard let host = existing as? PaxTableContentHost else { return false }
    guard host.reuseKey != key else { return true }
    if let child = host.subviews.first, update?(child) == true {
      host.reuseKey = key
      return true
    }
    host.replace(makeContent())
    host.reuseKey = key
    return true
  }
  public static func updateContent(_ existing: NSView, content: NSView) -> Bool {
    guard let host = existing as? PaxTableContentHost else { return false }
    host.replace(content)
    return true
  }
}

private final class PaxTableContentHost: NSView {
  var reuseKey: AnyHashable?
  init(_ content: NSView, reuseKey: AnyHashable? = nil) {
    self.reuseKey = reuseKey
    super.init(frame: .zero)
    replace(content)
    self.reuseKey = reuseKey
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var intrinsicContentSize: NSSize {
    subviews.first?.intrinsicContentSize
      ?? NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
  }
  override func layout() {
    super.layout()
    subviews.first?.frame = bounds
  }
  func replace(_ content: NSView) {
    reuseKey = nil
    for child in subviews { child.removeFromSuperview() }
    content.translatesAutoresizingMaskIntoConstraints = true
    content.autoresizingMask = [.width, .height]
    content.frame = bounds
    addSubview(content)
    needsLayout = true
    invalidateIntrinsicContentSize()
  }
}
