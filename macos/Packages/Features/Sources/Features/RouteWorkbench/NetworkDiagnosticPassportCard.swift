import AppKit
import PaxCore
import PaxUI

extension NetworkDiagnosticView {
  /// Style C inspection passport card: 3pt semantic top accent, 0–100 gauge, 6-fact grid,
  /// and expandable native inset white-box score bill.
  func passportHeroCard(
    model: PurityPassportModel, scopeBadge: String, timestampText: String,
    accessibilityID: String
  ) -> NSView {
    let accent = PaxTheme.NetworkDiagnostics.purityColor(for: model.score)
    let edgeAccent = PaxTheme.NetworkDiagnostics.purityAccentEdge(for: model.score)

    // 1. Header row: native icon tile + title + scope tag + verified sources
    let iconTile = PaxIconTile("checkmark.shield")
    NSLayoutConstraint.activate([
      iconTile.widthAnchor.constraint(equalToConstant: PaxTheme.Dashboard.icon),
      iconTile.heightAnchor.constraint(equalToConstant: PaxTheme.Dashboard.icon),
    ])
    let titleLabel = text(context.text("diagnostic.passport.title"))
    titleLabel.font = PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyTitle, weight: .medium)
    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    let scopeLabel = text("· " + scopeBadge, secondary: true)
    scopeLabel.maximumNumberOfLines = 1
    scopeLabel.lineBreakMode = .byTruncatingTail
    scopeLabel.setContentHuggingPriority(.required, for: .horizontal)

    let metaParts = [
      model.sourceCount > 0
        ? context.text("diagnostic.passport.verified_sources", ["count": String(model.sourceCount)])
        : "",
      timestampText,
    ].filter { !$0.isEmpty }.joined(separator: " · ")
    let metaLabel = text(metaParts, secondary: true)
    metaLabel.maximumNumberOfLines = 1
    metaLabel.setContentHuggingPriority(.required, for: .horizontal)

    let headerRow = horizontal(
      [iconTile, titleLabel, scopeLabel, NSView(), metaLabel],
      spacing: PaxTheme.Spacing.tight)

    // 2. Left column: 0–100 gauge + risk value + toggle bill link
    let gauge = PaxPurityGauge(
      score: model.score, tierLabel: model.tierLabel, accentColor: accent)
    let riskText =
      model.score.map {
        context.text(
          "diagnostic.passport.risk_value",
          ["risk": String(100 - $0), "band": model.riskLabel])
      } ?? model.riskLabel
    let riskField = text(riskText, secondary: true)
    riskField.alignment = .center
    riskField.maximumNumberOfLines = 1

    let isBillOpen = store.billExpandedOverride ?? model.autoExpandBill
    let toggleKey =
      isBillOpen
      ? "diagnostic.passport.hide_bill"
      : (model.score != nil ? "diagnostic.passport.why_score" : "diagnostic.passport.why_unscored")
    let toggleTitle = context.text(
      toggleKey, model.score.map { ["score": String($0)] } ?? [:])
    let billToggle = action(toggleTitle, quiet: true) { [weak self] in
      guard let self else { return }
      let currentlyOpen = store.billExpandedOverride ?? model.autoExpandBill
      store.billExpandedOverride = !currentlyOpen
      apply()
    }
    billToggle.setAccessibilityIdentifier("diagnostic-bill-toggle")

    let gaugeBoxContent = NSStackView(views: [gauge, riskField, billToggle])
    gaugeBoxContent.orientation = .vertical
    gaugeBoxContent.alignment = .centerX
    gaugeBoxContent.spacing = PaxTheme.Spacing.xs
    let gaugeBox = PaxCard(
      insets: NSEdgeInsets(top: 12, left: 10, bottom: 10, right: 10), style: .inset)
    gaugeBox.contentView = gaugeBoxContent
    gaugeBox.heightAnchor.constraint(equalTo: gaugeBoxContent.heightAnchor, constant: 22).isActive =
      true
    gaugeBox.widthAnchor.constraint(equalToConstant: 168).isActive = true

    // 3. Right column: IP + Copy + Mask + Location/ASN + Left-accent verdict + 2x3 facts
    let displayIP =
      model.ip.isEmpty
      ? context.text("native_diagnostic.4d2966c438")
      : (store.maskIP ? model.maskedIP : model.ip)
    let ipField = text(displayIP)
    ipField.font = PaxTheme.Typography.metric(
      size: PaxTheme.NetworkDiagnostics.passportIPFont, weight: .bold)
    ipField.isSelectable = true
    ipField.maximumNumberOfLines = 1
    ipField.lineBreakMode = .byTruncatingTail
    ipField.setContentHuggingPriority(.required, for: .horizontal)
    ipField.setContentCompressionResistancePriority(.required, for: .horizontal)
    ipField.toolTip = displayIP

    var ipControls: [NSView] = [ipField]
    if !model.ip.isEmpty {
      let copyBtn = action(context.text("diagnostic.passport.copy"), quiet: true) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.ip, forType: .string)
      }
      copyBtn.controlSize = .small
      let maskBtn = action(
        context.text(store.maskIP ? "diagnostic.passport.mask_on" : "diagnostic.passport.mask_off"),
        quiet: true
      ) { [weak self] in
        guard let self else { return }
        store.maskIP.toggle()
        apply()
      }
      maskBtn.controlSize = .small
      ipControls += [copyBtn, maskBtn]
    }
    ipControls.append(NSView())
    let ipRow = horizontal(ipControls, spacing: PaxTheme.Spacing.tight)

    let subMeta = [model.location, model.asnOrg].filter { !$0.isEmpty }.joined(separator: " · ")
    let subField = text(subMeta, secondary: true)
    subField.maximumNumberOfLines = 1
    subField.lineBreakMode = .byTruncatingTail
    subField.toolTip = subMeta

    // Left 3pt accent quote verdict
    let quoteBar = NSView()
    quoteBar.wantsLayer = true
    quoteBar.layer?.cornerRadius = 1.5
    quoteBar.layer?.backgroundColor = edgeAccent.cgColor
    quoteBar.widthAnchor.constraint(equalToConstant: PaxTheme.NetworkDiagnostics.verdictQuoteBarWidth)
      .isActive = true
    let verdictField = text(model.verdictLine)
    verdictField.font = PaxTheme.Typography.label(size: 13.5, weight: .semibold)
    verdictField.maximumNumberOfLines = 2
    let verdictRow = NSStackView(views: [quoteBar, verdictField])
    verdictRow.orientation = .horizontal
    verdictRow.alignment = .top
    verdictRow.spacing = PaxTheme.Spacing.tight
    quoteBar.heightAnchor.constraint(equalTo: verdictField.heightAnchor).isActive = true

    // 2x3 compact fact cells
    let topFacts = Array(model.facts6.prefix(3)).map { factCellView($0) }
    let botFacts = Array(model.facts6.dropFirst(3)).map { factCellView($0) }
    let row1 = equalRow(topFacts)
    let row2 = equalRow(botFacts)
    let factsGrid = vertical([row1, row2], spacing: PaxTheme.Spacing.xs)

    let rightCol = vertical(
      [ipRow, subField, verdictRow, factsGrid], spacing: PaxTheme.Spacing.tight)
    let mainSplit = NSView()
    gaugeBox.translatesAutoresizingMaskIntoConstraints = false
    rightCol.translatesAutoresizingMaskIntoConstraints = false
    mainSplit.addSubview(gaugeBox)
    mainSplit.addSubview(rightCol)
    let hugHeight = mainSplit.heightAnchor.constraint(equalToConstant: 0)
    hugHeight.priority = .fittingSizeCompression
    NSLayoutConstraint.activate([
      hugHeight,
      gaugeBox.leadingAnchor.constraint(equalTo: mainSplit.leadingAnchor),
      gaugeBox.topAnchor.constraint(equalTo: mainSplit.topAnchor),
      gaugeBox.bottomAnchor.constraint(lessThanOrEqualTo: mainSplit.bottomAnchor),
      rightCol.leadingAnchor.constraint(
        equalTo: gaugeBox.trailingAnchor, constant: PaxTheme.Spacing.regular),
      rightCol.trailingAnchor.constraint(equalTo: mainSplit.trailingAnchor),
      rightCol.topAnchor.constraint(equalTo: mainSplit.topAnchor),
      rightCol.bottomAnchor.constraint(lessThanOrEqualTo: mainSplit.bottomAnchor),
    ])

    let upperPad = vertical(
      [headerRow, divider(), mainSplit], spacing: PaxTheme.Spacing.medium)
    let upperHolder = NSView()
    upperPad.translatesAutoresizingMaskIntoConstraints = false
    upperHolder.addSubview(upperPad)
    NSLayoutConstraint.activate([
      upperPad.leadingAnchor.constraint(equalTo: upperHolder.leadingAnchor, constant: 16),
      upperPad.trailingAnchor.constraint(equalTo: upperHolder.trailingAnchor, constant: -16),
      upperPad.topAnchor.constraint(equalTo: upperHolder.topAnchor, constant: 16),
      upperPad.bottomAnchor.constraint(equalTo: upperHolder.bottomAnchor, constant: -14),
    ])

    var sections: [NSView] = [upperHolder]

    // 4. Expandable inset white-box score bill
    if isBillOpen {
      sections.append(billSectionView(model: model))
    }

    let container = vertical(sections, spacing: 0)
    let heroCard = PaxCard(insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0), style: .standard)
    heroCard.accentTopEdge = edgeAccent
    heroCard.contentView = container
    heroCard.heightAnchor.constraint(equalTo: container.heightAnchor).isActive = true
    heroCard.setAccessibilityIdentifier(accessibilityID)
    return heroCard
  }

  private func factCellView(_ cell: PurityPassportModel.FactCell) -> NSView {
    let k = text(cell.title, secondary: true)
    k.font = PaxTheme.Typography.label(size: 11, weight: .regular)
    k.maximumNumberOfLines = 1

    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3
    dot.layer?.backgroundColor = factDotColor(cell.tone).cgColor
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 6),
      dot.heightAnchor.constraint(equalToConstant: 6),
    ])
    let v = text(cell.value)
    v.font = PaxTheme.Typography.label(size: 12, weight: .semibold)
    v.maximumNumberOfLines = 1
    v.lineBreakMode = .byTruncatingTail
    v.toolTip = cell.value

    let valRow = horizontal([dot, v], spacing: 6)
    let stack = vertical([k, valRow], spacing: 3)
    let box = PaxCard(insets: NSEdgeInsets(top: 7, left: 9, bottom: 7, right: 9), style: .inset)
    box.contentView = stack
    box.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: 14).isActive = true
    return box
  }

  private func equalRow(_ views: [NSView]) -> NSStackView {
    let row = NSStackView(views: views)
    row.orientation = .horizontal
    row.distribution = .fillEqually
    row.alignment = .top
    row.spacing = PaxTheme.Spacing.xs
    return row
  }

  private func billSectionView(model: PurityPassportModel) -> NSView {
    let headerTitle =
      model.score != nil
      ? context.text("diagnostic.passport.bill_header")
      : context.text("diagnostic.passport.bill_unscored_title")
    let scopeNote = context.text("diagnostic.passport.bill_scope_note")
    let footerNote = model.billRows.first(where: \.isTotal)?.title ?? ""
    let items = model.billRows.filter { !$0.isTotal }.map { row in
      PaxDottedBillView.Item(
        title: row.title,
        source: row.source,
        value: row.deltaText,
        valueColor: assessmentColor(row.tone),
        capBadge: row.capBadge,
        isNotice: model.score == nil)
    }
    let bill = PaxDottedBillView(
      title: headerTitle, infoTooltip: scopeNote, items: items, footerNote: footerNote)
    let insetCard = PaxCard(
      insets: NSEdgeInsets(top: 12, left: 14, bottom: 4, right: 14), style: .inset)
    insetCard.contentView = bill
    insetCard.heightAnchor.constraint(equalTo: bill.heightAnchor, constant: 16).isActive = true

    let holder = NSView()
    insetCard.translatesAutoresizingMaskIntoConstraints = false
    holder.addSubview(insetCard)
    NSLayoutConstraint.activate([
      insetCard.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16),
      insetCard.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16),
      insetCard.topAnchor.constraint(equalTo: holder.topAnchor),
      insetCard.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -14),
    ])
    holder.setAccessibilityIdentifier("diagnostic-score-bill")
    return holder
  }

  private func factDotColor(_ tone: E.Tone) -> NSColor {
    switch tone {
    case .matching: PaxTheme.Color.healthy
    case .difference: PaxTheme.Color.amberLabel
    case .failure: PaxTheme.Color.error
    case .information, .pending: PaxTheme.Color.textSecondary
    }
  }
}
