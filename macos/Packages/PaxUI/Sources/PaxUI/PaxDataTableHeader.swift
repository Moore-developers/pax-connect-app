import AppKit
import QuartzCore

/// 数据表表头：纯 CALayer 背景与边线 + 轻量列子视图，彻底消除 16-bit RGhA 整宽表头 IOSurface，
/// 同时完整保留 NSTableHeaderView 原生列排序点击、拖拽、tooltip 与 VoiceOver 无障碍。
final class PaxDataHeader: NSTableHeaderView {
  var topBorder = false { didSet { needsDisplay = true } }
  var fill = PaxTheme.Table.headerFill { didSet { needsDisplay = true } }
  var height = PaxTheme.Table.header

  private let topLine = CALayer()
  private let bottomLine = CALayer()
  private var columnViews: [PaxDataHeaderColumnView] = []

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    topLine.zPosition = 2
    bottomLine.zPosition = 2
    layer?.addSublayer(topLine)
    layer?.addSublayer(bottomLine)
  }

  @available(*, unavailable) required init(coder: NSCoder) { fatalError("代码构建") }

  override var wantsUpdateLayer: Bool { true }

  override func setFrameSize(_ newSize: NSSize) {
    let changed = frame.size != newSize
    super.setFrameSize(newSize)
    if changed {
      needsLayout = true
      needsDisplay = true
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { syncHeader() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    syncHeader()
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: height)
  }

  override func layout() {
    super.layout()
    syncHeader()
  }

  override func updateLayer() {
    syncHeader()
  }

  private func syncHeader() {
    let appearance = window?.effectiveAppearance ?? effectiveAppearance
    appearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer?.backgroundColor = fill.cgColor
      let borderH = PaxTheme.Layout.cardBorder
      let edgeColor = PaxTheme.Routes.edge.cgColor
      topLine.isHidden = !topBorder
      topLine.backgroundColor = edgeColor
      topLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: borderH)
      bottomLine.backgroundColor = edgeColor
      bottomLine.frame = NSRect(
        x: 0, y: bounds.height - borderH, width: bounds.width, height: borderH)
      CATransaction.commit()

      let columns = tableView?.tableColumns ?? []
      while columnViews.count < columns.count {
        let item = PaxDataHeaderColumnView()
        addSubview(item)
        columnViews.append(item)
      }
      while columnViews.count > columns.count {
        columnViews.removeLast().removeFromSuperview()
      }
      for (index, column) in columns.enumerated() {
        let view = columnViews[index]
        let rect = headerRect(ofColumn: index)
        view.frame = rect
        view.apply(cell: column.headerCell)
      }
    }
  }
}

private final class PaxDataHeaderColumnView: NSView {
  private let symbolView = NSImageView()
  private let titleLabel = PaxText.label("", font: PaxTheme.Typography.caption())
  private let sortView = NSImageView()

  override var isFlipped: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(false)
    symbolView.imageScaling = .scaleProportionallyDown
    symbolView.isHidden = true
    sortView.imageScaling = .scaleProportionallyDown
    sortView.isHidden = true
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    titleLabel.drawsBackground = false
    titleLabel.textColor = PaxTheme.Table.muted
    addSubview(symbolView)
    addSubview(titleLabel)
    addSubview(sortView)
  }

  @available(*, unavailable) required init(coder: NSCoder) { fatalError("代码构建") }

  /// 点击、拖拽与 tooltip 全部透传给宿主 `NSTableHeaderView`。
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func apply(cell: NSTableHeaderCell) {
    let headerCell = cell as? PaxDataHeaderCell
    let config = headerCell?.config
    let alignment = config?.alignment ?? cell.alignment
    let inset = config?.inset ?? PaxTheme.Table.inset
    let symbol = headerCell?.symbol
    let sortImage = cell.image
    let title = sortImage == nil ? cell.stringValue : String(cell.stringValue.dropLast(2))

    let muted = PaxTheme.Table.muted
    if titleLabel.stringValue != title { titleLabel.stringValue = title }
    titleLabel.textColor = muted
    let measured =
      titleLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 1_000))
      ?? titleLabel.intrinsicContentSize
    let glyph = symbol == nil ? 0 : PaxTheme.Control.navigationIcon
    let gap = glyph > 0 ? PaxTheme.Spacing.xs : 0
    let sortGlyph = sortImage == nil ? 0 : PaxTheme.Control.navigationIcon
    let sortGap = sortGlyph > 0 ? PaxTheme.Spacing.xs : 0
    let padding =
      PaxTheme.Spacing.xs
      + (alignment == .center ? PaxTheme.Spacing.xs : inset)
    let decorations = glyph + gap + sortGlyph + sortGap
    let textWidth = min(ceil(measured.width) + 2, max(0, bounds.width - padding - decorations))
    let totalWidth = textWidth + decorations

    guard totalWidth + padding <= bounds.width, bounds.height > 0 else {
      symbolView.isHidden = true
      titleLabel.isHidden = true
      sortView.isHidden = true
      return
    }

    let x: CGFloat =
      alignment == .center
      ? bounds.midX - totalWidth / 2
      : alignment == .right ? bounds.maxX - inset - totalWidth : bounds.minX + inset

    if let symbol, let img = PaxRouteIcon.image(symbol, size: glyph) {
      symbolView.isHidden = false
      symbolView.image = img
      symbolView.contentTintColor = muted
      symbolView.frame = NSRect(x: x, y: bounds.midY - glyph / 2, width: glyph, height: glyph)
    } else {
      symbolView.isHidden = true
    }

    titleLabel.isHidden = title.isEmpty
    let textH = ceil(measured.height)
    titleLabel.frame = NSRect(
      x: x + glyph + gap, y: bounds.midY - textH / 2, width: textWidth, height: textH)

    if let sortImage {
      sortView.isHidden = false
      sortView.image = sortImage
      sortView.contentTintColor = muted
      sortView.frame = NSRect(
        x: x + glyph + gap + textWidth + sortGap, y: bounds.midY - sortGlyph / 2,
        width: sortGlyph, height: sortGlyph)
    } else {
      sortView.isHidden = true
    }
  }
}

final class PaxDataHeaderCell: NSTableHeaderCell {
  let config: PaxDataTable.Column
  var symbol: String?
  init(_ config: PaxDataTable.Column) {
    self.config = config
    symbol = config.symbol
    super.init(textCell: config.title)
    alignment = config.alignment
  }
  @available(*, unavailable) required init(coder: NSCoder) { fatalError("代码构建") }
}
