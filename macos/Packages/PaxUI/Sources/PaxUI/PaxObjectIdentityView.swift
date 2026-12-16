import AppKit

/// 对象行共享图标和名称布局；名称可为标签或按钮，不认识对象目录或业务 Store。
@MainActor public final class PaxObjectIdentityView: NSView {
  private let icon: NSImageView
  private var assignedImage: NSImage
  private let content: NSView
  private var iconSize: CGFloat
  private let gap: CGFloat
  private let circularIcon: Bool
  private var appliedCircular: Bool?
  private var appliedShadowSize: CGFloat = -1
  public init(
    image: NSImage, content: NSView, iconSize: CGFloat = 20,
    gap: CGFloat = PaxTheme.Spacing.tight, tint: NSColor? = nil,
    circularIcon: Bool = false
  ) {
    assignedImage = image
    icon = NSImageView(image: PaxImageInk.normalized(image))
    self.content = content
    self.iconSize = iconSize
    self.gap = gap
    self.circularIcon = circularIcon
    super.init(frame: .zero)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.wantsLayer = true
    applyIconShape(for: image)
    icon.contentTintColor = image.isTemplate ? tint : nil
    addSubview(icon)
    addSubview(content)
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  public func setImage(_ image: NSImage) {
    guard image !== assignedImage else { return }
    assignedImage = image
    icon.image = PaxImageInk.normalized(image)
    icon.contentTintColor = image.isTemplate ? PaxTheme.Color.textSecondary : nil
    applyIconShape(for: image)
  }
  public func update(
    image: NSImage, iconSize: CGFloat, tint: NSColor?,
    title: String? = nil, textColor: NSColor? = nil
  ) {
    if image !== assignedImage {
      assignedImage = image
      icon.image = PaxImageInk.normalized(image)
    }
    let targetTint = image.isTemplate ? tint : nil
    if icon.contentTintColor != targetTint { icon.contentTintColor = targetTint }
    if self.iconSize != iconSize {
      self.iconSize = iconSize
      needsLayout = true
    }
    applyIconShape(for: image)
    if let label = content as? NSTextField {
      if let title {
        if label.stringValue != title { label.stringValue = title }
        if label.toolTip != title { label.toolTip = title }
      }
      if let textColor, label.textColor != textColor { label.textColor = textColor }
    }
  }
  private func applyIconShape(for image: NSImage) {
    guard let layer = icon.layer else { return }
    let useCircular = circularIcon && !image.isTemplate
    if appliedCircular == useCircular && (useCircular || appliedShadowSize == iconSize) {
      return
    }
    appliedCircular = useCircular
    if useCircular {
      layer.cornerRadius = iconSize * 0.5
      layer.masksToBounds = true
      layer.shadowOpacity = 0
      layer.shadowPath = nil
      appliedShadowSize = -1
    } else {
      layer.cornerRadius = 0
      layer.masksToBounds = false
      layer.shadowColor = PaxTheme.Color.text.cgColor
      layer.shadowOpacity = PaxTheme.Dashboard.objectShadowOpacity
      layer.shadowRadius = PaxTheme.Dashboard.objectShadowRadius
      layer.shadowOffset = PaxTheme.Dashboard.objectShadowOffset
      layer.shadowPath = CGPath(
        roundedRect: CGRect(x: 0, y: 0, width: iconSize, height: iconSize),
        cornerWidth: iconSize * 0.22, cornerHeight: iconSize * 0.22, transform: nil)
      appliedShadowSize = iconSize
    }
  }
  public override var isFlipped: Bool { true }
  public override var intrinsicContentSize: NSSize {
    NSSize(
      width: iconSize + gap + max(0, content.intrinsicContentSize.width),
      height: max(iconSize, content.intrinsicContentSize.height))
  }
  public override func layout() {
    super.layout()
    icon.frame = NSRect(x: 0, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
    if circularIcon && !assignedImage.isTemplate {
      icon.layer?.cornerRadius = iconSize * 0.5
    }
    let height = max(0, content.intrinsicContentSize.height)
    content.frame = NSRect(
      x: iconSize + gap, y: (bounds.height - height) / 2,
      width: max(0, bounds.width - iconSize - gap), height: height)
  }
}
