import PhotosUI
import SwiftUI
import UIKit

/// Unified Quiet Paper card editor with Concept A+ floating capsule toolbar
/// and seamless in-sheet Image Occlusion mode.
struct QuickCaptureSheet: View {
    @Bindable var appState: AppState
    let initialDeckId: String?
    let editingCard: CardDto?
    let onSaved: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedDeckId: String = ""
    @State private var front: String = ""
    @State private var back: String = ""
    @State private var tags: [String] = []
    @State private var newTagText: String = ""
    @State private var isPreview: Bool = false
    @State private var isSaving: Bool = false
    @State private var showDeleteConfirm: Bool = false

    @State private var showPhotoPicker: Bool = false
    @State private var showOcclusionPhotoPicker: Bool = false
    @State private var showReplaceOcclusionPhotoPicker: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var occlusionPhotoItem: PhotosPickerItem?
    @State private var replaceOcclusionPhotoItem: PhotosPickerItem?
    @State private var attachedAssetHashes: [String] = []

    // In-sheet Image Occlusion editing state (replaces stacked .fullScreenCover)
    @State private var occlusionEditorState: ImageOcclusionEditorState? = nil
    @State private var occlusionDraftHeader: String = ""
    @State private var occlusionDraftFooter: String = ""
    @State private var occlusionHeaderText: String = ""
    @FocusState private var isOcclusionHeaderFocused: Bool

    // Editor focus & unified toolbar state
    @State private var activeEditorField: ActiveEditorField? = nil
    @State private var lastActiveField: ActiveEditorField = .front
    @State private var pendingPhotoTargetField: ActiveEditorField = .front
    @State private var hasTextSelection: Bool = false
    @State private var manualFormatMode: Bool = false
    @FocusState private var isTagFieldFocused: Bool

    @State private var frontController = MarkdownFieldController()
    @State private var backController = MarkdownFieldController()
    @State private var viewportMetrics = RemViewportMetrics()
    @State private var keyboardObserver = KeyboardObserver()

    private var areCaptureShortcutsEnabled: Bool {
        !isEditingOcclusionMasks && !showDeleteConfirm
    }

    enum ActiveEditorField {
        case front
        case back
    }

    private var isEditing: Bool { editingCard != nil }

    private var isEditingOcclusionMasks: Bool {
        occlusionEditorState != nil
    }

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

    private var canInsertCloze: Bool {
        editingCard == nil || editingCard?.clozeIndex != nil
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

    private var activeController: MarkdownFieldController? {
        switch activeEditorField {
        case .front: return frontController
        case .back: return backController
        case nil: return nil
        }
    }

    private var hasUserTextSelection: Bool {
        activeEditorField != nil
            && hasTextSelection
            && !(activeController?.isProgrammaticSelection ?? false)
    }

    private var isFormatBarMode: Bool {
        !viewportMetrics.isRegularWidth && activeEditorField != nil && manualFormatMode
    }

    private var showBottomCapsule: Bool {
        if isEditingOcclusionMasks { return true }
        return !isPreview && (activeEditorField != nil || isTagFieldFocused)
    }

    private var activeCanUndo: Bool {
        if let occState = occlusionEditorState {
            return occState.canUndo
        }
        return activeController?.canUndo ?? false
    }

    private var activeCanRedo: Bool {
        if let occState = occlusionEditorState {
            return occState.canRedo
        }
        return activeController?.canRedo ?? false
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scrollProxy in
                ZStack {
                    if let occState = occlusionEditorState {
                        ImageOcclusionInlineCanvasView(
                            state: occState,
                            store: appState.store,
                            horizontalPadding: viewportMetrics.isRegularWidth ? 20 : 14,
                            verticalPadding: viewportMetrics.isShortViewport ? 4 : 8,
                            onSelectionChanged: { count in
                                if count > 0 {
                                    postVoiceOverAnnouncement(
                                        count == 1 ? "1 mask selected" : "\(count) masks selected"
                                    )
                                }
                            }
                        )
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
                    } else {
                        cardScrollCanvas
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .remToastOverlay(appState: appState)
                .background(RemColor.bg)
                .background {
                    captureKeyboardShortcuts
                }
                .onRemUnobstructedViewportChange { next in
                    if viewportMetrics != next {
                        viewportMetrics = next
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    topToolbarContent
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showBottomCapsule {
                        unifiedBottomCapsule(scrollProxy: scrollProxy)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .move(edge: .bottom).combined(with: .opacity)
                            )
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showBottomCapsule)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFormatBarMode)
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isEditingOcclusionMasks)
            }
        }
        .interactiveDismissDisabled(isEditingOcclusionMasks)
        .tint(RemColor.accent)
        .modifier(QuickCapturePresentationSizingModifier())
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $selectedPhotoItem,
            matching: .images
        )
        .photosPicker(
            isPresented: $showOcclusionPhotoPicker,
            selection: $occlusionPhotoItem,
            matching: .images
        )
        .photosPicker(
            isPresented: $showReplaceOcclusionPhotoPicker,
            selection: $replaceOcclusionPhotoItem,
            matching: .images
        )
        .onAppear {
            if let card = editingCard {
                selectedDeckId = card.deckId
                front = card.front
                back = card.back
                tags = card.tags
                attachedAssetHashes = card.assetHashes
                if let doc = ImageOcclusionParser.extractDocument(card.front) {
                    occlusionHeaderText = doc.header
                }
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
        .onChange(of: replaceOcclusionPhotoItem) { _, item in
            guard let item else { return }
            Task { await replaceOcclusionPhoto(item) }
        }
        .onChange(of: isOcclusionHeaderFocused) { _, focused in
            if !focused {
                syncOcclusionHeaderToFront()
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

    // MARK: - Top Navigation Toolbar (Document-Level Only)

    @ToolbarContentBuilder
    private var topToolbarContent: some ToolbarContent {
        if let occState = occlusionEditorState {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) {
                    cancelOcclusionMaskEditing()
                }
                .foregroundStyle(.primary)
                .keyboardShortcut(.escape, modifiers: [])
            }
            ToolbarItem(placement: .principal) {
                occlusionStatusPill(state: occState)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    commitOcclusionMaskEditing()
                }
                .fontWeight(.semibold)
                .disabled(occState.maskCount == 0)
                .keyboardShortcut(.return, modifiers: .command)
            }
        } else {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) {
                    dismissKeyboard()
                    dismiss()
                }
                .foregroundStyle(.primary)
                .keyboardShortcut(areCaptureShortcutsEnabled ? KeyboardShortcut(.escape, modifiers: []) : nil)
            }
            ToolbarItem(placement: .principal) {
                deckPickerPill
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    syncOcclusionHeaderToFront()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                        isPreview.toggle()
                    }
                    if isPreview {
                        dismissKeyboard()
                    }
                } label: {
                    Image(systemName: isPreview ? "pencil" : "eye")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isPreview ? RemColor.accent : .primary)
                }
                .hoverEffect(.highlight)
                .help(isPreview ? "Edit card (⌘P)" : "Preview card (⌘P)")
                .accessibilityLabel(isPreview ? "Edit card" : "Preview card")
                .keyboardShortcut(areCaptureShortcutsEnabled ? KeyboardShortcut("p", modifiers: .command) : nil)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isSaving ? "Saving…" : "Save") {
                    Task { await save() }
                }
                .fontWeight(.semibold)
                .disabled(!canSave)
                .keyboardShortcut(areCaptureShortcutsEnabled ? KeyboardShortcut(.return, modifiers: .command) : nil)
            }
        }
    }

    private func occlusionStatusPill(state: ImageOcclusionEditorState) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "rectangle.dashed")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(RemColor.accent)
            Text(state.maskCount == 0 ? "Draw masks" : state.compactSummaryText)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(RemColor.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .modifier(NativeToolbarPillSurfaceModifier(interactive: false))
        .accessibilityLabel(state.statusSummaryText)
    }

    // MARK: - Keyboard Shortcuts

    @ViewBuilder
    private var captureKeyboardShortcuts: some View {
        Group {
            if !showDeleteConfirm {
                if let occState = occlusionEditorState {
                    Button("Undo") { occState.undo() }
                        .keyboardShortcut("z", modifiers: .command)
                        .disabled(!occState.canUndo)
                    Button("Redo") { occState.redo() }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .disabled(!occState.canRedo)
                    Button("Delete selected masks") { occState.deleteSelected() }
                        .keyboardShortcut(.delete, modifiers: [])
                        .disabled(!occState.canDelete)
                    Button("Rectangle tool") { occState.shape = .rect }
                        .keyboardShortcut("r", modifiers: [])
                    Button("Ellipse tool") { occState.shape = .ellipse }
                        .keyboardShortcut("e", modifiers: [])
                    Button("Toggle hide mode") { occState.toggleMode() }
                        .keyboardShortcut("h", modifiers: [])
                    if occState.canGroup {
                        Button("Group selected masks") { occState.groupSelected() }
                            .keyboardShortcut("g", modifiers: [])
                    }
                } else if !isPreview && activeEditorField != nil {
                    Button("Undo") { performUndo() }
                        .keyboardShortcut("z", modifiers: .command)
                        .disabled(!activeCanUndo)
                    Button("Redo") { performRedo() }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .disabled(!activeCanRedo)
                    Button("Bold") { applyFormat(.bold) }
                        .keyboardShortcut("b", modifiers: .command)
                    Button("Italic") { applyFormat(.italic) }
                        .keyboardShortcut("i", modifiers: .command)
                    Button("Inline code") { applyFormat(.inlineCode) }
                        .keyboardShortcut("e", modifiers: .command)
                    Button("Code block") { applyFormat(.codeBlock) }
                        .keyboardShortcut("c", modifiers: [.command, .option])
                    Button("Bullet list") { applyFormat(.bulletList) }
                        .keyboardShortcut("l", modifiers: [.command, .shift])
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
                Text(DeckTreeBuilder.displayPath(deck.name))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(RemColor.text)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5.5)
            .modifier(NativeToolbarPillSurfaceModifier(interactive: false))
        } else {
            Menu {
                ForEach(appState.decks, id: \.id) { deck in
                    Button {
                        selectedDeckId = deck.id
                    } label: {
                        if deck.id == selectedDeckId {
                            Label(DeckTreeBuilder.displayPath(deck.name), systemImage: "checkmark")
                        } else {
                            Text(DeckTreeBuilder.displayPath(deck.name))
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(hexString: selectedDeck?.color ?? RemColor.deckPalette[0]))
                        .frame(width: 7, height: 7)
                    Text(selectedDeck.map { DeckTreeBuilder.displayPath($0.name) } ?? "Select deck")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(RemColor.text)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(RemColor.muted)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .modifier(NativeToolbarPillSurfaceModifier(interactive: true))
            }
        }
    }

    // MARK: - Unified Paper Canvas

    private var cardScrollCanvas: some View {
        let shortHeight = viewportMetrics.isShortViewport
        return ScrollView {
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
        .environment(\.remViewportHeight, viewportMetrics.unobstructedHeight)
        .scrollDismissesKeyboard(.interactively)
    }

    private func paperCanvas(compactHeight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(isOcclusionNote ? "IMAGE OCCLUSION" : (isClozeNote ? "CLOZE TEXT" : "QUESTION"))
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(RemColor.muted)
                Spacer()
                if isOcclusionNote {
                    let count = occlusionIndices.count
                    Text("\(count) \(count == 1 ? "card" : "cards")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RemColor.muted)
                }
            }
            .padding(.bottom, compactHeight ? 6 : 8)
            .id("front")

            if let doc = occlusionDoc {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Optional diagram title…", text: $occlusionHeaderText)
                        .font(.headline)
                        .foregroundStyle(RemColor.text)
                        .focused($isOcclusionHeaderFocused)
                        .submitLabel(.done)
                        .onSubmit {
                            syncOcclusionHeaderToFront()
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
                        openInSheetOcclusion(doc: doc)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Edit occlusion masks (\(occlusionIndices.count) \(occlusionIndices.count == 1 ? "card" : "cards"))")
                }
                .padding(.vertical, 2)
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
                            lastActiveField = .front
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
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(RemColor.muted)
                .padding(.bottom, compactHeight ? 6 : 8)
                .id("back")

            AutoSizingMarkdownTextView(
                text: $back,
                placeholder: (isClozeNote || isOcclusionNote) ? "Optional extra context shown after reveal…" : "Write a concise recall answer…",
                font: .systemFont(ofSize: 15.5, weight: .regular),
                minHeight: compactHeight ? 68 : 110,
                controller: backController,
                onFocusChange: { focused in
                    if focused {
                        activeEditorField = .back
                        lastActiveField = .back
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
                            let canPromote = !isEditing
                                && !isOcclusionNote
                                && front.contains("asset:\(hash)")
                            CaptureAssetThumbnail(
                                hash: hash,
                                store: appState.store,
                                canPromoteToOcclusion: canPromote,
                                onPromoteToOcclusion: {
                                    promoteAttachedPhotoToOcclusion(hash: hash)
                                },
                                onRemove: {
                                    removeAttachment(hash: hash)
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .padding(.top, compactHeight ? 10 : 14)
            }

            tagsRow
                .padding(.top, compactHeight ? 10 : 18)
                .id("tags")

            if isEditing {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Text("Delete Card")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RemColor.danger)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .padding(.top, compactHeight ? 12 : 20)
            }
        }
    }

    private var tagsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    HStack(spacing: 4) {
                        Text("#\(tag)")
                            .font(.caption.weight(.medium))
                        Button {
                            tags.removeAll { $0 == tag }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .padding(4)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove tag #\(tag)")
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
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RemColor.faint)
                    TextField("add tag", text: $newTagText)
                        .font(.caption)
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
            Text(previewLabel)
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(RemColor.muted)
                .padding(.bottom, 10)

            RemMarkdownView(
                markdown: front.isEmpty ? "_Empty question_" : front,
                store: appState.store,
                baseFontSize: appState.cardTextSize.questionSize,
                codeFontSize: appState.cardTextSize.codeSize,
                textColor: RemColor.text,
                baseWeight: .medium,
                clozeIndex: previewCloze,
                clozeRevealed: false
            )

            if previewCloze == nil || !back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider()
                    .overlay(RemColor.border)
                    .padding(.vertical, 16)

                Text(previewCloze != nil ? "EXTRA" : "ANSWER")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(RemColor.muted)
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

    // MARK: - Single Unified Bottom Capsule (Concept A+)

    @ViewBuilder
    private func unifiedBottomCapsule(scrollProxy: ScrollViewProxy) -> some View {
        if let occState = occlusionEditorState {
            RemUnifiedCapsuleToolbar(
                metrics: viewportMetrics,
                accessibilityLabel: "Image occlusion toolbar"
            ) {
                leadingUndoRedoCluster
            } center: {
                occlusionCenterContent(state: occState)
            } trailing: {
                occlusionTrailingContent(state: occState)
            }
        } else {
            RemUnifiedCapsuleToolbar(
                metrics: viewportMetrics,
                accessibilityLabel: isFormatBarMode ? "Formatting toolbar" : "Editor toolbar"
            ) {
                leadingUndoRedoCluster
            } center: {
                if viewportMetrics.isRegularWidth {
                    regularCardCenterContent(scrollProxy: scrollProxy)
                } else if isFormatBarMode {
                    compactFormatCenterContent
                } else {
                    compactTypingCenterContent(scrollProxy: scrollProxy)
                }
            } trailing: {
                cardTrailingContent
            }
        }
    }

    @ViewBuilder
    private var leadingUndoRedoCluster: some View {
        let showRedo = viewportMetrics.isRegularWidth || activeCanRedo
        HStack(spacing: viewportMetrics.isNarrowSlideOver ? 0 : 2) {
            RemToolbarIconButton(
                systemName: "arrow.uturn.backward",
                label: "Undo",
                tooltip: "Undo (⌘Z)",
                isDisabled: !activeCanUndo,
                barHeight: viewportMetrics.barHeight,
                compact: viewportMetrics.isNarrowSlideOver
            ) {
                performUndo()
            }

            if showRedo {
                RemToolbarIconButton(
                    systemName: "arrow.uturn.forward",
                    label: "Redo",
                    tooltip: "Redo (⌘⇧Z)",
                    isDisabled: !activeCanRedo,
                    barHeight: viewportMetrics.barHeight,
                    compact: viewportMetrics.isNarrowSlideOver
                ) {
                    performRedo()
                }
            }

            RemToolbarDivider()
        }
    }

    // MARK: Card Toolbar Content

    private var insertMediaMenu: some View {
        Menu {
            Button {
                pendingPhotoTargetField = activeEditorField ?? lastActiveField
                showPhotoPicker = true
            } label: {
                Label("Attach Photo", systemImage: "photo")
            }

            if !isEditing && !isOcclusionNote {
                Button {
                    showOcclusionPhotoPicker = true
                } label: {
                    Label("Image Occlusion…", systemImage: "rectangle.dashed")
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: viewportMetrics.isNarrowSlideOver ? 15 : 16, weight: .semibold))
                .foregroundStyle(RemColor.text)
                .frame(width: viewportMetrics.isNarrowSlideOver ? 32 : 34, height: min(32, max(28, viewportMetrics.barHeight - 8)))
                .frame(minWidth: viewportMetrics.isNarrowSlideOver ? 38 : 40, minHeight: max(viewportMetrics.barHeight, 38))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help("Insert photo or image occlusion")
        .accessibilityLabel("Insert media")
        .accessibilityShowsLargeContentViewer {
            Label("Insert media", systemImage: "plus")
        }
    }

    private var extendedFormatMenu: some View {
        Menu {
            Button {
                applyFormat(.strikethrough)
            } label: {
                Label("Strikethrough", systemImage: "strikethrough")
            }

            Menu {
                Button("Heading 1") { applyFormat(.heading(level: 1)) }
                Button("Heading 2") { applyFormat(.heading(level: 2)) }
                Button("Heading 3") { applyFormat(.heading(level: 3)) }
            } label: {
                Label("Heading", systemImage: "textformat.size")
            }

            Button {
                applyFormat(.orderedList)
            } label: {
                Label("Numbered List", systemImage: "list.number")
            }

            Button {
                applyFormat(.blockquote)
            } label: {
                Label("Blockquote", systemImage: "text.quote")
            }

            Button {
                applyFormat(.inlineMath)
            } label: {
                Label("Math ($…$)", systemImage: "function")
            }

            Button {
                applyFormat(.link)
            } label: {
                Label("Link", systemImage: "link")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(RemColor.muted)
                .frame(width: 32, height: min(32, max(28, viewportMetrics.barHeight - 8)))
                .frame(minWidth: 38, minHeight: max(viewportMetrics.barHeight, 38))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help("More formatting")
        .accessibilityLabel("More formatting")
        .accessibilityShowsLargeContentViewer {
            Label("More formatting", systemImage: "ellipsis")
        }
    }

    @ViewBuilder
    private func regularCardCenterContent(scrollProxy: ScrollViewProxy) -> some View {
        insertMediaMenu

        RemToolbarIconButton(
            text: "#",
            label: "Add tag",
            tooltip: "Add tag",
            isActive: isTagFieldFocused,
            barHeight: viewportMetrics.barHeight
        ) {
            focusTags(scrollProxy: scrollProxy)
        }

        if activeEditorField != nil {
            RemToolbarDivider()
            formattingButtonsRow
            if activeEditorField == .front && canInsertCloze && !isOcclusionNote {
                clozeToolbarButton
            }
            extendedFormatMenu
        }

        if shouldShowFieldJump {
            RemToolbarDivider()
            fieldJumpPill(scrollProxy: scrollProxy)
        }
    }

    @ViewBuilder
    private func compactTypingCenterContent(scrollProxy: ScrollViewProxy) -> some View {
        insertMediaMenu

        if activeEditorField == .front && canInsertCloze && !isOcclusionNote {
            clozeToolbarButton
        }

        if activeEditorField != nil {
            RemToolbarIconButton(
                text: "Aa",
                label: "Format text",
                tooltip: "Format text",
                isActive: hasUserTextSelection,
                barHeight: viewportMetrics.barHeight,
                compact: viewportMetrics.isNarrowSlideOver
            ) {
                manualFormatMode = true
                postVoiceOverAnnouncement("Formatting tools")
            }
        }

        RemToolbarIconButton(
            text: "#",
            label: "Add tag",
            tooltip: "Add tag",
            isActive: isTagFieldFocused,
            barHeight: viewportMetrics.barHeight,
            compact: viewportMetrics.isNarrowSlideOver
        ) {
            focusTags(scrollProxy: scrollProxy)
        }

        if shouldShowFieldJump {
            fieldJumpPill(scrollProxy: scrollProxy)
        }
    }

    @ViewBuilder
    private var compactFormatCenterContent: some View {
        formattingButtonsRow

        if activeEditorField == .front && canInsertCloze && !isOcclusionNote {
            clozeToolbarButton
        }

        extendedFormatMenu
    }

    @ViewBuilder
    private var formattingButtonsRow: some View {
        let marks = activeController?.activeMarks ?? []
        let compact = viewportMetrics.isNarrowSlideOver
        let h = viewportMetrics.barHeight

        RemToolbarIconButton(
            systemName: "bold",
            label: "Bold",
            tooltip: "Bold (⌘B)",
            isActive: marks.contains(.bold),
            barHeight: h,
            compact: compact
        ) {
            applyFormat(.bold)
        }

        RemToolbarIconButton(
            systemName: "italic",
            label: "Italic",
            tooltip: "Italic (⌘I)",
            isActive: marks.contains(.italic),
            barHeight: h,
            compact: compact
        ) {
            applyFormat(.italic)
        }

        RemToolbarIconButton(
            systemName: "chevron.left.forwardslash.chevron.right",
            label: "Inline code",
            tooltip: "Inline code (⌘E)",
            isActive: marks.contains(.inlineCode),
            barHeight: h,
            compact: compact
        ) {
            applyFormat(.inlineCode)
        }

        RemToolbarIconButton(
            systemName: "curlybraces",
            label: "Code block",
            tooltip: "Code block (⌘⌥C)",
            isActive: marks.contains(.codeBlock),
            barHeight: h,
            compact: compact
        ) {
            applyFormat(.codeBlock)
        }

        RemToolbarIconButton(
            systemName: "list.bullet",
            label: "Bullet list",
            tooltip: "Bullet list (⌘⇧L)",
            isActive: marks.contains(.bulletList),
            barHeight: h,
            compact: compact
        ) {
            applyFormat(.bulletList)
        }
    }

    private var clozeToolbarButton: some View {
        RemToolbarIconButton(
            text: "[…]",
            monospaced: true,
            label: "Insert cloze deletion",
            tooltip: "Cloze deletion (⌘⇧C)",
            tint: RemColor.accent,
            barHeight: viewportMetrics.barHeight,
            compact: viewportMetrics.isNarrowSlideOver
        ) {
            applyFormat(.cloze(index: ClozeRenderer.nextIndex(in: front)))
        }
    }

    private var shouldShowFieldJump: Bool {
        activeEditorField == .front
            || ((activeEditorField == .back || isTagFieldFocused) && !isOcclusionNote)
    }

    @ViewBuilder
    private func fieldJumpPill(scrollProxy: ScrollViewProxy) -> some View {
        if activeEditorField == .front {
            RemToolbarPillButton(
                title: viewportMetrics.isNarrowSlideOver ? nil : "Answer",
                systemImage: "arrow.down",
                accessibilityLabel: "Jump to Answer",
                tooltip: "Jump to Answer",
                style: .subtle,
                barHeight: viewportMetrics.barHeight
            ) {
                backController.focus()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    scrollProxy.scrollTo("back", anchor: .top)
                }
            }
        } else if (activeEditorField == .back || isTagFieldFocused) && !isOcclusionNote {
            RemToolbarPillButton(
                title: viewportMetrics.isNarrowSlideOver ? nil : "Question",
                systemImage: "arrow.up",
                accessibilityLabel: "Jump to Question",
                tooltip: "Jump to Question",
                style: .subtle,
                barHeight: viewportMetrics.barHeight
            ) {
                frontController.focus()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    scrollProxy.scrollTo("front", anchor: .top)
                }
            }
        }
    }

    @ViewBuilder
    private var cardTrailingContent: some View {
        if isFormatBarMode {
            HStack(spacing: 2) {
                RemToolbarDivider()
                RemToolbarPillButton(
                    title: nil,
                    systemImage: "checkmark",
                    accessibilityLabel: "Exit formatting",
                    tooltip: "Exit formatting",
                    style: .accent,
                    barHeight: viewportMetrics.barHeight
                ) {
                    manualFormatMode = false
                    postVoiceOverAnnouncement("Typing tools")
                }
            }
        } else if keyboardObserver.isSoftwareKeyboardVisible {
            HStack(spacing: 2) {
                RemToolbarDivider()
                RemToolbarIconButton(
                    systemName: "keyboard.chevron.compact.down",
                    label: "Hide keyboard",
                    tooltip: "Hide keyboard",
                    tint: RemColor.muted,
                    barHeight: viewportMetrics.barHeight,
                    compact: viewportMetrics.isNarrowSlideOver
                ) {
                    dismissKeyboard()
                }
            }
        }
    }

    // MARK: Occlusion Toolbar Content (Unified Capsule)

    @ViewBuilder
    private func occlusionCenterContent(state: ImageOcclusionEditorState) -> some View {
        if state.selectedIndices.isEmpty {
            let shapeBinding = Binding<OcclusionShapeType>(
                get: { state.shape },
                set: { state.shape = $0 }
            )
            RemToolbarSegmentedToggle(
                selection: shapeBinding,
                options: [
                    RemToolbarSegmentedOption(
                        value: .rect,
                        systemImage: "rectangle.dashed",
                        label: "Rectangle mask tool",
                        shortTitle: "Rect"
                    ),
                    RemToolbarSegmentedOption(
                        value: .ellipse,
                        systemImage: "oval.dashed",
                        label: "Ellipse mask tool",
                        shortTitle: "Ellipse"
                    ),
                ],
                showTitles: viewportMetrics.isRegularWidth,
                barHeight: viewportMetrics.barHeight
            )

            let isHideAll = state.block.mode == .hideAll
            let modeTitle: String = {
                if viewportMetrics.isNarrowSlideOver {
                    return isHideAll ? "All" : "One"
                }
                return isHideAll ? "Hide all" : "Hide one"
            }()

            RemToolbarPillButton(
                title: modeTitle,
                systemImage: isHideAll ? "eye.slash" : "eye",
                accessibilityLabel: isHideAll ? "Mode: Hide all masks. Tap to switch to Hide one." : "Mode: Hide one mask. Tap to switch to Hide all.",
                tooltip: "Toggle Hide all / Hide one (H)",
                style: .subtle,
                barHeight: viewportMetrics.barHeight
            ) {
                state.toggleMode()
            }
        } else {
            if !viewportMetrics.isNarrowSlideOver {
                Text("\(state.selectedIndices.count) sel")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(RemColor.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RemColor.accentTint, in: Capsule())
                    .accessibilityHidden(true)
            }

            if state.canGroup {
                RemToolbarPillButton(
                    title: viewportMetrics.isNarrowSlideOver ? nil : "Group",
                    systemImage: "rectangle.on.rectangle",
                    accessibilityLabel: "Group selected masks",
                    tooltip: "Group selected masks (G)",
                    style: .accent,
                    barHeight: viewportMetrics.barHeight
                ) {
                    state.groupSelected()
                }
            }

            if state.canUngroup {
                RemToolbarPillButton(
                    title: viewportMetrics.isNarrowSlideOver ? nil : "Ungroup",
                    systemImage: "rectangle.split.2x1",
                    accessibilityLabel: "Ungroup selected masks",
                    tooltip: "Ungroup selected masks",
                    style: .subtle,
                    barHeight: viewportMetrics.barHeight
                ) {
                    state.ungroupSelected()
                }
            }

            RemToolbarPillButton(
                title: viewportMetrics.isNarrowSlideOver ? nil : "Delete",
                systemImage: "trash",
                accessibilityLabel: "Delete selected masks",
                tooltip: "Delete selected masks",
                style: .destructive,
                barHeight: viewportMetrics.barHeight
            ) {
                state.deleteSelected()
            }

            RemToolbarIconButton(
                systemName: "xmark",
                label: "Clear mask selection",
                tooltip: "Clear selection",
                tint: RemColor.muted,
                barHeight: viewportMetrics.barHeight,
                compact: viewportMetrics.isNarrowSlideOver
            ) {
                state.clearSelection()
            }
        }
    }

    private func occlusionTrailingContent(state: ImageOcclusionEditorState) -> some View {
        HStack(spacing: 2) {
            RemToolbarDivider()
            Menu {
                Button {
                    showReplaceOcclusionPhotoPicker = true
                } label: {
                    Label("Replace Photo…", systemImage: "photo.badge.arrow.down")
                }

                if !isEditing {
                    Button {
                        switchOcclusionDraftToTextCard(block: state.block)
                    } label: {
                        Label("Switch to Text Card", systemImage: "doc.plaintext")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RemColor.muted)
                    .frame(width: 32, height: min(32, max(28, viewportMetrics.barHeight - 8)))
                    .frame(minWidth: 38, minHeight: max(viewportMetrics.barHeight, 38))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .help("Diagram options")
            .accessibilityLabel("Diagram options")
            .accessibilityShowsLargeContentViewer {
                Label("Diagram options", systemImage: "ellipsis")
            }
        }
    }

    // MARK: - Actions

    private func focusTags(scrollProxy: ScrollViewProxy) {
        isTagFieldFocused = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            scrollProxy.scrollTo("tags", anchor: .bottom)
        }
    }

    private func applyFormat(_ action: MarkdownFormatAction) {
        let hadUserSelection = hasUserTextSelection
        if activeEditorField == .front {
            frontController.apply(action, binding: $front)
        } else {
            backController.apply(action, binding: $back)
        }
        if hadUserSelection {
            manualFormatMode = false
            hasTextSelection = false
        }
    }

    private func performUndo() {
        if let occState = occlusionEditorState {
            occState.undo()
            return
        }
        if activeEditorField == .front {
            frontController.undo(binding: $front)
        } else if activeEditorField == .back {
            backController.undo(binding: $back)
        }
    }

    private func performRedo() {
        if let occState = occlusionEditorState {
            occState.redo()
            return
        }
        if activeEditorField == .front {
            frontController.redo(binding: $front)
        } else if activeEditorField == .back {
            backController.redo(binding: $back)
        }
    }

    private func dismissKeyboard() {
        frontController.blur()
        backController.blur()
        isOcclusionHeaderFocused = false
        isTagFieldFocused = false
        activeEditorField = nil
        manualFormatMode = false
        hasTextSelection = false
    }

    private func postVoiceOverAnnouncement(_ message: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        AccessibilityNotification.Announcement(message).post()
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

    // MARK: - In-Sheet Image Occlusion Transitions

    private func openInSheetOcclusion(doc: OcclusionDocument) {
        syncOcclusionHeaderToFront()
        dismissKeyboard()
        occlusionDraftHeader = occlusionHeaderText
        occlusionDraftFooter = doc.footer
        occlusionEditorState = ImageOcclusionEditorState(block: doc.block)
        postVoiceOverAnnouncement("Editing occlusion masks")
    }

    private func cancelOcclusionMaskEditing() {
        occlusionEditorState = nil
    }

    private func commitOcclusionMaskEditing() {
        guard let state = occlusionEditorState else { return }
        front = ImageOcclusionParser.composeDocument(
            header: occlusionDraftHeader,
            block: state.block,
            footer: occlusionDraftFooter,
            syncAltFromHeader: true
        )
        occlusionHeaderText = occlusionDraftHeader
        if let hash = state.block.assetHash, !attachedAssetHashes.contains(hash) {
            attachedAssetHashes.append(hash)
        }
        occlusionEditorState = nil
        postVoiceOverAnnouncement("Occlusion masks saved")
    }

    private func syncOcclusionHeaderToFront() {
        guard let doc = occlusionDoc else { return }
        let updated = ImageOcclusionParser.composeDocument(
            header: occlusionHeaderText,
            block: doc.block,
            footer: doc.footer,
            syncAltFromHeader: true
        )
        if front != updated {
            front = updated
        }
    }

    private func switchOcclusionDraftToTextCard(block: OcclusionBlock) {
        let parts = [occlusionDraftHeader, "![](\(block.image))", occlusionDraftFooter]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        front = parts.joined(separator: "\n\n")
        if let hash = block.assetHash, !attachedAssetHashes.contains(hash) {
            attachedAssetHashes.append(hash)
        }
        occlusionHeaderText = ""
        occlusionEditorState = nil
    }

    private func promoteAttachedPhotoToOcclusion(hash: String) {
        guard !isEditing, !isOcclusionNote else { return }
        let withoutPromoted = MarkdownFormatter.removeAssetReference(hash: hash, from: front)
        let hadCloze = !ClozeRenderer.extractIndices(withoutPromoted).isEmpty
        let cleanHeader = Self.stripClozeSyntax(from: withoutPromoted)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        dismissKeyboard()
        occlusionDraftHeader = cleanHeader
        occlusionDraftFooter = ""
        occlusionEditorState = ImageOcclusionEditorState(
            block: OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideAll, masks: [])
        )
        if hadCloze {
            appState.showToast("Cloze tags flattened for Image Occlusion")
        }
    }

    private static func stripClozeSyntax(from text: String) -> String {
        let spans = ClozeRenderer.parseSpans(text)
        guard !spans.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for span in spans {
            result.append(contentsOf: text[cursor..<span.range.lowerBound])
            result.append(span.answer)
            cursor = span.range.upperBound
        }
        result.append(contentsOf: text[cursor..<text.endIndex])
        return result
    }

    private func startOcclusionFromPhoto(_ item: PhotosPickerItem) async {
        defer { occlusionPhotoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            let hash = try await appState.store.putAsset(mime: mime, bytes: data)
            let strippedImages = front
                .replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
            let plainTitle = Self.stripClozeSyntax(from: strippedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            dismissKeyboard()
            occlusionDraftHeader = plainTitle
            occlusionDraftFooter = ""
            occlusionEditorState = ImageOcclusionEditorState(
                block: OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideAll, masks: [])
            )
        } catch {
            appState.showToast("Could not load photo: \(error.remDisplayMessage)")
        }
    }

    private func replaceOcclusionPhoto(_ item: PhotosPickerItem) async {
        defer { replaceOcclusionPhotoItem = nil }
        guard let state = occlusionEditorState else { return }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            let hash = try await appState.store.putAsset(mime: mime, bytes: data)
            state.replaceImage(hash: hash)
            if !attachedAssetHashes.contains(hash) {
                attachedAssetHashes.append(hash)
            }
            appState.showToast("Diagram photo replaced")
        } catch {
            appState.showToast("Could not replace photo: \(error.remDisplayMessage)")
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
            let targetField = activeEditorField ?? pendingPhotoTargetField
            if targetField == .front && !isOcclusionNote {
                frontController.insertTextAtSavedRange(markdown, binding: $front)
            } else {
                backController.insertTextAtSavedRange(markdown, binding: $back)
            }
            appState.showToast("Photo attached")
        } catch {
            appState.showToast("Could not attach photo: \(error.remDisplayMessage)")
        }
    }

    private func removeAttachment(hash: String) {
        attachedAssetHashes.removeAll { $0 == hash }
        front = MarkdownFormatter.removeAssetReference(hash: hash, from: front)
        back = MarkdownFormatter.removeAssetReference(hash: hash, from: back)
    }

    private func save() async {
        syncOcclusionHeaderToFront()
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

/// Real photo or audio thumbnail tile shown inside `QuickCaptureSheet` with optional 1-tap Occlude promotion.
private struct CaptureAssetThumbnail: View {
    let hash: String
    let store: RemStore
    var canPromoteToOcclusion: Bool = false
    var onPromoteToOcclusion: (() -> Void)? = nil
    let onRemove: () -> Void

    @State private var loaded: CachedAssetImage?
    @State private var isAudio: Bool = false
    @State private var isImageAsset: Bool = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack(alignment: .bottom) {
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
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(RemColor.borderStrong, lineWidth: 1)
                )

                if canPromoteToOcclusion, !isAudio, isImageAsset, let onPromoteToOcclusion {
                    Button(action: onPromoteToOcclusion) {
                        Text("Occlude")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(RemColor.accent.opacity(0.92), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 4)
                    .accessibilityLabel("Create image occlusion from photo")
                }
            }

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
            if let asset = try? await store.getAsset(hash: hash) {
                let mime = asset.mime.lowercased()
                if mime.hasPrefix("audio/") {
                    isAudio = true
                    isImageAsset = false
                    loaded = nil
                    return
                }
                isImageAsset = mime.hasPrefix("image/")
            } else {
                isImageAsset = false
            }
            isAudio = false
            loaded = await AssetImageCache.shared.load(hash: hash, store: store)
            if loaded != nil {
                isImageAsset = true
            }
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

private struct NativeToolbarPillSurfaceModifier: ViewModifier {
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.interactive(), in: Capsule())
            } else {
                content.glassEffect(.regular, in: Capsule())
            }
        } else {
            content
                .background(RemColor.bgInset, in: Capsule())
                .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 1))
        }
    }
}
