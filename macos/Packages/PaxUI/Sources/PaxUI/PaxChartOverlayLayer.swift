import AppKit
import QuartzCore

/// Reusable GPU hover overlay controller shared by `PaxStackedChart`, `PaxTimeSeriesChart`,
/// and future charts. Hover updates mutate only `CALayer` geometry/visibility inside
/// `CATransaction.setDisableActions(true)`, triggering zero `draw(_:)` passes.
@MainActor
public final class PaxChartOverlayLayer {
  public let layer = CALayer()
  private let highlightBar = CALayer()
  private let crosshairLine = CALayer()
  private var dots: [(halo: CALayer, core: CALayer)] = []

  public init() {
    layer.zPosition = 50
    highlightBar.isHidden = true
    crosshairLine.isHidden = true
    layer.addSublayer(highlightBar)
    layer.addSublayer(crosshairLine)
  }

  public var frame: CGRect {
    get { layer.frame }
    set { layer.frame = newValue }
  }

  public func hideAll() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    highlightBar.isHidden = true
    crosshairLine.isHidden = true
    for dot in dots {
      dot.halo.isHidden = true
      dot.core.isHidden = true
    }
    CATransaction.commit()
  }

  public func showHighlightBar(_ rect: CGRect, color: CGColor) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    highlightBar.frame = rect
    highlightBar.backgroundColor = color
    highlightBar.isHidden = false
    crosshairLine.isHidden = true
    for dot in dots {
      dot.halo.isHidden = true
      dot.core.isHidden = true
    }
    CATransaction.commit()
  }

  public func showSelection(
    crosshairX: CGFloat?, plotMinY: CGFloat, plotHeight: CGFloat, crosshairColor: CGColor?,
    points: [(center: CGPoint, color: CGColor)],
    haloRadius: CGFloat, coreRadius: CGFloat, haloColor: CGColor
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    highlightBar.isHidden = true
    if let x = crosshairX, let crosshairColor {
      crosshairLine.frame = CGRect(x: x - 0.5, y: plotMinY, width: 1, height: plotHeight)
      crosshairLine.backgroundColor = crosshairColor
      crosshairLine.isHidden = false
    } else {
      crosshairLine.isHidden = true
    }
    while dots.count < points.count {
      let halo = CALayer()
      let core = CALayer()
      layer.addSublayer(halo)
      layer.addSublayer(core)
      dots.append((halo, core))
    }
    let haloDiameter = (coreRadius + haloRadius) * 2
    let coreDiameter = coreRadius * 2
    for (index, item) in points.enumerated() {
      let slot = dots[index]
      let wasVisible = !slot.core.isHidden
      let nextHalo = CGRect(
        x: item.center.x - haloDiameter / 2, y: item.center.y - haloDiameter / 2,
        width: haloDiameter, height: haloDiameter)
      let nextCore = CGRect(
        x: item.center.x - coreDiameter / 2, y: item.center.y - coreDiameter / 2,
        width: coreDiameter, height: coreDiameter)
      if wasVisible {
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        for (dotLayer, nextRect) in [(slot.halo, nextHalo), (slot.core, nextCore)] {
          let prev = dotLayer.presentation()?.position ?? dotLayer.position
          let next = CGPoint(x: nextRect.midX, y: nextRect.midY)
          if prev != next {
            let anim = CABasicAnimation(keyPath: "position")
            anim.fromValue = NSValue(point: prev)
            anim.toValue = NSValue(point: next)
            anim.duration = 0.08
            anim.timingFunction = timing
            dotLayer.add(anim, forKey: "glide")
          }
        }
      } else {
        slot.halo.removeAllAnimations()
        slot.core.removeAllAnimations()
      }
      slot.halo.frame = nextHalo
      slot.halo.cornerRadius = haloDiameter / 2
      slot.halo.backgroundColor = haloColor
      slot.halo.isHidden = false

      slot.core.frame = nextCore
      slot.core.cornerRadius = coreDiameter / 2
      slot.core.backgroundColor = item.color
      slot.core.isHidden = false
    }
    for index in points.count..<dots.count {
      dots[index].halo.isHidden = true
      dots[index].core.isHidden = true
    }
    CATransaction.commit()
  }
}
