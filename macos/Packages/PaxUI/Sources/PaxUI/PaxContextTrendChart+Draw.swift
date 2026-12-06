import AppKit

extension PaxContextTrendChart {
  func drawDanger(_ g: Geometry) {
    guard let danger = content.danger, danger.start < g.tokens.max else { return }
    let y = g.tokenY(danger.start)
    danger.color.withAlphaComponent(0.07).setFill()
    NSRect(x: g.left, y: g.top1, width: g.right - g.left, height: y - g.top1).fill()
  }

  func drawGrid(_ g: Geometry) {
    let grid = PaxTheme.Chart.analysisGrid
    for value in g.tokens.ticks {
      let y = g.tokenY(value)
      stroke(.init(x: g.left, y: y), .init(x: g.right, y: y), color: grid)
      drawText(
        tokenFormat(value), x: g.left - 6, centerY: y, align: .right)
    }
    for value in g.costs.ticks.dropFirst() {
      let y = g.costY(value)
      stroke(.init(x: g.left, y: y), .init(x: g.right, y: y), color: grid)
      drawText(costFormat(value), x: g.left - 6, centerY: y, align: .right)
    }
    drawText(tokenTitle, x: g.left + 4, centerY: g.top1 + 8)
    drawText(costTitle, x: g.left + 4, centerY: g.top2 + 8)
  }

  /// Downsample very dense runs to ~1.5pt horizontal buckets while preserving peaks and endpoints.
  private func sampledRun(_ run: [Int], width: CGFloat) -> [Int] {
    let maxBuckets = max(240, Int(width / 1.5))
    guard run.count > maxBuckets * 2 else { return run }
    var out: [Int] = []
    out.reserveCapacity(maxBuckets * 2 + 2)
    out.append(run[0])
    let innerCount = run.count - 2
    for b in 0..<maxBuckets {
      let lo = 1 + (b * innerCount) / maxBuckets
      let hi = 1 + ((b + 1) * innerCount) / maxBuckets
      guard lo < hi else { continue }
      var minIdx = run[lo]
      var maxIdx = run[lo]
      var minVal = stack(at: minIdx)?.last ?? 0
      var maxVal = minVal
      for pos in (lo + 1)..<hi {
        let idx = run[pos]
        let val = stack(at: idx)?.last ?? 0
        if val < minVal {
          minVal = val
          minIdx = idx
        }
        if val > maxVal {
          maxVal = val
          maxIdx = idx
        }
      }
      if minIdx == maxIdx {
        out.append(maxIdx)
      } else if minIdx < maxIdx {
        out.append(minIdx)
        out.append(maxIdx)
      } else {
        out.append(maxIdx)
        out.append(minIdx)
      }
    }
    out.append(run[run.count - 1])
    return out
  }

  /// Each layer is a 14% fill with a 2pt top line on its cumulative height; every unbroken run
  /// of requests is one smooth curve and a lone request is a dot.
  func drawLayers(_ g: Geometry) {
    let height = g.bottom1 - g.top1
    let plotWidth = max(1, g.right - g.left)
    var strokes: [(NSBezierPath, NSColor)] = []
    for rawRun in runs() {
      let run = sampledRun(rawRun, width: plotWidth)
      var lower = run.map { NSPoint(x: g.x($0), y: g.bottom1) }
      for layer in content.layers {
        let upper = run.enumerated().map { offset, index in
          NSPoint(
            x: lower[offset].x,
            y: lower[offset].y - CGFloat((layer.values[index] ?? 0) / g.tokens.max) * height)
        }
        defer { lower = upper }
        guard run.count > 1 else {
          layer.color.setFill()
          let at = upper[0]
          NSBezierPath(ovalIn: .init(x: at.x - 2.5, y: at.y - 2.5, width: 5, height: 5)).fill()
          continue
        }
        let boundary = PaxChartPlot.path(through: upper, above: lower)
        let area = NSBezierPath()
        area.append(boundary)
        if let last = lower.last { area.line(to: last) }
        PaxChartPlot.appendSmooth(to: area, through: lower, reversed: true)
        area.close()
        layer.color.withAlphaComponent(0.14).setFill()
        area.fill()
        boundary.lineWidth = PaxTheme.Chart.analysisRequestStroke
        strokes.append((boundary, layer.color))

      }
    }
    for (path, color) in strokes {
      color.setStroke()
      path.stroke()
    }
  }

  func drawLines(_ g: Geometry) {
    for line in content.lines {
      let y = g.tokenY(line.value)
      stroke(
        .init(x: g.left, y: y), .init(x: g.right, y: y), color: line.color, width: 1.4,
        dash: line.dash)
    }
    if let base = content.costBaseline, base.value > 0, base.value <= g.costs.max {
      let y = g.costY(base.value)
      stroke(
        .init(x: g.left, y: y), .init(x: g.right, y: y), color: base.color, width: 1.1,
        dash: base.dash)
    }
  }

  func drawFirstOver(_ g: Geometry) {
    guard let over = content.firstOver, over.index >= 0, over.index < g.count else { return }
    let x = g.x(over.index)
    stroke(
      .init(x: x, y: g.top1), .init(x: x, y: g.bottom2), color: over.color, width: 0.8)
    let size = width(over.text, Self.axisFont)
    let fitsLeft = x - 5 - size > g.left
    drawText(
      over.text, x: fitsLeft ? x - 5 : x + 5, centerY: g.top1 + 18, color: over.color,
      align: fitsLeft ? .right : .left, halo: true)
  }

  /// One 2pt stick with a dot per request, coloured by band. Sticks above the axis top are cut
  /// off and labelled "↑$1.07" on a card-coloured plate drawn after every stick, so no line
  /// crosses a label; labels never overlap each other.
  func drawCosts(_ g: Geometry) {
    var capped: [(text: String, x: CGFloat, color: NSColor)] = []
    let drawDots = g.step >= 3.5
    let stickWidth: CGFloat = g.step >= 2.0 ? 2 : max(1.0, g.step)
    let limit = min(content.costs.count, g.count)
    if g.step < 1.2 {
      // High-density sessions (>1 point per pt): keep the tallest priced stick per pixel column.
      let cols = max(1, Int(ceil(g.right - g.left)))
      var bestIdx = [Int](repeating: -1, count: cols)
      var bestVal = [Double](repeating: -1, count: cols)
      for index in 0..<limit {
        let col = min(cols - 1, max(0, Int(g.x(index) - g.left)))
        let val = content.costs[index].value ?? -0.5
        if bestIdx[col] == -1 || val > bestVal[col] {
          bestIdx[col] = index
          bestVal[col] = val
        }
      }
      for index in bestIdx where index >= 0 {
        let cost = content.costs[index]
        let x = g.x(index)
        guard let value = cost.value else { continue }
        let y = max(g.top2, g.costY(value))
        stroke(.init(x: x, y: y), .init(x: x, y: g.bottom2), color: cost.color, width: stickWidth)
        if value > g.costs.max * 1.0001 {
          capped.append(("↑" + Self.cappedCost(value), x, cost.color))
        }
      }
    } else {
      for index in 0..<limit {
        let cost = content.costs[index]
        let x = g.x(index)
        guard let value = cost.value else {
          let ring = NSBezierPath(
            ovalIn: .init(x: x - 2.5, y: g.bottom2 - 6.5, width: 5, height: 5))
          PaxTheme.Color.textSecondary.setStroke()
          ring.lineWidth = 1
          ring.stroke()
          continue
        }
        let y = max(g.top2, g.costY(value))
        stroke(.init(x: x, y: y), .init(x: x, y: g.bottom2), color: cost.color, width: stickWidth)
        if drawDots {
          let dot = NSBezierPath(ovalIn: .init(x: x - 2.8, y: y - 2.8, width: 5.6, height: 5.6))
          cost.color.setFill()
          dot.fill()
          PaxTheme.Color.card.setStroke()
          dot.lineWidth = 1
          dot.stroke()
        }
        if value > g.costs.max * 1.0001 {
          capped.append(("↑" + Self.cappedCost(value), x, cost.color))
        }
      }
    }
    var used: [NSRect] = []
    for item in capped {
      let size = width(item.text, Self.boldFont)
      let onRight = item.x + 5 + size <= g.right
      let frame = NSRect(
        x: onRight ? item.x + 5 : item.x - 5 - size, y: g.top2 + 3, width: size, height: 13)
      guard !used.contains(where: { $0.insetBy(dx: -4, dy: 0).intersects(frame) }) else {
        continue
      }
      used.append(frame)
      PaxTheme.Color.card.setFill()
      NSBezierPath(roundedRect: frame.insetBy(dx: -3, dy: -1), xRadius: 4, yRadius: 4).fill()
      drawText(
        item.text, x: onRight ? frame.minX : frame.maxX, centerY: frame.midY,
        font: Self.boldFont, color: item.color, align: onRight ? .left : .right)
    }
    if let peak = content.costPeak, peak.index >= 0, peak.index < limit,
      let value = content.costs[peak.index].value
    {
      let x = g.x(peak.index)
      let stickTop = max(g.top2, g.costY(value))
      let textW = width(peak.text, Self.boldFont)
      let plateW = textW + 8
      let plateH: CGFloat = 15
      let clampedX = min(max(g.left + 2, x - plateW / 2), g.right - plateW - 2)
      let preferredY = stickTop - plateH - 4
      let plateY = preferredY >= g.top2 + 1 ? preferredY : g.top2 + 2
      let frame = NSRect(x: clampedX, y: plateY, width: plateW, height: plateH)
      if !used.contains(where: { $0.insetBy(dx: -3, dy: -2).intersects(frame) }) {
        PaxTheme.Color.card.withAlphaComponent(0.92).setFill()
        let bg = NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4)
        bg.fill()
        peak.color.withAlphaComponent(0.35).setStroke()
        bg.lineWidth = 0.8
        bg.stroke()
        drawText(
          peak.text, x: frame.midX, centerY: frame.midY, font: Self.boldFont, color: peak.color,
          align: .center)
      }
    }
  }

  /// Two significant digits below $0.10, otherwise two decimals ("$0.11", "$1.07"); axis ticks
  /// keep `costFormat`.
  static func cappedCost(_ value: Double) -> String {
    value >= 0.1 ? String(format: "$%.2f", value) : "$" + String(format: "%.2g", value)
  }

  func drawXAxis(_ g: Geometry) {
    stroke(
      .init(x: g.left, y: g.bottom2), .init(x: g.right, y: g.bottom2),
      color: PaxTheme.Chart.analysisGrid)
    let step = [10, 20, 50, 100, 200, 500, 1000, 5000].first { CGFloat($0) * g.step >= 44 } ?? 5000
    for number in stride(from: step, through: g.count, by: step) {
      drawText(
        "#\(number)", x: g.x(number - 1), centerY: g.bottom2 + 13, align: .center)
    }
  }

  func drawPills(_ g: Geometry) {
    let allPills = g.pills + (g.costPill.map { [$0] } ?? [])
    for pill in allPills {
      let frame = NSRect(
        x: g.right + 6, y: pill.y - Self.pillHeight / 2, width: pill.width,
        height: Self.pillHeight)
      let shape = NSBezierPath(
        roundedRect: frame, xRadius: Self.pillHeight / 2, yRadius: Self.pillHeight / 2)
      PaxTheme.Color.card.setFill()
      shape.fill()
      pill.color.setStroke()
      shape.lineWidth = 1
      shape.stroke()
      drawText(
        pill.text, x: frame.minX + 7, centerY: frame.midY, font: Self.boldFont,
        color: pill.textColor)
    }
  }
}
