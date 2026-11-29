import PhotosUI
import SwiftUI
import UIKit

/// Unified paper-canvas card editor with an in-place morphing keyboard accessory bar (Concept A).
struct QuickCaptureSheet: View {
    @Bindable var appState: AppState
    let initialDeckId: String?
    let editingCard: CardDto?
    let onSaved: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedDeckId: String = ""
    @State private var front: String = ""
    @State private var back: String = ""
    @State private var tags: [String] = []
    @State private var newTagText: String = ""
    @State private var isPreview: Bool = false
    @State private var isSaving: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var occlusionPhotoItem: PhotosPickerItem?
    @State private var occlusionEditorDraft: OcclusionDocument?
    @State private var attachedAssetHashes: [String] = []

    @State private var activeEditorField: ActiveEditorField? = nil
    @State private var hasTextSelection: Bool = false
    @State private var manualFormatMode: Bool = false
    @FocusState private var isTagFieldFocused: Bool

    @State private var frontController = MarkdownFieldController()
    @State private var backController = MarkdownFieldController()
    @State private var isShortViewport: Bool = false

    enum ActiveEditorField {
        case front
        case back
    }

    private var isEditing: Bool { editingCard != nil }

    private var occlusionDoc: OcclusionDocument? {
        ImageOcclusionParser.extractDocument(front)
    }

    private var isOcclusionNote: Bool {
        occlusionDoc != nil
    }

    private var occlusionIndices: [UInt32] {
        ImageOcclusionParser.extractIndices(front)
    }

    private var clozeIndices: [UInt32] {
        ClozeRenderer.extractIndices(front)
    }

    private var isClozeNote: Bool {
        !isOcclusionNote && ((!isEditing && !clozeIndices.isEmpty) || editingCard?.clozeIndex != nil)
    }

    private var canSave: Bool {
        let baseOk = !front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !selectedDeckId.isEmpty
            && !isSaving
        if isOcclusionNote {
            return baseOk && !occlusionIndices.isEmpty
        }
        return baseOk
    }

    private var selectedDeck: DeckDto? {
        appState.decks.first { $0.id == selectedDeckId }
    }

    private var showKeyboardBar: Bool {
        !isPreview && (activeEditorField != nil || isTagFieldFocused)
    }

    private var isFormatBarMode: Bool {
        activeEditorField != nil && (manualFormatMode || hasTextSelection)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let shortHeight = geo.size.height < 640
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if isPreview {
                            previewCanvas
                        } else {
                            paperCanvas(compactHeight: shortHeight)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, shortHeight ? 4 : 8)
                    .padding(.bottom, shortHeight ? 18 : 28)
                    .remReadableMeasure(RemLayout.readingMeasure)
                }
                .environment(\.remViewportHeight, geo.size.height)
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    isShortViewport = shortHeight
                }
                .onChange(of: shortHeight) { _, next in
                    isShortViewport = next
                }
            }
            .background(RemColor.bg)
            .background {
                captureKeyboardShortcuts
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismissKeyboard()
                        dismiss()
                    }
                    .keyboardShortcut(.escape, modifiers: [])
                }
                ToolbarItem(placement: .principal) {
                    deckPickerPill
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") {
                        Task { await save() }
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showKeyboardBar {
                    morphingKeyboardBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.16), value: showKeyboardBar)
            .animation(.easeOut(duration: 0.15), value: isFormatBarMode)
        }
        .tint(RemColor.accent)
        .modifier(QuickCapturePresentationSizingModifier())
        .remToastOverlay(appState: appState)
        .onAppear {
            if let card = editingCard {
                selectedDeckId = card.deckId
                front = card.front
                back = card.back
                tags = card.tags
                attachedAssetHashes = card.assetHashes
            } else {
                selectedDeckId = initialDeckId ?? appState.decks.first?.id ?? ""
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    frontController.focus()
                }
            }
        }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            Task { await attachPhoto(item) }
        }
        .onChange(of: occlusionPhotoItem) { _, item in
            guard let item else { return }
            Task { await startOcclusionFromPhoto(item) }
        }
        .fullScreenCover(isPresented: Binding(
            get: { occlusionEditorDraft != nil },
            set: { if !$0 { occlusionEditorDraft = nil } }
        )) {
            if let draft = occlusionEditorDraft {
                ImageOcclusionEditorSheet(
                    store: appState.store,
                    initialHeader: draft.header,
                    initialBlock: draft.block
                ) { nextHeader, nextBlock in
                    front = ImageOcclusionParser.composeDocument(
                        header: nextHeader,
                        block: nextBlock,
                        footer: draft.footer,
                        syncAltFromHeader: true
                    )
                    if let hash = nextBlock.assetHash, !attachedAssetHashes.contains(hash) {
                        attachedAssetHashes.append(hash)
                    }
                }
            }
        }
        .alert("Delete card?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task { await deleteCard() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes the card and its review history.")
        }
    }

    @ViewBuilder
    private var captureKeyboardShortcuts: some View {
        Group {
            if occlusionEditorDraft == nil && !showDeleteConfirm {
                if !isPreview && activeEditorField != nil {
                    Button("Bold") { applyFormat(.bold) }
                        .keyboardShortcut("b", modifiers: .command)
                    Button("Italic") { applyFormat(.italic) }
                        .keyboardShortcut("i", modifiers: .command)
                    Button("Inline code") { applyFormat(.inlineCode) }
                        .keyboardShortcut("e", modifiers: .command)
                    if activeEditorField == .front && canInsertCloze && !isOcclusionNote {
                        Button("Cloze deletion") {
                            applyFormat(.cloze(index: ClozeRenderer.nextIndex(in: front)))
                        }
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                    }
                }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: - Header

    @ViewBuilder
    private var deckPickerPill: some View {
        if isEditing, let deck = selectedDeck {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(hexString: deck.color))
                    .frame(width: 7, height: 7)
                Text(deck.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(RemColor.text)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5.5)
            .background(RemColor.bgInset)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 1))
        } else {
            Menu {
                ForEach(appState.decks, id: \.id) { deck in
                    Button {
                        selectedDeckId = deck.id
                    } label: {
                        Label(deck.name, systemImage: deck.id == selectedDeckId ? "checkmark" : "")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(hexString: selectedDeck?.color ?? "#5a47e8"))
                        .frame(width: 7, height: 7)
                    Text(selectedDeck?.name ?? "Select deck")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(RemColor.text)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(RemColor.muted)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(RemColor.bgInset)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 1))
            }
        }
    }

    // MARK: - Unified Paper Canvas

    private func paperCanvas(compactHeight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(isOcclusionNote ? "IMAGE OCCLUSION" : (isClozeNote ? "CLOZE TEXT" : "QUESTION"))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(RemColor.faint)
                Spacer()
                if !isOcclusionNote && !isEditing {
                    PhotosPicker(selection: $occlusionPhotoItem, matching: .images) {
                        Label("Occlude", systemImage: "rectangle.dashed.and.paperclip")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RemColor.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(RemColor.accentTint)
                            .clipShape(Capsule())
                    }
                    .hoverEffect(.highlight)
                    .padding(.trailing, 6)
                }
                previewTogglePill
            }
            .padding(.bottom, compactHeight ? 6 : 8)

            if let doc = occlusionDoc {
                VStack(alignment: .leading, spacing: 10) {
                    if !doc.header.isEmpty {
                        Text(doc.header)
                            .font(.headline)
                            .foregroundStyle(RemColor.text)
                    }
                    AssetOcclusionImageView(
                        block: doc.block,
                        store: appState.store,
                        activeIndex: nil,
                        revealed: false
                    )
                    HStack(spacing: 10) {
                        Button {
                            occlusionEditorDraft = doc
                        } label: {
                            Label("Edit masks (\(occlusionIndices.count) \(occlusionIndices.count == 1 ? "card" : "cards"))", systemImage: "square.dashed")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(RemColor.accent)

                        if !isEditing {
                            Button("Text card") {
                                let parts = [doc.header, "![](\(doc.block.image))", doc.footer]
                                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                                front = parts.joined(separator: "\n\n")
                            }
                            .font(.footnote.weight(.medium))
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(.vertical, 4)
            } else {
                AutoSizingMarkdownTextView(
                    text: $front,
                    placeholder: "What do you want to remember? Use {{c1::...}} for cloze.",
                    font: .systemFont(ofSize: 19, weight: .semibold),
                    minHeight: compactHeight ? 42 : 54,
                    controller: frontController,
                    onFocusChange: { focused in
                        if focused {
                            activeEditorField = .front
                        } else if activeEditorField == .front {
                            activeEditorField = nil
                            hasTextSelection = false
                            manualFormatMode = false
                        }
                    },
                    onSelectionChange: { range in
                        if activeEditorField == .front {
                            hasTextSelection = range.length > 0
                        }
                    }
                )
            }

            if isClozeNote && (!clozeIndices.isEmpty || editingCard?.clozeIndex != nil) {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.and.text.magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(RemColor.accent)
                    let listText = clozeIndices.map { "c\($0)" }.joined(separator: ", ")
                    if isEditing {
                        Text(listText.isEmpty ? "Updates all siblings in this cloze note" : "Updates all siblings in this cloze note (\(listText))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RemColor.muted)
                    } else {
                        let cardWord = clozeIndices.count == 1 ? "card" : "cards"
                        Text("Creates \(clozeIndices.count) cloze \(cardWord) (\(listText))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RemColor.muted)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RemColor.accentTint)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, compactHeight ? 6 : 10)
            }

            Divider()
                .overlay(RemColor.border)
                .padding(.vertical, compactHeight ? 10 : 16)

            Text((isClozeNote || isOcclusionNote) ? "EXTRA (OPTIONAL)" : "ANSWER")
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(RemColor.faint)
                .padding(.bottom, compactHeight ? 6 : 8)

            AutoSizingMarkdownTextView(
                text: $back,
                placeholder: (isClozeNote || isOcclusionNote) ? "Optional extra context shown after reveal…" : "Write a concise recall answer…",
                font: .systemFont(ofSize: 15.5, weight: .regular),
                minHeight: compactHeight ? 68 : 110,
                controller: backController,
                onFocusChange: { focused in
                    if focused {
                        activeEditorField = .back
                    } else if activeEditorField == .back {
                        activeEditorField = nil
                        hasTextSelection = false
                        manualFormatMode = false
                    }
                },
                onSelectionChange: { range in
                    if activeEditorField == .back {
                        hasTextSelection = range.length > 0
                    }
                }
            )

            let visibleAttachments = attachedAssetHashes.filter { $0 != occlusionDoc?.block.assetHash }
            if !visibleAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(visibleAttachments, id: \.self) { hash in
                            CaptureAssetThumbnail(hash: hash, store: appState.store) {
                                removeAttachment(hash: hash)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .padding(.top, compactHeight ? 10 : 14)
            }

            tagsRow
                .padding(.top, compactHeight ? 10 : 18)

            if isEditing {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Text("Delete card")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(RemColor.danger)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .padding(.top, compactHeight ? 12 : 20)
            }
        }
    }

    private var previewTogglePill: some View {
        Button {
            withAnimation(.easeOut(duration: 0.14)) {
                isPreview.toggle()
            }
            if isPreview {
                dismissKeyboard()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isPreview ? "pencil" : "eye")
                    .font(.system(size: 11, weight: .semibold))
                Text(isPreview ? "Edit" : "Preview")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(isPreview ? RemColor.accent : RemColor.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(isPreview ? RemColor.accentTint : RemColor.surface)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(isPreview ? Color.clear : RemColor.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .hoverEffect(.highlight)
        .keyboardShortcut("p", modifiers: .command)
    }

    private var tagsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    HStack(spacing: 4) {
                        Text("#\(tag)")
                            .font(.system(size: 12, weight: .medium))
                        Button {
                            tags.removeAll { $0 == tag }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                    }
                    .foregroundStyle(RemColor.muted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(RemColor.bgInset)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 1))
                }

                HStack(spacing: 2) {
                    Text(newTagText.isEmpty ? "+" : "#")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(RemColor.faint)
                    TextField("add tag", text: $newTagText)
                        .font(.system(size: 12.5))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isTagFieldFocused)
                        .onSubmit { commitTag() }
                        .frame(minWidth: 64)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
            }
        }
    }

    private var canInsertCloze: Bool {
        editingCard == nil || editingCard?.clozeIndex != nil
    }

    private var previewCanvas: some View {
        let previewCloze: UInt32? = isOcclusionNote
            ? (editingCard?.clozeIndex ?? occlusionIndices.first)
            : (canInsertCloze ? (editingCard?.clozeIndex ?? clozeIndices.first) : nil)
        let previewLabel: String = {
            if let previewCloze {
                return isOcclusionNote ? "OCCLUSION PREVIEW · #\(previewCloze)" : "CLOZE PREVIEW · c\(previewCloze)"
            }
            return "QUESTION"
        }()
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(previewLabel)
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(RemColor.faint)
                Spacer()
                previewTogglePill
            }
            .padding(.bottom, 10)

            RemMarkdownView(
                markdown: front.isEmpty ? "_Empty question_" : front,
                store: appState.store,
                baseFontSize: appState.cardTextSize.revealedQuestionSize,
                codeFontSize: appState.cardTextSize.codeSize,
                textColor: RemColor.text,
                baseWeight: .semibold,
                clozeIndex: previewCloze,
                clozeRevealed: false
            )

            if previewCloze == nil || !back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider()
                    .overlay(RemColor.border)
                    .padding(.vertical, 16)

                Text(previewCloze != nil ? "EXTRA" : "ANSWER")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(RemColor.faint)
                    .padding(.bottom, 10)

                RemMarkdownView(
                    markdown: back.isEmpty ? "_No answer yet_" : back,
                    store: appState.store,
                    baseFontSize: appState.cardTextSize.answerSize,
                    codeFontSize: appState.cardTextSize.codeSize,
                    textColor: RemColor.text
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Single-Row Morphing Keyboard Bar (44pt compact / 38–42pt regular)

    private var morphingKeyboardBar: some View {
        let barHeight: CGFloat = horizontalSizeClass == .regular
            ? (isShortViewport ? 38 : 42)
            : 44
        return VStack(spacing: 0) {
            Divider().overlay(RemColor.border)
            HStack(spacing: 4) {
                if horizontalSizeClass == .regular {
                    regularFormattingBarContent
                } else if isFormatBarMode {
                    formatBarContent
                } else {
                    typingBarContent
                }
            }
            .padding(.horizontal, 10)
            .frame(height: barHeight)
            .remReadableMeasure(RemLayout.readingMeasure)
            .background(RemColor.chrome)
        }
    }

    @ViewBuilder
    private var regularFormattingBarContent: some View {
        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
            Image(systemName: "photo")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(RemColor.text)
                .frame(width: 34, height: 32)
                .contentShape(Rectangle())
        }
        .hoverEffect(.highlight)
        .accessibilityLabel("Attach photo")

        Button {
            isTagFieldFocused = true
        } label: {
            Text("#")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isTagFieldFocused ? RemColor.accent : RemColor.text)
                .frame(width: 32, height: 32)
                .background(isTagFieldFocused ? RemColor.accentTint : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .hoverEffect(.highlight)
        .accessibilityLabel("Add tag")

        if activeEditorField != nil {
            Divider()
                .frame(height: 18)
                .overlay(RemColor.border)
                .padding(.horizontal, 4)

            formatIconButton(systemName: "bold", label: "Bold") {
                applyFormat(.bold)
            }
            formatIconButton(systemName: "italic", label: "Italic") {
                applyFormat(.italic)
            }
            formatIconButton(systemName: "chevron.left.forwardslash.chevron.right", label: "Inline code") {
                applyFormat(.inlineCode)
            }
            formatIconButton(systemName: "curlybraces", label: "Code block") {
                applyFormat(.codeBlock)
            }
            formatIconButton(systemName: "list.bullet", label: "Bullet list") {
                applyFormat(.bulletList)
            }
            if activeEditorField == .front && canInsertCloze && !isOcclusionNote {
                Button {
                    applyFormat(.cloze(index: ClozeRenderer.nextIndex(in: front)))
                } label: {
                    Text("[…]")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(RemColor.accent)
                        .frame(width: 36, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("Insert cloze deletion")
            }
        }

        Spacer()

        fieldJumpPill
    }

    @ViewBuilder
    private var fieldJumpPill: some View {
        if activeEditorField == .front {
            Button {
                backController.focus()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("Answer")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(RemColor.text)
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(RemColor.bgInset)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .contentShape(Capsule())
            .hoverEffect(.highlight)
        } else if (activeEditorField == .back || isTagFieldFocused) && !isOcclusionNote {
            Button {
                frontController.focus()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("Question")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(RemColor.text)
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(RemColor.bgInset)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .contentShape(Capsule())
            .hoverEffect(.highlight)
        }
    }

    @ViewBuilder
    private var typingBarContent: some View {
        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
            Image(systemName: "photo")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(RemColor.text)
                .frame(width: 36, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Attach photo")

        Button {
            isTagFieldFocused = true
        } label: {
            Text("#")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isTagFieldFocused ? RemColor.accent : RemColor.text)
                .frame(width: 34, height: 34)
                .background(isTagFieldFocused ? RemColor.accentTint : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .accessibilityLabel("Add tag")

        if activeEditorField == .front && canInsertCloze {
            Button {
                applyFormat(.cloze(index: ClozeRenderer.nextIndex(in: front)))
            } label: {
                Text("[…]")
                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(RemColor.accent)
                    .frame(width: 38, height: 34)
            }
            .accessibilityLabel("Insert cloze deletion")
        }

        if activeEditorField != nil {
            Button {
                manualFormatMode = true
            } label: {
                Text("Aa")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(RemColor.text)
                    .frame(width: 36, height: 34)
            }
            .accessibilityLabel("Format text")
        }

        Spacer()

        fieldJumpPill

        Button {
            dismissKeyboard()
        } label: {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(RemColor.muted)
                .frame(width: 36, height: 34)
        }
        .accessibilityLabel("Hide keyboard")
    }

    @ViewBuilder
    private var formatBarContent: some View {
        formatIconButton(systemName: "bold", label: "Bold") {
            applyFormat(.bold)
        }
        formatIconButton(systemName: "italic", label: "Italic") {
            applyFormat(.italic)
        }
        formatIconButton(systemName: "chevron.left.forwardslash.chevron.right", label: "Inline code") {
            applyFormat(.inlineCode)
        }
        formatIconButton(systemName: "curlybraces", label: "Code block") {
            applyFormat(.codeBlock)
        }
        formatIconButton(systemName: "list.bullet", label: "Bullet list") {
            applyFormat(.bulletList)
        }
        if activeEditorField == .front && canInsertCloze {
            Button {
                applyFormat(.cloze(index: ClozeRenderer.nextIndex(in: front)))
            } label: {
                Text("[…]")
                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(RemColor.accent)
                    .frame(width: 38, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cloze deletion")
        }

        Spacer()

        Button {
            manualFormatMode = false
            hasTextSelection = false
        } label: {
            Text("Done")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(RemColor.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RemColor.accentTint)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func formatIconButton(systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(RemColor.text)
                .frame(width: 36, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
    }

    // MARK: - Actions

    private func applyFormat(_ action: MarkdownFormatAction) {
        let hadSelection = hasTextSelection
        if activeEditorField == .front {
            frontController.apply(action, binding: $front)
        } else {
            backController.apply(action, binding: $back)
        }
        if hadSelection {
            manualFormatMode = false
            hasTextSelection = false
        }
    }

    private func dismissKeyboard() {
        frontController.blur()
        backController.blur()
        isTagFieldFocused = false
        activeEditorField = nil
        manualFormatMode = false
        hasTextSelection = false
    }

    private func commitTag() {
        let cleaned = newTagText
            .trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t"))
            .lowercased()
        guard !cleaned.isEmpty else {
            newTagText = ""
            return
        }
        if !tags.contains(cleaned) {
            tags.append(cleaned)
        }
        newTagText = ""
    }

    private func startOcclusionFromPhoto(_ item: PhotosPickerItem) async {
        defer { occlusionPhotoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            let hash = try await appState.store.putAsset(mime: mime, bytes: data)
            let plainTitle = front
                .replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            dismissKeyboard()
            occlusionEditorDraft = OcclusionDocument(
                header: plainTitle,
                block: OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideAll, masks: []),
                footer: ""
            )
        } catch {
            appState.showToast("Could not load photo: \(error.localizedDescription)")
        }
    }

    private func attachPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhotoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            let hash = try await appState.store.putAsset(mime: mime, bytes: data)
            if !attachedAssetHashes.contains(hash) {
                attachedAssetHashes.append(hash)
            }
            let markdown = "\n![](asset:\(hash))\n"
            if activeEditorField == .front {
                front += markdown
            } else {
                back += markdown
            }
            appState.showToast("Photo attached")
        } catch {
            appState.showToast("Could not attach photo: \(error.localizedDescription)")
        }
    }

    private func removeAttachment(hash: String) {
        attachedAssetHashes.removeAll { $0 == hash }
        front = MarkdownFormatter.removeAssetReference(hash: hash, from: front)
        back = MarkdownFormatter.removeAssetReference(hash: hash, from: back)
    }

    private func save() async {
        commitTag()
        isSaving = true
        do {
            let isCloud = appState.syncStatus?.signedIn == true && !appState.syncAccessRestricted
            if let existing = editingCard {
                if existing.clozeIndex != nil {
                    let updated = try await appState.store.updateClozeNote(
                        cardId: existing.id,
                        front: front,
                        back: back,
                        tags: tags
                    )
                    await appState.refreshAll()
                    onSaved?()
                    let kindWord = isOcclusionNote ? "occlusion" : "cloze"
                    appState.showToast(
                        updated.count > 1 ? "Updated \(updated.count) \(kindWord) cards" : "Card updated"
                    )
                } else {
                    try await appState.store.updateCard(
                        id: existing.id,
                        front: front,
                        back: back,
                        tags: tags,
                        suspended: nil
                    )
                    await appState.refreshAll()
                    onSaved?()
                    appState.showToast("Card updated")
                }
            } else {
                let created = try await appState.store.createCardOrCloze(
                    deckId: selectedDeckId,
                    front: front,
                    back: back,
                    tags: tags
                )
                await appState.refreshAll()
                onSaved?()
                if created.count > 1 {
                    let kindWord = isOcclusionNote ? "occlusion" : "cloze"
                    appState.showToast(isCloud ? "\(created.count) \(kindWord) cards saved · syncing" : "\(created.count) \(kindWord) cards saved")
                } else {
                    appState.showToast(isCloud ? "Card saved · syncing" : "Card saved")
                }
            }
            Task { await appState.syncNow(silent: true) }
            dismiss()
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
        isSaving = false
    }

    private func deleteCard() async {
        guard let existing = editingCard else { return }
        do {
            try await appState.store.deleteCard(id: existing.id)
            await appState.refreshAll()
            onSaved?()
            appState.showToast("Card deleted")
            Task { await appState.syncNow(silent: true) }
            dismiss()
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
    }
}

/// Real photo or audio thumbnail tile shown inside `QuickCaptureSheet` instead of raw `asset:<hash>` text.
private struct CaptureAssetThumbnail: View {
    let hash: String
    let store: RemStore
    let onRemove: () -> Void

    @State private var loaded: CachedAssetImage?
    @State private var isAudio: Bool = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let loaded {
                    Image(uiImage: loaded.image)
                        .resizable()
                        .scaledToFill()
                } else if isAudio {
                    ZStack {
                        RemColor.bgInset
                        VStack(spacing: 3) {
                            Image(systemName: "waveform")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(RemColor.accent)
                            Text("Audio")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(RemColor.muted)
                        }
                    }
                } else {
                    ZStack {
                        RemColor.bgInset
                        Image(systemName: "photo")
                            .font(.system(size: 18))
                            .foregroundStyle(RemColor.faint)
                    }
                }
            }
            .frame(width: 66, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(RemColor.borderStrong, lineWidth: 1)
            )

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 19, height: 19)
                    .background(Color.black.opacity(0.65))
                    .clipShape(Circle())
            }
            .offset(x: 4, y: -4)
            .accessibilityLabel(isAudio ? "Remove audio" : "Remove photo")
        }
        .padding(.top, 4)
        .padding(.trailing, 4)
        .task(id: hash) {
            if let asset = try? await store.getAsset(hash: hash),
               asset.mime.lowercased().hasPrefix("audio/")
            {
                isAudio = true
                loaded = nil
                return
            }
            isAudio = false
            loaded = await AssetImageCache.shared.load(hash: hash, store: store)
        }
    }
}

private struct QuickCapturePresentationSizingModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}
