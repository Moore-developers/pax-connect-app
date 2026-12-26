import AppKit

/// Zero-constraint reusable name+badges+connection cell for PaxRouteTable column 1.
@MainActor
final class PaxRouteNameCell: NSView {
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: PaxTheme.Routes.nameFont, weight: .medium))
  private let metaLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private var currentBadge: PaxFeatureTag?
  private var currentBadgeText = ""
  private var newBadge: PaxFeatureTag?
  private var certBadge: PaxFeatureTag?
  private var certBadgeText = ""
  private var groupBadgeViews: [PaxFeatureTag] = []
  private var groupBadgeValues: [String] = []
  private var lastEmphasized = false

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Routes.rowHeight - 10)
  }

  init() {
    super.init(frame: .zero)
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    metaLabel.lineBreakMode = .byTruncatingTail
    metaLabel.maximumNumberOfLines = 1
    addSubview(titleLabel)
    addSubview(metaLabel)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(_ item: PaxRouteTableRow) {
    var dirty = false
    if titleLabel.stringValue != item.name {
      titleLabel.stringValue = item.name
      dirty = true
    }
    if lastEmphasized != item.emphasized {
      lastEmphasized = item.emphasized
      titleLabel.font = PaxTheme.Typography.label(
        size: PaxTheme.Routes.nameFont, weight: item.emphasized ? .semibold : .medium)
      titleLabel.textColor = item.emphasized ? PaxTheme.Routes.selectedBlue : PaxTheme.Routes.text
      dirty = true
    }
    if metaLabel.stringValue != item.connection {
      metaLabel.stringValue = item.connection
      dirty = true
    }

    // Selection / current badge
    if item.emphasized {
      if currentBadge == nil || currentBadgeText != item.selectionLabel {
        currentBadge?.removeFromSuperview()
        let badge = PaxFeatureTag(
          item.selectionLabel, symbol: "checkmark", tone: .blue, style: .current)
        addSubview(badge)
        currentBadge = badge
        currentBadgeText = item.selectionLabel
        dirty = true
      }
      currentBadge?.isHidden = false
    } else if let badge = currentBadge, !badge.isHidden {
      badge.isHidden = true
      dirty = true
    }

    // Newly imported badge
    if item.newlyImported {
      if newBadge == nil {
        let badge = PaxFeatureTag("NEW", symbol: "sparkles", tone: .blue)
        addSubview(badge)
        newBadge = badge
        dirty = true
      }
      if newBadge?.isHidden == true {
        newBadge?.isHidden = false
        dirty = true
      }
    } else if let badge = newBadge, !badge.isHidden {
      badge.isHidden = true
      dirty = true
    }

    // Certificate warning badge
    if let warning = item.certificateWarning {
      if certBadge == nil || certBadgeText != warning {
        certBadge?.removeFromSuperview()
        let badge = PaxFeatureTag(warning, symbol: "exclamationmark.shield", tone: .warning)
        addSubview(badge)
        certBadge = badge
        certBadgeText = warning
        dirty = true
      }
      certBadge?.isHidden = false
    } else if let badge = certBadge, !badge.isHidden {
      badge.isHidden = true
      dirty = true
    }

    // Inline custom group badges (up to 2 pills; overflow folds into +N with full tooltip)
    if groupBadgeValues != item.groupBadges {
      groupBadgeViews.forEach { $0.removeFromSuperview() }
      let names = item.groupBadges
      if names.isEmpty {
        groupBadgeViews = []
      } else if names.count <= 2 {
        groupBadgeViews = names.map { name in
          let badge = PaxFeatureTag(name, symbol: "folder", tone: .neutral)
          addSubview(badge)
          return badge
        }
      } else {
        let first = PaxFeatureTag(names[0], symbol: "folder", tone: .neutral)
        let more = PaxFeatureTag("+\(names.count - 1)", tone: .neutral)
        more.toolTip = names.joined(separator: " · ")
        addSubview(first)
        addSubview(more)
        groupBadgeViews = [first, more]
      }
      groupBadgeValues = names
      dirty = true
    }

    if dirty { needsLayout = true }
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let gap = PaxTheme.Spacing.xs
    let topH: CGFloat = 18
    let botH: CGFloat = 15
    let totalH = topH + gap + botH
    let topY = max(0, floor((bounds.height - totalH) / 2))
    let botY = topY + topH + gap

    var x: CGFloat = 0
    if let badge = currentBadge, !badge.isHidden {
      let s = badge.fittingSize
      badge.frame = NSRect(x: x, y: topY + floor((topH - s.height) / 2), width: s.width, height: s.height)
      x += s.width + gap
    }
    var rightReserve: CGFloat = 0
    if let badge = newBadge, !badge.isHidden {
      let s = badge.fittingSize
      rightReserve = s.width + gap
      let bx = max(x, w - s.width)
      badge.frame = NSRect(x: bx, y: topY + floor((topH - s.height) / 2), width: s.width, height: s.height)
    }
    if groupBadgeViews.isEmpty {
      let titleW = max(0, w - x - rightReserve)
      titleLabel.frame = NSRect(x: x, y: topY, width: titleW, height: topH)
    } else {
      let avail = max(0, w - x - rightReserve)
      let tagSizes = groupBadgeViews.map { $0.fittingSize }
      let tagsTotal = tagSizes.reduce(0) { $0 + $1.width } + gap * CGFloat(tagSizes.count)
      let minTitle: CGFloat = min(avail, 72)
      let naturalTitle = ceil(titleLabel.fittingSize.width)
      let titleW = min(naturalTitle, max(minTitle, avail - tagsTotal))
      titleLabel.frame = NSRect(x: x, y: topY, width: titleW, height: topH)
      var tx = x + titleW + gap
      for (badge, s) in zip(groupBadgeViews, tagSizes) {
        let remain = max(0, w - rightReserve - tx)
        if remain < 20 {
          badge.isHidden = true
        } else {
          badge.isHidden = false
          let bw = min(s.width, remain)
          badge.frame = NSRect(x: tx, y: topY + floor((topH - s.height) / 2), width: bw, height: s.height)
          tx += bw + gap
        }
      }
    }

    var metaW = w
    if let badge = certBadge, !badge.isHidden {
      let s = badge.fittingSize
      let metaNatural = ceil(metaLabel.fittingSize.width)
      let clampedMetaW = min(metaNatural, max(0, w - s.width - gap))
      metaLabel.frame = NSRect(x: 0, y: botY, width: clampedMetaW, height: botH)
      badge.frame = NSRect(
        x: clampedMetaW + gap, y: botY + floor((botH - s.height) / 2),
        width: min(s.width, max(0, w - clampedMetaW - gap)), height: s.height)
      metaW = 0
    }
    if metaW > 0 {
      metaLabel.frame = NSRect(x: 0, y: botY, width: metaW, height: botH)
    }
  }
}

public struct PaxRouteFeatureBadge: Equatable {
  public let title: String
  public let tone: PaxFeatureTag.Tone
  public let tooltip: String?
  public init(title: String, tone: PaxFeatureTag.Tone, tooltip: String? = nil) {
    self.title = title
    self.tone = tone
    self.tooltip = tooltip
  }
}

/// Zero-constraint reusable CF/Chain/IPv4/IPv6 feature tag cell for PaxRouteTable column 2.
@MainActor
final class PaxRouteFeatureCell: NSView {
  private var cfBadge: PaxFeatureTag?
  private var cfText = ""
  private var chainBadge: PaxFeatureTag?
  private var chainText = ""
  private var ipBadgeViews: [PaxFeatureTag] = []
  private var ipBadgeValues: [PaxRouteFeatureBadge] = []

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Routes.rowHeight - 10)
  }

  init() { super.init(frame: .zero) }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    cf: String?, chainLabel: String?, ipBadges: [PaxRouteFeatureBadge] = [],
    emptyTooltip: String? = nil
  ) {
    toolTip = emptyTooltip
    var dirty = false
    if let cf {
      if cfBadge == nil || cfText != cf {
        cfBadge?.removeFromSuperview()
        let badge = PaxFeatureTag(cf, symbol: "cloud", tone: .blue)
        addSubview(badge)
        cfBadge = badge
        cfText = cf
        dirty = true
      }
      if cfBadge?.isHidden == true {
        cfBadge?.isHidden = false
        dirty = true
      }
    } else if let badge = cfBadge, !badge.isHidden {
      badge.isHidden = true
      dirty = true
    }

    if let chainLabel {
      if chainBadge == nil || chainText != chainLabel {
        chainBadge?.removeFromSuperview()
        let badge = PaxFeatureTag(chainLabel, symbol: "network", tone: .purple)
        addSubview(badge)
        chainBadge = badge
        chainText = chainLabel
        dirty = true
      }
      if chainBadge?.isHidden == true {
        chainBadge?.isHidden = false
        dirty = true
      }
    } else if let badge = chainBadge, !badge.isHidden {
      badge.isHidden = true
      dirty = true
    }

    if ipBadgeValues != ipBadges {
      ipBadgeViews.forEach { $0.removeFromSuperview() }
      ipBadgeViews = ipBadges.map { item in
        let badge = PaxFeatureTag(item.title, tone: item.tone)
        badge.toolTip = item.tooltip
        addSubview(badge)
        return badge
      }
      ipBadgeValues = ipBadges
      dirty = true
    }

    if dirty { needsLayout = true }
  }

  override func layout() {
    super.layout()
    let visible: [NSView] = ([cfBadge, chainBadge].compactMap { badge in
      guard let badge, !badge.isHidden else { return nil }
      return badge
    }) + ipBadgeViews
    guard !visible.isEmpty else { return }
    let gap = PaxTheme.Spacing.xs
    let maxW = max(1, bounds.width)
    var rows: [[(NSView, NSSize)]] = []
    var rowW: CGFloat = 0
    for view in visible {
      let raw = view.fittingSize
      let size = NSSize(width: min(maxW, raw.width), height: raw.height)
      if rows.isEmpty || rowW + gap + size.width > maxW {
        rows.append([(view, size)])
        rowW = size.width
      } else {
        rows[rows.count - 1].append((view, size))
        rowW += gap + size.width
      }
    }
    let rowHeights = rows.map { $0.map(\.1.height).max() ?? 0 }
    let totalH = rowHeights.reduce(0, +) + gap * CGFloat(max(0, rows.count - 1))
    var y = max(0, floor((bounds.height - totalH) / 2))
    for (row, rH) in zip(rows, rowHeights) {
      var x: CGFloat = 0
      for (view, size) in row {
        view.frame = NSRect(x: x, y: y + floor((rH - size.height) / 2), width: size.width, height: size.height)
        x += size.width + gap
      }
      y += rH + gap
    }
  }
}

/// Full-width virtualized zero-constraint section header row for grouped routes in PaxRouteTable.
@MainActor
final class PaxRouteSectionHeaderRow: NSView {
  private let iconView = NSImageView()
  private let titleLabel = PaxText.label("", font: NSFont.systemFont(ofSize: 13.5, weight: .semibold))
  private let countLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let barTrack = NSView()
  private let barFill = NSView()
  private let quotaLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let refreshBtn = PaxRouteButton("刷新", symbol: "arrow.clockwise", style: .quiet)
  private let menuBtn = PaxRouteButton("", symbol: "ellipsis", style: .quiet)
  private let bottomDivider = NSView()
  private var barFraction: Double = 0
  private var onRefresh: ((NSView) -> Void)?
  private var onMenu: ((NSView) -> Void)?

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: 46)
  }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = PaxTheme.Table.headerFill.cgColor
    layer?.cornerRadius = 6
    barTrack.wantsLayer = true
    barTrack.layer?.cornerRadius = 2.5
    barTrack.layer?.backgroundColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.18).cgColor
    barFill.wantsLayer = true
    barFill.layer?.cornerRadius = 2.5
    barTrack.addSubview(barFill)

    iconView.contentTintColor = .secondaryLabelColor
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    quotaLabel.lineBreakMode = .byTruncatingTail
    quotaLabel.maximumNumberOfLines = 1
    refreshBtn.target = self
    refreshBtn.action = #selector(refreshClicked)
    refreshBtn.showsDisclosure = true
    menuBtn.imagePosition = .imageOnly
    menuBtn.target = self
    menuBtn.action = #selector(menuClicked)

    for v: NSView in [iconView, titleLabel, countLabel, barTrack, quotaLabel, refreshBtn, menuBtn, bottomDivider] {
      addSubview(v)
    }
    bottomDivider.wantsLayer = true
    refreshAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }

  private func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = PaxTheme.Table.headerFill.cgColor
      bottomDivider.layer?.backgroundColor = PaxTheme.Table.line.cgColor
    }
  }

  func apply(
    _ header: PaxRouteTable.SectionHeader, onRefresh: ((NSView) -> Void)?,
    onMenu: ((NSView) -> Void)? = nil
  ) {
    iconView.image = PaxRouteIcon.image(header.symbol, size: 13)
    titleLabel.stringValue = header.title
    countLabel.stringValue = header.countText
    quotaLabel.stringValue = header.quotaText
    quotaLabel.isHidden = header.quotaText.isEmpty
    barTrack.isHidden = !header.showsBar
    barFraction = header.barFraction
    if header.showsBar {
      barFill.layer?.backgroundColor = header.barTone.cgColor
    }
    refreshBtn.isHidden = !header.showsRefresh
    if header.showsRefresh { refreshBtn.title = header.refreshTitle }
    menuBtn.isHidden = !header.showsMenu
    if header.showsMenu {
      menuBtn.setAccessibilityLabel(header.menuAccessibilityLabel)
      menuBtn.setAccessibilityIdentifier("section-menu-\(header.id)")
      menuBtn.toolTip = header.menuAccessibilityLabel
    }
    self.onRefresh = onRefresh
    self.onMenu = onMenu
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let padX: CGFloat = 10
    let midY = floor(h / 2)

    // Right group (menu button, refresh button, quota text, quota bar) laid out right-to-left
    var rightX = w - padX
    if !menuBtn.isHidden {
      let s = menuBtn.fittingSize
      rightX -= s.width
      menuBtn.frame = NSRect(x: rightX, y: floor((h - s.height) / 2), width: s.width, height: s.height)
      rightX -= 4
    }
    if !refreshBtn.isHidden {
      let s = refreshBtn.fittingSize
      rightX -= s.width
      refreshBtn.frame = NSRect(x: rightX, y: floor((h - s.height) / 2), width: s.width, height: s.height)
      rightX -= 8
    }
    if !quotaLabel.isHidden {
      let s = quotaLabel.fittingSize
      let qw = min(ceil(s.width), max(0, rightX - padX - 160))
      rightX -= qw
      quotaLabel.frame = NSRect(x: rightX, y: floor((h - s.height) / 2), width: qw, height: s.height)
      rightX -= 8
    }
    if !barTrack.isHidden {
      let bw: CGFloat = 56
      let bh: CGFloat = 5
      rightX -= bw
      barTrack.frame = NSRect(x: rightX, y: midY - floor(bh / 2), width: bw, height: bh)
      let fw = max(barFraction > 0 ? 3 : 0, round(bw * CGFloat(barFraction)))
      barFill.frame = NSRect(x: 0, y: 0, width: fw, height: bh)
      rightX -= 10
    }

    // Left group (icon, title, count)
    var x = padX
    let iconSize: CGFloat = 14
    iconView.frame = NSRect(x: x, y: midY - iconSize / 2, width: iconSize, height: iconSize)
    x += iconSize + 6
    let countSize = countLabel.fittingSize
    let countW = ceil(countSize.width)
    let titleSize = titleLabel.fittingSize
    let maxTitleW = max(0, rightX - x - countW - 8)
    let titleW = min(ceil(titleSize.width), maxTitleW)
    titleLabel.frame = NSRect(x: x, y: floor((h - titleSize.height) / 2), width: titleW, height: titleSize.height)
    x += titleW + 6
    countLabel.frame = NSRect(x: x, y: floor((h - countSize.height) / 2), width: countW, height: countSize.height)
    let lineH = PaxTheme.Layout.cardBorder
    bottomDivider.frame = NSRect(x: 0, y: h - lineH, width: w, height: lineH)
  }

  @objc private func refreshClicked() { onRefresh?(refreshBtn) }
  @objc private func menuClicked() { onMenu?(menuBtn) }
}

/// Zero-constraint reusable value+caption cell for PaxRouteTable columns 0, 3, 4, 5.
@MainActor
final class PaxRouteValueCell: NSView {
  private let value = PaxAnimatedMetricLabel(
    font: PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont), alignment: .center)
  private let caption = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private var lastRowID: String?
  private var lastText = ""
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    let vh = ceil(value.fittingSize.height)
    if caption.isHidden {
      return NSSize(width: NSView.noIntrinsicMetric, height: max(20, vh))
    }
    let ch = ceil(caption.fittingSize.height)
    return NSSize(width: NSView.noIntrinsicMetric, height: max(34, vh + PaxTheme.Spacing.xs + ch))
  }
  init() {
    super.init(frame: .zero)
    for label in [value, caption] as [NSTextField] {
      label.alignment = .center
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      addSubview(label)
    }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func layout() {
    super.layout()
    let w = bounds.width
    let vh = max(16, ceil(value.fittingSize.height))
    if caption.isHidden {
      value.frame = NSRect(x: 0, y: max(0, floor((bounds.height - vh) / 2)), width: w, height: vh)
    } else {
      let ch = max(13, ceil(caption.fittingSize.height))
      let gap = PaxTheme.Spacing.xs
      let total = vh + gap + ch
      let top = max(0, floor((bounds.height - total) / 2))
      value.frame = NSRect(x: 0, y: top, width: w, height: vh)
      caption.frame = NSRect(x: 0, y: top + vh + gap, width: w, height: ch)
    }
  }
  func apply(
    rowID: String = "", text: String, caption: String, font: NSFont, color: NSColor,
    toolTip: String?, animateLatency: Bool = false
  ) {
    let sameRow = !rowID.isEmpty && lastRowID == rowID
    lastRowID = rowID
    var metricsChanged = false
    if value.font != font {
      value.font = font
      metricsChanged = true
    }
    if lastText != text {
      lastText = text
      if animateLatency, text.hasSuffix(" ms"),
        let ms = Double(text.dropLast(3).trimmingCharacters(in: .whitespaces)), ms.isFinite
      {
        value.valueFormatter = { "\(Int($0.rounded())) ms" }
        _ = value.setNumericValue(ms, fallback: text, animated: sameRow)
      } else {
        _ = value.setNumericValue(nil, fallback: text, animated: false)
      }
      metricsChanged = true
    }
    if value.textColor != color { value.textColor = color }
    if self.caption.stringValue != caption {
      self.caption.stringValue = caption
      metricsChanged = true
    }
    let hideCaption = caption.isEmpty
    if self.caption.isHidden != hideCaption {
      self.caption.isHidden = hideCaption
      metricsChanged = true
    }
    if metricsChanged {
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
    self.toolTip = toolTip
  }
}
