import SwiftUI

/// Apple Notes / Craft–inspired tactile formatting panel for `QuickCaptureSheet`.
/// Presented as a `.sheet` detent on compact widths and as an anchored `.popover` on iPad / regular widths.
/// Stays open across taps for fluid multi-attribute styling until the user dismisses it.
struct CardEditorFormatPanel: View {
    @Bindable var viewModel: CardEditorViewModel
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .title3) private var closeIconSize: CGFloat = 24
    @ScaledMetric(relativeTo: .headline) private var titleCardFontSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var headingCardFontSize: CGFloat = 14.5
    @ScaledMetric(relativeTo: .footnote) private var subheadCardFontSize: CGFloat = 13.5
    @ScaledMetric(relativeTo: .body) private var inlineIconSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var clozeHintIconSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption2) private var clozeSyntaxFontSize: CGFloat = 11.5
    @ScaledMetric(relativeTo: .subheadline) private var tileIconSize: CGFloat = 14.5
    @ScaledMetric(relativeTo: .caption2) private var tileTitleFontSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var sectionHeaderFontSize: CGFloat = 10.5

    private var targetField: CardEditorField {
        viewModel.effectiveEditorField ?? viewModel.lastActiveField
    }

    private var targetController: MarkdownFieldController {
        viewModel.effectiveController ?? (targetField == .front ? viewModel.frontController : viewModel.backController)
    }

    private var activeMarks: MarkdownActiveMarks {
        targetController.activeMarks
    }

    private var currentHeadingLevel: Int? {
        guard !activeMarks.contains(.codeBlock) else { return nil }
        let text = targetField == .front ? viewModel.front : viewModel.back
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let loc = max(0, min(targetController.lastSelectedRange.location, ns.length))
        let lineRange = ns.lineRange(for: NSRange(location: loc, length: 0))
        let trimmed = ns.substring(with: lineRange).trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { return nil }
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private var showClozeWithHint: Bool {
        targetField == .front && viewModel.canInsertCloze && !viewModel.isOcclusionNote
    }

    private var nextClozeIndex: UInt32 {
        viewModel.nextClozeIndex
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    // Row 1: Text Style Cards (Title, Heading, Subhead, Body)
                    textStyleRow

                    // Row 2: Inline Formatting Segmented Pill Row (Bold, Italic, Strike, Code)
                    inlineFormattingRow

                    // Row 3: Lists & Blocks
                    VStack(alignment: .leading, spacing: 6) {
                        sectionHeader("LISTS & BLOCKS")
                        listsAndBlocksRow
                    }

                    // Row 4: Study & Rich Insert
                    VStack(alignment: .leading, spacing: 6) {
                        sectionHeader("STUDY & INSERT")
                        studyAndInsertRow

                        if showClozeWithHint {
                            clozeHintButton
                                .padding(.top, 2)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RemColor.groupedBg.ignoresSafeArea())
        .dynamicTypeSize(.medium ... .xxLarge)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Format")
                .font(.headline.weight(.semibold))
                .foregroundStyle(RemColor.text)

            Spacer(minLength: 8)

            Button {
                if let onClose {
                    onClose()
                } else {
                    dismiss()
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: closeIconSize))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(RemColor.muted)
                    .frame(minWidth: 36, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Close formatting")
            .accessibilityIdentifier("capture.formatPanelCloseButton")
        }
    }

    // MARK: - Row 1: Text Style Cards

    private var textStyleRow: some View {
        let level = currentHeadingLevel
        return HStack(spacing: 8) {
            textStyleCard(
                title: "Title",
                font: .system(size: titleCardFontSize, weight: .bold),
                isSelected: level == 1,
                accessibilityHint: "Heading 1"
            ) {
                viewModel.applyFormat(.heading(level: 1))
            }

            textStyleCard(
                title: "Heading",
                font: .system(size: headingCardFontSize, weight: .semibold),
                isSelected: level == 2,
                accessibilityHint: "Heading 2"
            ) {
                viewModel.applyFormat(.heading(level: 2))
            }

            textStyleCard(
                title: "Subhead",
                font: .system(size: subheadCardFontSize, weight: .semibold),
                isSelected: level == 3,
                accessibilityHint: "Heading 3"
            ) {
                viewModel.applyFormat(.heading(level: 3))
            }

            textStyleCard(
                title: "Body",
                font: .system(size: subheadCardFontSize, weight: .regular),
                isSelected: level == nil,
                accessibilityHint: "Plain body text"
            ) {
                clearHeadingIfActive()
            }
        }
    }

    private func textStyleCard(
        title: String,
        font: Font,
        isSelected: Bool,
        accessibilityHint: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(font)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(isSelected ? RemColor.accent : RemColor.text)
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(
                    tileBackground(isActive: isSelected),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(tileBorder(isActive: isSelected), lineWidth: isSelected ? 1 : 0.5)
                )
        }
        .buttonStyle(FormatPanelTactileButtonStyle(reduceMotion: reduceMotion))
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
        .accessibilityHint(accessibilityHint)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Row 2: Inline Formatting Segmented Pill Row

    private var inlineFormattingRow: some View {
        let isBold = activeMarks.contains(.bold)
        let isItalic = activeMarks.contains(.italic)
        let isStrike = activeMarks.contains(.strikethrough)
        let isCode = activeMarks.contains(.inlineCode)

        return HStack(spacing: 0) {
            inlineSegmentButton(
                systemName: "bold",
                label: "Bold",
                isActive: isBold
            ) {
                viewModel.applyFormat(.bold)
            }

            segmentSeparator(visible: !isBold && !isItalic)

            inlineSegmentButton(
                systemName: "italic",
                label: "Italic",
                isActive: isItalic
            ) {
                viewModel.applyFormat(.italic)
            }

            segmentSeparator(visible: !isItalic && !isStrike)

            inlineSegmentButton(
                systemName: "strikethrough",
                label: "Strikethrough",
                isActive: isStrike
            ) {
                viewModel.applyFormat(.strikethrough)
            }

            segmentSeparator(visible: !isStrike && !isCode)

            inlineSegmentButton(
                systemName: "chevron.left.forwardslash.chevron.right",
                label: "Inline code",
                isActive: isCode
            ) {
                viewModel.applyFormat(.inlineCode)
            }
        }
        .padding(3)
        .background(
            RemColor.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(inactiveBorderColor, lineWidth: 0.5)
        )
    }

    private func inlineSegmentButton(
        systemName: String,
        label: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: inlineIconSize, weight: .semibold))
                .foregroundStyle(isActive ? RemColor.accent : RemColor.text)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background {
                    if isActive {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(RemColor.accentTint)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(activeBorderColor, lineWidth: 0.75)
                            )
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(FormatPanelTactileButtonStyle(reduceMotion: reduceMotion))
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func segmentSeparator(visible: Bool) -> some View {
        Rectangle()
            .fill(RemColor.border.opacity(0.65))
            .frame(width: 0.5, height: 18)
            .opacity(visible ? 1 : 0)
            .accessibilityHidden(true)
    }

    // MARK: - Row 3: Lists & Blocks

    private var listsAndBlocksRow: some View {
        HStack(spacing: 8) {
            compactActionTile(
                systemName: "list.bullet",
                title: "Bullets",
                accessibilityLabel: "Bullet list",
                isActive: activeMarks.contains(.bulletList)
            ) {
                viewModel.applyFormat(.bulletList)
            }

            compactActionTile(
                systemName: "list.number",
                title: "Numbered",
                accessibilityLabel: "Numbered list",
                isActive: activeMarks.contains(.orderedList)
            ) {
                viewModel.applyFormat(.orderedList)
            }

            compactActionTile(
                systemName: "text.quote",
                title: "Quote",
                accessibilityLabel: "Blockquote",
                isActive: activeMarks.contains(.blockquote)
            ) {
                viewModel.applyFormat(.blockquote)
            }

            compactActionTile(
                systemName: "curlybraces",
                title: "Code Block",
                accessibilityLabel: "Code block",
                isActive: activeMarks.contains(.codeBlock)
            ) {
                viewModel.applyFormat(.codeBlock)
            }
        }
    }

    // MARK: - Row 4: Study & Rich Insert

    private var studyAndInsertRow: some View {
        HStack(spacing: 8) {
            compactActionTile(
                systemName: "function",
                title: "Math ($)",
                accessibilityLabel: "Inline math",
                isActive: activeMarks.contains(.inlineMath)
            ) {
                viewModel.applyFormat(.inlineMath)
            }

            compactActionTile(
                systemName: "x.squareroot",
                title: "Math Block",
                accessibilityLabel: "Math block",
                isActive: false
            ) {
                viewModel.applyFormat(.mathBlock)
            }

            compactActionTile(
                systemName: "link",
                title: "Link",
                accessibilityLabel: "Insert link",
                isActive: false
            ) {
                viewModel.applyFormat(.link)
            }

            compactActionTile(
                systemName: "character.ja",
                title: "Furigana",
                accessibilityLabel: "Insert furigana",
                isActive: false
            ) {
                viewModel.applyFormat(.furigana)
            }
        }
    }

    private var clozeHintButton: some View {
        Button {
            viewModel.insertNextCloze(withHint: true)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: clozeHintIconSize, weight: .semibold))
                    .foregroundStyle(RemColor.accent)

                Text("Cloze + Hint")
                    .font(.system(size: subheadCardFontSize, weight: .semibold))
                    .foregroundStyle(RemColor.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 4)

                Text("{{c\(nextClozeIndex)::…::hint}}")
                    .font(.system(size: clozeSyntaxFontSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(RemColor.accent.opacity(0.78))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 42)
            .background(
                RemColor.accentTint,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(activeBorderColor, lineWidth: 0.75)
            )
        }
        .buttonStyle(FormatPanelTactileButtonStyle(reduceMotion: reduceMotion))
        .hoverEffect(.highlight)
        .accessibilityLabel("Cloze with hint")
    }

    // MARK: - Shared Tile & Helpers

    private func compactActionTile(
        systemName: String,
        title: String,
        accessibilityLabel: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: tileIconSize, weight: .semibold))
                    .foregroundStyle(isActive ? RemColor.accent : RemColor.text)
                Text(title)
                    .font(.system(size: tileTitleFontSize, weight: .medium))
                    .foregroundStyle(isActive ? RemColor.accent : RemColor.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 46)
            .background(
                tileBackground(isActive: isActive),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(tileBorder(isActive: isActive), lineWidth: isActive ? 1 : 0.5)
            )
        }
        .buttonStyle(FormatPanelTactileButtonStyle(reduceMotion: reduceMotion))
        .hoverEffect(.highlight)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: sectionHeaderFontSize, weight: .bold))
            .tracking(0.75)
            .foregroundStyle(RemColor.muted)
            .padding(.leading, 2)
    }

    private var inactiveBorderColor: Color {
        RemColor.border.opacity(colorScheme == .dark ? 0.72 : 0.55)
    }

    private var activeBorderColor: Color {
        RemColor.accent.opacity(colorScheme == .dark ? 0.52 : 0.34)
    }

    private func tileBackground(isActive: Bool) -> Color {
        isActive ? RemColor.accentTint : RemColor.surface
    }

    private func tileBorder(isActive: Bool) -> Color {
        isActive ? activeBorderColor : inactiveBorderColor
    }

    private func clearHeadingIfActive() {
        guard currentHeadingLevel != nil else { return }
        viewModel.applyFormat(.heading(level: 0))
    }
}

private struct FormatPanelTactileButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
    }
}
