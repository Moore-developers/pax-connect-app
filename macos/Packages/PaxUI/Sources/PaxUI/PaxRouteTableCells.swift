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
    let titleW = max(0, w - x - rightReserve)
    titleLabel.frame = NSRect(x: x, y: topY, width: titleW, height: topH)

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

/// Zero-constraint reusable CF/Chain feature tag cell for PaxRouteTable column 2.
@MainActor
final class PaxRouteFeatureCell: NSView {
  private var cfBadge: PaxFeatureTag?
  private var cfText = ""
  private var chainBadge: PaxFeatureTag?
  private var chainText = ""

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Routes.rowHeight - 10)
  }

  init() { super.init(frame: .zero) }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(cf: String?, chainLabel: String?) {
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

    if dirty { needsLayout = true }
  }

  override func layout() {
    super.layout()
    let visible: [NSView] = [cfBadge, chainBadge].compactMap { badge in
      guard let badge, !badge.isHidden else { return nil }
      return badge
    }
    guard !visible.isEmpty else { return }
    let gap = PaxTheme.Spacing.xs
    let sizes = visible.map(\.fittingSize)
    let totalH = sizes.reduce(0) { $0 + $1.height } + gap * CGFloat(max(0, visible.count - 1))
    var y = max(0, floor((bounds.height - totalH) / 2))
    for (view, size) in zip(visible, sizes) {
      view.frame = NSRect(x: 0, y: y, width: min(bounds.width, size.width), height: size.height)
      y += size.height + gap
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
  private let bottomDivider = NSView()
  private var barFraction: Double = 0
  private var onRefresh: (() -> Void)?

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

    for v: NSView in [iconView, titleLabel, countLabel, barTrack, quotaLabel, refreshBtn, bottomDivider] {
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

  func apply(_ header: PaxRouteTable.SectionHeader, onRefresh: (() -> Void)?) {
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
    self.onRefresh = onRefresh
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let padX: CGFloat = 10
    let midY = floor(h / 2)

    // Right group (refresh button, quota text, quota bar) laid out right-to-left
    var rightX = w - padX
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

  @objc private func refreshClicked() { onRefresh?() }
}

/// Zero-constraint, zero-allocation reusable today-usage cell for PaxRouteTable column 6.
@MainActor
final class PaxRouteUsageCell: NSView {
  private let upLabel = PaxText.label("", font: PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont))
  private let downLabel = PaxText.label("", font: PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont))
  private let warnLabel = PaxText.label("", font: PaxTheme.Typography.caption())

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Routes.rowHeight - 10)
  }

  init() {
    super.init(frame: .zero)
    for label in [upLabel, downLabel, warnLabel] {
      label.alignment = .center
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      addSubview(label)
    }
    upLabel.textColor = PaxTheme.DashboardColor.amber
    downLabel.textColor = PaxTheme.DashboardColor.green
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(_ item: PaxRouteTableRow) {
    var dirty = false
    let upText = "↑ " + item.uploadText
    let downText = "↓ " + item.downloadText
    if upLabel.stringValue != upText {
      upLabel.stringValue = upText
      dirty = true
    }
    if downLabel.stringValue != downText {
      downLabel.stringValue = downText
      dirty = true
    }
    let upColor = item.upload > 0 ? PaxTheme.DashboardColor.amber : PaxTheme.Routes.muted
    let downColor = item.download > 0 ? PaxTheme.DashboardColor.green : PaxTheme.Routes.muted
    if upLabel.textColor != upColor { upLabel.textColor = upColor }
    if downLabel.textColor != downColor { downLabel.textColor = downColor }

    if let warning = item.usageWarning, !warning.isEmpty {
      if warnLabel.stringValue != warning {
        warnLabel.stringValue = warning
        dirty = true
      }
      let wc = item.usageWarningCritical ? PaxTheme.Color.error : PaxTheme.Color.warning
      if warnLabel.textColor != wc { warnLabel.textColor = wc }
      if warnLabel.isHidden {
        warnLabel.isHidden = false
        dirty = true
      }
    } else if !warnLabel.isHidden {
      warnLabel.isHidden = true
      dirty = true
    }
    if dirty { needsLayout = true }
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let upW = ceil(upLabel.fittingSize.width)
    let downW = ceil(downLabel.fittingSize.width)
    let lineH = max(15, ceil(upLabel.fittingSize.height))
    let gap: CGFloat = 8
    let stacked = (upW + gap + downW) > w
    let hasWarn = !warnLabel.isHidden
    let warnH = hasWarn ? max(13, ceil(warnLabel.fittingSize.height)) : 0
    let vGap = PaxTheme.Spacing.xs

    if !stacked {
      let totalH = lineH + (hasWarn ? vGap + warnH : 0)
      let y = max(0, floor((h - totalH) / 2))
      let pairW = upW + gap + downW
      let startX = max(0, floor((w - pairW) / 2))
      upLabel.frame = NSRect(x: startX, y: y, width: upW, height: lineH)
      downLabel.frame = NSRect(x: startX + upW + gap, y: y, width: downW, height: lineH)
      if hasWarn {
        warnLabel.frame = NSRect(x: 0, y: y + lineH + vGap, width: w, height: warnH)
      }
    } else {
      let totalH = lineH * 2 + (hasWarn ? vGap + warnH : 0)
      let y = max(0, floor((h - totalH) / 2))
      upLabel.frame = NSRect(x: 0, y: y, width: w, height: lineH)
      downLabel.frame = NSRect(x: 0, y: y + lineH, width: w, height: lineH)
      if hasWarn {
        warnLabel.frame = NSRect(x: 0, y: y + lineH * 2 + vGap, width: w, height: warnH)
      }
    }
  }
}

/// Zero-constraint reusable value+caption cell for PaxRouteTable columns 0, 3, 4, 5.
@MainActor
final class PaxRouteValueCell: NSView {
  private let value = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: PaxTheme.Routes.bodyFont))
  private let caption = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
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
    for label in [value, caption] {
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
  func apply(text: String, caption: String, font: NSFont, color: NSColor, toolTip: String?) {
    var metricsChanged = false
    if value.stringValue != text {
      value.stringValue = text
      metricsChanged = true
    }
    if value.font != font {
      value.font = font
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
