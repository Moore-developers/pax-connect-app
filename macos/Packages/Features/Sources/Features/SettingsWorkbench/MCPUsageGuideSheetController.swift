import AppKit
import PaxCore
import PaxUI

/// Native AppKit sheet explaining how to connect and prompt Pax Connect over MCP.
@MainActor
final class MCPUsageGuideSheetController: WorkbenchModalController {
  override var localizedTitleKey: String? { "settings.mcp.guide_title" }
  override var localizedSubtitleKey: String? { "settings.mcp.guide_subtitle" }

  private var copiedResetTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

  init(context: PresentationContext = .chinese) {
    super.init(
      title: "",
      subtitle: "",
      size: NSSize(width: 560, height: 600),
      style: .auxiliary,
      symbol: "terminal",
      tone: .blue
    )
    interfaceCopy.apply(context)
  }

  override func loadView() {
    super.loadView()
    interfaceCopy.bind(pane, key: "settings.mcp.guide_title") { $0.applyTitle($1) }
    interfaceCopy.bind(pane, key: "settings.mcp.guide_subtitle") { $0.applySubtitle($1) }
    pane.content.spacing = PaxTheme.Spacing.regular

    addSection(titleKey: "settings.mcp.guide_steps_title", body: buildStepsCard())
    addSection(titleKey: "settings.mcp.guide_prompts_title", body: buildPromptsCard())
    addSection(titleKey: "settings.mcp.guide_caps_title", body: buildCapabilitiesCard())

    let closeButton = interfaceCopy.button(
      PaxRouteButton("", style: .primary, target: self, action: #selector(close)),
      key: "common.close"
    )
    closeButton.keyEquivalent = "\r"
    closeButton.setAccessibilityIdentifier("mcp-guide-close")
    pane.actions.addArrangedSubview(closeButton)
  }

  private func addSection(titleKey: String, body: NSView) {
    let heading = PaxText.label(
      interfaceCopy.text(titleKey),
      font: PaxTheme.Typography.label(size: PaxTheme.Routes.bodyFont, weight: .semibold)
    )
    interfaceCopy.bind(heading, key: titleKey) { $0.stringValue = $1 }
    let wrapper = NSStackView(views: [heading, body])
    wrapper.orientation = .vertical
    wrapper.alignment = .leading
    wrapper.spacing = PaxTheme.Spacing.tight
    body.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
    pane.content.addArrangedSubview(wrapper)
    wrapper.widthAnchor.constraint(equalTo: pane.content.widthAnchor).isActive = true
  }

  private func buildStepsCard() -> NSView {
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = PaxTheme.Spacing.tight
    for key in ["settings.mcp.guide_step_1", "settings.mcp.guide_step_2", "settings.mcp.guide_step_3"] {
      let label = PaxText.label(
        interfaceCopy.text(key),
        font: PaxTheme.Typography.label(size: PaxTheme.Routes.bodyFont),
        wrapping: true
      )
      interfaceCopy.bind(label, key: key) { $0.stringValue = $1 }
      stack.addArrangedSubview(label)
      label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    return wrapInCard(stack)
  }

  private func buildPromptsCard() -> NSView {
    let items: [(title: String, body: String, id: String)] = [
      ("settings.mcp.guide_prompt_1_title", "settings.mcp.guide_prompt_1_body", "mcp-guide-copy-1"),
      ("settings.mcp.guide_prompt_2_title", "settings.mcp.guide_prompt_2_body", "mcp-guide-copy-2"),
      ("settings.mcp.guide_prompt_3_title", "settings.mcp.guide_prompt_3_body", "mcp-guide-copy-3"),
      ("settings.mcp.guide_prompt_4_title", "settings.mcp.guide_prompt_4_body", "mcp-guide-copy-4"),
    ]
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = PaxTheme.Spacing.regular

    for (index, item) in items.enumerated() {
      if index > 0 {
        let separator = NSBox()
        separator.boxType = .separator
        stack.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }
      let title = PaxText.label(
        interfaceCopy.text(item.title),
        font: PaxTheme.Typography.caption(),
        secondary: true
      )
      interfaceCopy.bind(title, key: item.title) { $0.stringValue = $1 }
      let prompt = PaxText.label(
        interfaceCopy.text(item.body),
        font: PaxTheme.Typography.label(size: PaxTheme.Routes.bodyFont),
        wrapping: true
      )
      prompt.isSelectable = true
      interfaceCopy.bind(prompt, key: item.body) { $0.stringValue = $1 }

      let textColumn = NSStackView(views: [title, prompt])
      textColumn.orientation = .vertical
      textColumn.alignment = .leading
      textColumn.spacing = PaxTheme.Spacing.xs
      prompt.widthAnchor.constraint(equalTo: textColumn.widthAnchor).isActive = true

      let copyButton = interfaceCopy.button(
        PaxRouteButton(
          "",
          symbol: "doc.on.doc",
          style: .secondary,
          target: self,
          action: #selector(copyPrompt(_:))
        ),
        key: "settings.mcp.guide_copy"
      )
      copyButton.identifier = NSUserInterfaceItemIdentifier(item.body)
      copyButton.setAccessibilityIdentifier(item.id)
      copyButton.setContentHuggingPriority(.required, for: .horizontal)
      copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)

      let row = NSStackView(views: [textColumn, copyButton])
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = PaxTheme.Spacing.regular
      stack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    return wrapInCard(stack)
  }

  private func buildCapabilitiesCard() -> NSView {
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = PaxTheme.Spacing.tight
    for (key, secondary) in [
      ("settings.mcp.guide_caps_read", false),
      ("settings.mcp.guide_caps_control", false),
      ("settings.mcp.guide_privacy", true),
    ] {
      let label = PaxText.label(
        interfaceCopy.text(key),
        font: secondary ? PaxTheme.Typography.caption() : PaxTheme.Typography.label(size: PaxTheme.Routes.bodyFont),
        secondary: secondary,
        wrapping: true
      )
      interfaceCopy.bind(label, key: key) { $0.stringValue = $1 }
      stack.addArrangedSubview(label)
      label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    return wrapInCard(stack)
  }

  private func wrapInCard(_ body: NSView) -> NSView {
    let card = PaxCard(
      insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14),
      style: .routesSection
    )
    card.contentView = body
    body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12).isActive = true
    return card
  }

  @objc private func copyPrompt(_ sender: PaxRouteButton) {
    guard let key = sender.identifier?.rawValue else { return }
    let text = interfaceCopy.text(key)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)

    sender.title = interfaceCopy.text("settings.mcp.guide_copied")
    let id = ObjectIdentifier(sender)
    copiedResetTasks[id]?.cancel()
    copiedResetTasks[id] = Task { @MainActor [weak self, weak sender] in
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      guard !Task.isCancelled, let self, let sender else { return }
      sender.title = self.interfaceCopy.text("settings.mcp.guide_copy")
    }
  }
}
