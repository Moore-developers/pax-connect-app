import AppKit

/// Zero-constraint reusable today-usage cell for `PaxRouteTable` column 6:
/// embeds the shared `PaxTransferView` gradient proportion bar and optional quota warning.
@MainActor
final class PaxRouteUsageCell: NSView {
  private let transferView = PaxTransferView(
    uploadText: "—", downloadText: "—", upload: 0, download: 0,
    tooltip: nil, accessibilityReadout: nil, stacksWhenNarrow: false)
  private let warnLabel = PaxText.label("", font: PaxTheme.Typography.caption())

  private var lastRouteID: String?
  private var knownValues = false

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: PaxTheme.Routes.rowHeight - 10)
  }

  init() {
    super.init(frame: .zero)
    addSubview(transferView)
    warnLabel.lineBreakMode = .byTruncatingTail
    warnLabel.maximumNumberOfLines = 1
    warnLabel.alignment = .center
    warnLabel.isHidden = true
    addSubview(warnLabel)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(_ item: PaxRouteTableRow) {
    let sameRoute = lastRouteID == item.id
    lastRouteID = item.id
    let known = item.uploadText != "—" || item.downloadText != "—"
    let shouldAnimate = sameRoute && known && knownValues
    knownValues = known

    transferView.update(
      uploadText: item.uploadText, downloadText: item.downloadText,
      upload: item.upload, download: item.download,
      tooltip: nil, accessibilityReadout: nil, animated: shouldAnimate)

    var dirty = false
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
    guard w > 0, h > 0 else { return }

    let transferH = min(h, transferView.contentHeight(for: w))
    let hasWarn = !warnLabel.isHidden
    let warnH = hasWarn ? max(12, ceil(warnLabel.fittingSize.height)) : 0
    let warnGap: CGFloat = hasWarn ? 2 : 0
    let totalH = transferH + warnGap + warnH
    let topY = max(0, floor((h - totalH) / 2))

    transferView.frame = NSRect(x: 0, y: topY, width: w, height: transferH)
    if hasWarn {
      warnLabel.frame = NSRect(x: 0, y: topY + transferH + warnGap, width: w, height: warnH)
    }
  }
}
