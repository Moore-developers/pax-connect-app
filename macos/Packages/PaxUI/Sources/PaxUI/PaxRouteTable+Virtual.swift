import AppKit

extension PaxRouteTable {
  public static let scopedPrefix = "__grp_item__:"
  public static func scopedRowID(section: String, routeID: String) -> String {
    scopedPrefix + section + "::" + routeID
  }
  public static func canonicalRouteID(_ rowID: String) -> String {
    guard rowID.hasPrefix(scopedPrefix),
      let range = rowID.range(of: "::")
    else { return rowID }
    return String(rowID[range.upperBound...])
  }

  public struct VirtualGroupedSection: Equatable {
    public let header: SectionHeader
    public let rowIDs: [String]
    public init(header: SectionHeader, rowIDs: [String]) {
      self.header = header
      self.rowIDs = rowIDs
    }
  }

  /// Flyweight 按需投影（单分组）：仅持有有序 ID，只对当前屏幕可见行调用 rowProvider 格式化。
  public func applyVirtual(ids: [String], resetScroll: Bool = false) {
    let structureChanged = !virtualMode || isGroupedMode || virtualIDs != ids
    let prevOrdinals = displayOrdinalByRowID
    var nextOrdinals: [String: Int] = Dictionary(minimumCapacity: ids.count)
    for (idx, id) in ids.enumerated() { nextOrdinals[id] = idx }

    virtualMode = true
    isGroupedMode = false
    rows = []
    rowIndexByID = [:]
    groupedSections = []
    virtualSections = []
    sectionHeadersByRowID = [:]
    virtualIDs = ids
    displayOrdinalByRowID = nextOrdinals

    let (changed, usageChanges) = diffVisibleVirtualRows(
      validIDs: Set(ids), prevOrdinals: prevOrdinals, nextOrdinals: nextOrdinals)
    guard structureChanged || !changed.isEmpty || !usageChanges.isEmpty || resetScroll else {
      return
    }
    data.apply(
      rows: ids.map { .init(id: $0, values: []) }, emptyMessage: "", reloading: changed,
      reusingVisibleCells: true)
    data.updateCells(usageChanges)
    if resetScroll {
      layoutSubtreeIfNeeded()
      data.scrollToTop()
    }
  }

  /// Flyweight 按需投影（全部分组）：单张虚拟化表 + 分组头，只对当前屏幕可见行格式化。
  public func applyVirtualGrouped(_ sections: [VirtualGroupedSection], resetScroll: Bool = false) {
    let prevHeaders = sectionHeadersByRowID
    let prevOrdinals = displayOrdinalByRowID
    let structureChanged = !virtualMode || !isGroupedMode || virtualSections != sections

    var tableRows: [PaxDataTable.Row] = []
    var nextHeaders: [String: SectionHeader] = [:]
    var nextOrdinals: [String: Int] = [:]
    var validIDs = Set<String>()
    var changed = Set<String>()

    for section in sections {
      let headerRowID = Self.sectionPrefix + section.header.id
      nextHeaders[headerRowID] = section.header
      tableRows.append(.init(id: headerRowID, values: []))
      if prevHeaders[headerRowID] != section.header {
        changed.insert(headerRowID)
      }
      for (localIdx, id) in section.rowIDs.enumerated() {
        tableRows.append(.init(id: id, values: []))
        nextOrdinals[id] = localIdx
        validIDs.insert(id)
      }
    }

    virtualMode = true
    isGroupedMode = true
    rows = []
    rowIndexByID = [:]
    groupedSections = []
    virtualIDs = []
    virtualSections = sections
    sectionHeadersByRowID = nextHeaders
    displayOrdinalByRowID = nextOrdinals

    let (visibleChanged, usageChanges) = diffVisibleVirtualRows(
      validIDs: validIDs, prevOrdinals: prevOrdinals, nextOrdinals: nextOrdinals)
    changed.formUnion(visibleChanged)
    guard structureChanged || !changed.isEmpty || !usageChanges.isEmpty || resetScroll else {
      return
    }
    data.apply(
      rows: tableRows, emptyMessage: "", reloading: changed, reusingVisibleCells: true)
    data.updateCells(usageChanges)
    if resetScroll {
      layoutSubtreeIfNeeded()
      data.scrollToTop()
    }
  }

  private func diffVisibleVirtualRows(
    validIDs: Set<String>, prevOrdinals: [String: Int], nextOrdinals: [String: Int]
  ) -> (Set<String>, [String: IndexSet]) {
    let visibleIDs = data.visibleRowIDs().filter {
      !$0.hasPrefix(Self.sectionPrefix) && validIDs.contains($0)
    }
    let visibleSet = Set(visibleIDs)
    // Evict rows that scrolled out of viewport so cache stays bounded to ~visible window.
    if visibleRowCache.count > visibleSet.count {
      visibleRowCache = visibleRowCache.filter { visibleSet.contains($0.key) }
    }
    var changed = Set<String>()
    var usageChanges: [String: IndexSet] = [:]
    for id in visibleIDs {
      guard let fresh = rowProvider?(Self.canonicalRouteID(id)) else { continue }
      let prev = visibleRowCache[id]
      visibleRowCache[id] = fresh
      guard let old = prev, prevOrdinals[id] == nextOrdinals[id] else {
        changed.insert(id)
        continue
      }
      guard old != fresh else { continue }
      var copy = old
      copy.upload = fresh.upload
      copy.download = fresh.download
      copy.uploadText = fresh.uploadText
      copy.downloadText = fresh.downloadText
      copy.usageWarning = fresh.usageWarning
      copy.usageWarningCritical = fresh.usageWarningCritical
      if copy == fresh {
        usageChanges[id] = IndexSet(integer: 6)
      } else {
        changed.insert(id)
      }
    }
    return (changed, usageChanges)
  }
}
