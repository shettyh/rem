import SwiftUI
import UIKit

// MARK: - Native Wrapping Flow Layout (Tags & Cloze Chips)

/// Lightweight native `Layout` that flows chips smoothly across lines without horizontal
/// scroll clipping on narrow iPhone / Slide Over widths or wide iPad canvases.
struct CardEditorFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let measured = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let clampedWidth = min(measured.width, maxWidth)
            let size = clampedWidth < measured.width
                ? subview.sizeThatFits(ProposedViewSize(width: clampedWidth, height: nil))
                : measured
            if currentX > 0 && currentX + clampedWidth > maxWidth {
                currentY += rowHeight + verticalSpacing
                currentX = 0
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + clampedWidth)
            currentX += clampedWidth + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxWidth, usedWidth), height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let measured = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let clampedWidth = min(measured.width, bounds.width)
            let size = clampedWidth < measured.width
                ? subview.sizeThatFits(ProposedViewSize(width: clampedWidth, height: nil))
                : measured
            if currentX > bounds.minX && currentX + clampedWidth > bounds.maxX {
                currentY += rowHeight + verticalSpacing
                currentX = bounds.minX
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: clampedWidth, height: nil)
            )
            currentX += clampedWidth + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Unified Quiet Paper Card Surface

/// Elevated modern flashcard authoring surface grouping Front and Back cleanly with active-field
/// visual cues, inline Cloze pill tray, Image Occlusion preview card, and live TextKit 2 editing.
struct CardEditorPaperSurface: View {
    @Bindable var viewModel: CardEditorViewModel
    let appState: AppState
    let compactHeight: Bool
    var isOcclusionHeaderFocused: FocusState<Bool>.Binding
    var onPrepareFrontFocus: (() -> Void)? = nil
    let onOpenOcclusion: (OcclusionDocument) -> Void
    let onStartNewOcclusion: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var frontLabel: String {
        if viewModel.isOcclusionNote { return "IMAGE OCCLUSION" }
        if viewModel.isClozeNote { return "CLOZE NOTE" }
        return "QUESTION"
    }

    private var backLabel: String {
        (viewModel.isClozeNote || viewModel.isOcclusionNote) ? "EXTRA (OPTIONAL)" : "ANSWER"
    }

    private var isFrontActive: Bool {
        viewModel.activeEditorField == .front || isOcclusionHeaderFocused.wrappedValue
    }

    private var isBackActive: Bool {
        viewModel.activeEditorField == .back
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RemRadius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            // MARK: Front Section
            VStack(alignment: .leading, spacing: 0) {
                frontHeaderRow
                    .padding(.bottom, compactHeight ? 8 : 10)
                    .id("front")

                if let doc = viewModel.occlusionDoc {
                    occlusionCardPreview(doc: doc)
                } else {
                    AutoSizingMarkdownTextView(
                        text: $viewModel.front,
                        placeholder: "What do you want to remember? Use {{c1::...}} for cloze.",
                        font: .systemFont(ofSize: 18.5, weight: .semibold),
                        minHeight: compactHeight ? 48 : 66,
                        controller: viewModel.frontController,
                        accessibilityIdentifier: "capture.frontEditor",
                        accessibilityLabel: "Front",
                        onFocusChange: { focused in
                            if focused {
                                viewModel.activeEditorField = .front
                                viewModel.lastActiveField = .front
                            } else if viewModel.activeEditorField == .front {
                                viewModel.activeEditorField = nil
                                viewModel.hasTextSelection = false
                            }
                        },
                        onSelectionChange: { range in
                            if viewModel.activeEditorField == .front {
                                viewModel.hasTextSelection = range.length > 0
                            }
                        }
                    )
                }

                if viewModel.isClozeNote && (!viewModel.clozeIndices.isEmpty || viewModel.editingCard?.clozeIndex != nil) {
                    clozeQuickTray
                        .padding(.top, compactHeight ? 10 : 12)
                }
            }
            .padding(.horizontal, compactHeight ? 16 : 18)
            .padding(.top, compactHeight ? 14 : 18)
            .padding(.bottom, compactHeight ? 14 : 18)
            .contentShape(Rectangle())
            .onTapGesture {
                if !viewModel.isOcclusionNote && viewModel.activeEditorField != .front {
                    viewModel.frontController.focus()
                }
            }

            // Hairline card divider with subtle focus emphasis
            Rectangle()
                .fill((isFrontActive || isBackActive) ? RemColor.accent.opacity(0.22) : RemColor.border.opacity(0.75))
                .frame(height: 0.75)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFrontActive)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isBackActive)

            // MARK: Back Section
            VStack(alignment: .leading, spacing: 0) {
                backHeaderRow
                    .padding(.bottom, compactHeight ? 8 : 10)
                    .id("back")

                AutoSizingMarkdownTextView(
                    text: $viewModel.back,
                    placeholder: (viewModel.isClozeNote || viewModel.isOcclusionNote)
                        ? "Optional extra context shown after reveal…"
                        : "Write a concise recall answer…",
                    font: .systemFont(ofSize: 16, weight: .regular),
                    minHeight: compactHeight ? 72 : 108,
                    controller: viewModel.backController,
                    accessibilityIdentifier: "capture.backEditor",
                    accessibilityLabel: "Back",
                    onFocusChange: { focused in
                        if focused {
                            viewModel.activeEditorField = .back
                            viewModel.lastActiveField = .back
                        } else if viewModel.activeEditorField == .back {
                            viewModel.activeEditorField = nil
                            viewModel.hasTextSelection = false
                        }
                    },
                    onSelectionChange: { range in
                        if viewModel.activeEditorField == .back {
                            viewModel.hasTextSelection = range.length > 0
                        }
                    }
                )
            }
            .padding(.horizontal, compactHeight ? 16 : 18)
            .padding(.top, compactHeight ? 14 : 16)
            .padding(.bottom, compactHeight ? 16 : 20)
            .contentShape(Rectangle())
            .onTapGesture {
                if viewModel.activeEditorField != .back {
                    viewModel.backController.focus()
                }
            }
        }
        .background {
            shape
                .fill(RemColor.surface)
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.045),
                    radius: colorScheme == .dark ? 8 : 10,
                    y: 3
                )
        }
        .overlay(
            shape.strokeBorder(
                (isFrontActive || isBackActive)
                    ? RemColor.accent.opacity(colorScheme == .dark ? 0.36 : 0.28)
                    : RemColor.border.opacity(colorScheme == .dark ? 0.72 : 0.65),
                lineWidth: (isFrontActive || isBackActive) ? 1.0 : 0.5
            )
        )
        .clipShape(shape)
    }

    private var frontHeaderRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isFrontActive ? RemColor.accent : RemColor.faint.opacity(0.45))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)

            Text(frontLabel)
                .font(.caption2.weight(.bold))
                .tracking(0.85)
                .foregroundStyle(isFrontActive ? RemColor.accent : RemColor.muted)

            Spacer(minLength: 8)

            if viewModel.isOcclusionNote {
                let count = viewModel.occlusionIndices.count
                RemPillBadge(
                    text: "\(count) \(count == 1 ? "card" : "cards")",
                    tone: count > 0 ? .accent : .neutral
                )
            } else if !viewModel.isEditing && !viewModel.isClozeNote {
                Button(action: onStartNewOcclusion) {
                    Label("Occlude", systemImage: "rectangle.dashed")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RemColor.muted)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(RemColor.bgInset, in: Capsule())
                        .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("Create image occlusion card")
            }
        }
    }

    private var backHeaderRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isBackActive ? RemColor.accent : RemColor.faint.opacity(0.45))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)

            Text(backLabel)
                .font(.caption2.weight(.bold))
                .tracking(0.85)
                .foregroundStyle(isBackActive ? RemColor.accent : RemColor.muted)

            Spacer(minLength: 8)
        }
    }

    private func occlusionCardPreview(doc: OcclusionDocument) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Optional diagram title…", text: $viewModel.occlusionHeaderText)
                .font(.headline)
                .foregroundStyle(RemColor.text)
                .focused(isOcclusionHeaderFocused)
                .submitLabel(.done)
                .onSubmit {
                    viewModel.syncOcclusionHeaderToFront()
                }

            ZStack(alignment: .topTrailing) {
                AssetOcclusionImageView(
                    block: doc.block,
                    store: appState.store,
                    activeIndex: nil,
                    revealed: false
                )

                Label("Edit masks", systemImage: "square.dashed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RemColor.text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(RemColor.borderStrong.opacity(0.75), lineWidth: 0.75))
                    .padding(10)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onOpenOcclusion(doc)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Edit occlusion masks (\(viewModel.occlusionIndices.count) \(viewModel.occlusionIndices.count == 1 ? "card" : "cards"))")
        }
        .padding(.vertical, 2)
    }

    /// Interactive Cloze summary & same-index/next-index quick chip bar.
    private var clozeQuickTray: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardEditorFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(viewModel.clozeIndices, id: \.self) { idx in
                    Button {
                        focusFrontAndInsertCloze(index: idx)
                    } label: {
                        Text("c\(idx)")
                            .font(.caption2.weight(.bold).monospaced())
                            .foregroundStyle(RemColor.searchHighlightText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RemColor.accentTint, in: Capsule())
                            .overlay(Capsule().strokeBorder(RemColor.accent.opacity(0.22), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .help("Insert another c\(idx) deletion on the same card")
                    .accessibilityLabel("Insert same cloze c\(idx)")
                }

                if viewModel.canInsertCloze {
                    let nextIdx = viewModel.nextClozeIndex
                    Button {
                        focusFrontAndInsertCloze(index: nextIdx)
                    } label: {
                        Label("c\(nextIdx)", systemImage: "plus")
                            .font(.caption2.weight(.semibold).monospaced())
                            .foregroundStyle(RemColor.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RemColor.bgInset, in: Capsule())
                            .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .help("Insert new cloze c\(nextIdx)")
                    .accessibilityLabel("Insert new cloze c\(nextIdx)")
                }
            }

            let count = viewModel.clozeIndices.count
            let summary: String = {
                if viewModel.isEditing {
                    return "Updates all siblings in this cloze note"
                }
                let cardWord = count == 1 ? "card" : "cards"
                return "Creates \(count) cloze \(cardWord) · tap c# to group on same card"
            }()
            Text(summary)
                .font(.caption2)
                .foregroundStyle(RemColor.muted)
        }
    }

    private func focusFrontAndInsertCloze(index: UInt32) {
        viewModel.backController.blur()
        isOcclusionHeaderFocused.wrappedValue = false
        onPrepareFrontFocus?()
        viewModel.frontController.focus()
        viewModel.activeEditorField = .front
        viewModel.lastActiveField = .front
        viewModel.insertCloze(index: index)
    }
}

// MARK: - Wrapping Tags & One-Tap Deck Tag Suggestions

struct CardEditorTagsSection: View {
    @Bindable var viewModel: CardEditorViewModel
    var isTagFieldFocused: FocusState<Bool>.Binding

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RemRadius.md, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("TAGS")
                    .font(.caption2.weight(.bold))
                    .tracking(0.85)
                    .foregroundStyle(isTagFieldFocused.wrappedValue ? RemColor.accent : RemColor.muted)
                Spacer()
                if !viewModel.userTags.isEmpty {
                    Text("\(viewModel.userTags.count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(RemColor.faint)
                }
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 8) {
                CardEditorFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(viewModel.userTags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text("#\(tag)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RemColor.text)
                                .lineLimit(1)
                            Button {
                                viewModel.removeTag(tag)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(RemColor.muted)
                                    .padding(4)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove tag #\(tag)")
                        }
                        .padding(.leading, 9)
                        .padding(.trailing, 5)
                        .padding(.vertical, 4)
                        .background(RemColor.bgInset, in: Capsule())
                        .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 0.75))
                    }

                    let tagPlaceholder = viewModel.userTags.isEmpty ? "add tag" : "add another"
                    let tagSizingText = viewModel.newTagText.isEmpty ? tagPlaceholder : viewModel.newTagText
                    HStack(spacing: 3) {
                        Text(viewModel.newTagText.isEmpty ? "+" : "#")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RemColor.faint)
                        Text(tagSizingText)
                            .font(.caption)
                            .lineLimit(1)
                            .padding(.trailing, 10)
                            .frame(minWidth: 68, alignment: .leading)
                            .opacity(0)
                            .accessibilityHidden(true)
                            .overlay(alignment: .leading) {
                                TextField(
                                    tagPlaceholder,
                                    text: Binding(
                                        get: { viewModel.newTagText },
                                        set: { viewModel.handleTagDraftChanged($0) }
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(RemColor.text)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .focused(isTagFieldFocused)
                                .onSubmit { viewModel.commitTagDraft() }
                            }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RemColor.surface, in: shape)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    isTagFieldFocused.wrappedValue
                        ? RemColor.accent.opacity(0.42)
                        : RemColor.border.opacity(colorScheme == .dark ? 0.72 : 0.65),
                    lineWidth: isTagFieldFocused.wrappedValue ? 1 : 0.5
                )
            )
            .contentShape(shape)
            .onTapGesture {
                isTagFieldFocused.wrappedValue = true
            }

            // One-tap Deck Tag Suggestions
            let suggestions = viewModel.suggestedDeckTags
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("Deck:")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(RemColor.faint)
                        ForEach(suggestions, id: \.self) { tag in
                            Button {
                                viewModel.addTag(tag)
                                viewModel.newTagText = ""
                            } label: {
                                Text("+ #\(tag)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(RemColor.muted)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(RemColor.bgInset, in: Capsule())
                                    .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .accessibilityLabel("Add suggested tag #\(tag)")
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
        }
    }
}

// MARK: - Interactive Live Card Preview (Mobile & iPad Split)

/// Renders the exact review appearance of the card with multi-card Cloze/Occlusion switching
/// and an interactive Show/Hide Answer toggle so learners can test-drive their card before saving.
struct CardEditorInteractivePreview: View {
    @Bindable var viewModel: CardEditorViewModel
    let appState: AppState
    var isSplitPane: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeIndex: UInt32? {
        viewModel.resolvedPreviewClozeIndex
    }

    private var headerTitle: String {
        if let activeIndex {
            return viewModel.isOcclusionNote
                ? "OCCLUSION PREVIEW · #\(activeIndex)"
                : "CLOZE PREVIEW · c\(activeIndex)"
        }
        return "CARD PREVIEW"
    }

    private var hasBackContent: Bool {
        !viewModel.back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RemRadius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            // Top bar: label + multi-card index switcher
            HStack(spacing: 8) {
                Text(headerTitle)
                    .font(.caption2.weight(.bold))
                    .tracking(0.85)
                    .foregroundStyle(RemColor.muted)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if viewModel.previewAvailableIndices.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        previewIndexPillsRow
                        ScrollView(.horizontal, showsIndicators: false) {
                            previewIndexPillsRow
                        }
                    }
                }
            }
            .padding(.bottom, 12)

            RemMarkdownView(
                markdown: viewModel.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "_Empty question_"
                    : viewModel.front,
                store: appState.store,
                baseFontSize: isSplitPane
                    ? max(17, appState.cardTextSize.questionSize - 2)
                    : appState.cardTextSize.questionSize,
                codeFontSize: appState.cardTextSize.codeSize,
                textColor: RemColor.text,
                baseWeight: .medium,
                clozeIndex: activeIndex,
                clozeRevealed: viewModel.previewRevealed
            )

            // Interactive Show / Hide Answer bar
            if hasBackContent || activeIndex != nil || viewModel.previewRevealed {
                HStack {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            viewModel.previewRevealed.toggle()
                        }
                    } label: {
                        Label(
                            viewModel.previewRevealed ? "Hide answer" : "Show answer",
                            systemImage: viewModel.previewRevealed ? "eye.slash" : "eye"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RemColor.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(RemColor.accentTint, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier("capture.previewRevealButton")
                    Spacer()
                }
                .padding(.top, 14)
            }

            if viewModel.previewRevealed && (activeIndex == nil || hasBackContent) {
                Divider()
                    .overlay(RemColor.border)
                    .padding(.vertical, 14)

                Text(activeIndex != nil ? "EXTRA" : "ANSWER")
                    .font(.caption2.weight(.bold))
                    .tracking(0.85)
                    .foregroundStyle(RemColor.muted)
                    .padding(.bottom, 8)

                RemMarkdownView(
                    markdown: hasBackContent ? viewModel.back : "_No answer yet_",
                    store: appState.store,
                    baseFontSize: appState.cardTextSize.answerSize,
                    codeFontSize: appState.cardTextSize.codeSize,
                    textColor: RemColor.text
                )
            }

            if !viewModel.userTags.isEmpty {
                CardEditorFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(viewModel.userTags, id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RemColor.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(RemColor.bgInset, in: Capsule())
                    }
                }
                .padding(.top, 14)
            }
        }
        .padding(isSplitPane ? 16 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RemColor.surface)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                RemColor.border.opacity(colorScheme == .dark ? 0.72 : 0.65),
                lineWidth: 0.5
            )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.20 : 0.04),
            radius: 8,
            y: 2
        )
        .onChange(of: hasBackContent) { _, hasBack in
            if !hasBack && activeIndex == nil && viewModel.previewRevealed {
                viewModel.previewRevealed = false
            }
        }
    }

    private var previewIndexPillsRow: some View {
        HStack(spacing: 4) {
            ForEach(viewModel.previewAvailableIndices, id: \.self) { idx in
                let isSelected = idx == activeIndex
                Button {
                    viewModel.previewSelectedIndex = idx
                    viewModel.previewRevealed = false
                } label: {
                    Text(viewModel.isOcclusionNote ? "#\(idx)" : "c\(idx)")
                        .font(.caption2.weight(.bold).monospaced())
                        .foregroundStyle(isSelected ? RemColor.onAccent : RemColor.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            isSelected ? RemColor.accent : RemColor.bgInset,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Preview card \(idx)")
            }
        }
    }
}

// MARK: - Footer Actions (Save & Add Another / Edit Card Management)

struct CardEditorFooterSection: View {
    @Bindable var viewModel: CardEditorViewModel
    let isRegularWidth: Bool
    let onSaveAndAddAnother: () -> Void
    let onToggleSuspend: () -> Void
    let onRequestDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if viewModel.isEditing {
            editManagementFooter
        } else {
            newCardFooter
        }
    }

    private var newCardFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            if viewModel.sessionSavedCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(RemColor.good)
                    Text(
                        viewModel.sessionSavedCount == 1
                            ? "1 card saved · ready for the next"
                            : "\(viewModel.sessionSavedCount) cards saved · ready for the next"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RemColor.muted)
                }
                .padding(.horizontal, 4)
            }

            Button(action: onSaveAndAddAnother) {
                HStack(spacing: 8) {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.subheadline.weight(.semibold))
                    Text("Save & Add Another")
                        .font(.subheadline.weight(.semibold))
                    if isRegularWidth {
                        Spacer()
                        Text("⌘⇧↩")
                            .font(.caption.monospaced())
                            .foregroundStyle(RemColor.faint)
                    }
                }
                .foregroundStyle(viewModel.canSave ? RemColor.accent : RemColor.faint)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    viewModel.canSave ? RemColor.accentTint : RemColor.bgInset,
                    in: RoundedRectangle(cornerRadius: RemRadius.md, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: RemRadius.md, style: .continuous)
                        .strokeBorder(
                            viewModel.canSave ? RemColor.accent.opacity(0.24) : RemColor.border,
                            lineWidth: 0.75
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.canSave)
            .hoverEffect(.highlight)
            .accessibilityIdentifier("capture.saveAndAddAnotherButton")
        }
    }

    private var editManagementFooter: some View {
        let shape = RoundedRectangle(cornerRadius: RemRadius.md, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                if let summary = viewModel.reviewMetaSummary {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RemColor.muted)
                        Text(summary)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(RemColor.muted)
                        Spacer()
                        if viewModel.suspended {
                            RemPillBadge(text: "Suspended", tone: .hard)
                        }
                        ForEach(viewModel.systemTags, id: \.self) { sysTag in
                            RemPillBadge(text: sysTag, tone: .again)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().overlay(RemColor.border)
                }

                HStack(spacing: 0) {
                    Button(action: onToggleSuspend) {
                        Label(
                            viewModel.suspended ? "Unsuspend" : "Suspend",
                            systemImage: viewModel.suspended ? "play.circle" : "pause.circle"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(viewModel.suspended ? RemColor.accent : RemColor.text)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isSaving)
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier("capture.suspendButton")

                    Rectangle()
                        .fill(RemColor.border)
                        .frame(width: 0.75, height: 22)

                    Button(role: .destructive, action: onRequestDelete) {
                        Label("Delete", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RemColor.danger)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isSaving)
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier("capture.deleteButton")
                }
            }
            .background(RemColor.surface, in: shape)
            .overlay(
                shape.strokeBorder(
                    RemColor.border.opacity(colorScheme == .dark ? 0.72 : 0.65),
                    lineWidth: 0.5
                )
            )
        }
    }
}
