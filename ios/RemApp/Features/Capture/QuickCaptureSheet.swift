import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Modern Quiet Paper card editor for iPhone, iPhone Duo, and iPad:
/// - Incremental TextKit 2 live-styled Markdown / Cloze / Math / Code editing
/// - Adaptive single-column mobile & iPad side-by-side Live Preview
/// - Zero-modal-trap floating Liquid Glass toolbar
/// - Seamless in-sheet Image Occlusion, audio/photo attachments, wrapping tags & deck suggestions
struct QuickCaptureSheet: View {
    @Bindable var appState: AppState
    let initialDeckId: String?
    let editingCard: CardDto?
    let onSaved: (() -> Void)?
    private let initialActiveField: CardEditorField?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum PendingModalAction {
        case photoPicker
        case occlusionPhotoPicker
        case audioImporter
        case deleteConfirm
        case discardConfirm
    }

    @State private var viewModel: CardEditorViewModel
    @State private var viewportMetrics = RemViewportMetrics()
    @State private var hasMeasuredViewport: Bool = false
    @State private var hasAutoFocusedOnAppear: Bool = false
    @State private var isSheetVisible: Bool = false
    @State private var pendingModalAction: PendingModalAction? = nil
    @State private var showOcclusionDiscardConfirm: Bool = false
    @State private var keyboardObserver = KeyboardObserver()
    @FocusState private var isOcclusionHeaderFocused: Bool
    @FocusState private var isTagFieldFocused: Bool

    init(
        appState: AppState,
        initialDeckId: String?,
        editingCard: CardDto?,
        onSaved: (() -> Void)?,
        initialPreviewMode: CardEditorPreviewMode = .write,
        initialActiveField: CardEditorField? = nil,
        initialShowFormatPanel: Bool = false
    ) {
        self.appState = appState
        self.initialDeckId = initialDeckId
        self.editingCard = editingCard
        self.onSaved = onSaved
        self.initialActiveField = initialActiveField
        let vm = CardEditorViewModel(
            initialDeckId: initialDeckId,
            editingCard: editingCard,
            initialShowFormatPanel: initialShowFormatPanel
        )
        vm.previewMode = initialPreviewMode
        if let initialActiveField {
            vm.activeEditorField = initialActiveField
            vm.lastActiveField = initialActiveField
        }
        _viewModel = State(initialValue: vm)
    }

    private var compactFormatPanelBinding: Binding<Bool> {
        Binding(
            get: {
                viewModel.isFormatPanelPresented
                    && !viewportMetrics.isRegularWidth
                    && !viewModel.isFullPreview
                    && !viewModel.isEditingOcclusionMasks
            },
            set: { next in
                if !next { viewModel.isFormatPanelPresented = false }
            }
        )
    }

    private var regularFormatPanelBinding: Binding<Bool> {
        Binding(
            get: {
                viewModel.isFormatPanelPresented
                    && viewportMetrics.isRegularWidth
                    && !viewModel.isFullPreview
                    && !viewModel.isEditingOcclusionMasks
            },
            set: { next in
                if !next { viewModel.isFormatPanelPresented = false }
            }
        )
    }

    private var compactFormatPanelPreferredDetent: PresentationDetent {
        let available = viewportMetrics.unobstructedHeight
        if available >= 760 {
            let clamped = min(410, (available * 0.55).rounded())
            return .height(clamped)
        }
        return .medium
    }

    private var compactFormatPanelDetents: Set<PresentationDetent> {
        [compactFormatPanelPreferredDetent, .large]
    }

    private var regularFormatPanelHeight: CGFloat {
        let targetField = viewModel.effectiveEditorField ?? viewModel.lastActiveField
        let showClozeHint = targetField == .front
            && viewModel.canInsertCloze
            && !viewModel.isOcclusionNote
        let preferred: CGFloat = showClozeHint ? 410 : 356
        let scaledPreferred: CGFloat = dynamicTypeSize >= .xLarge ? preferred + 36 : preferred
        let maxAllowed = max(300, (viewportMetrics.unobstructedHeight * 0.62).rounded())
        return min(scaledPreferred, maxAllowed)
    }

    private var areCaptureShortcutsEnabled: Bool {
        !viewModel.isSaving
            && !viewModel.isEditingOcclusionMasks
            && !viewModel.showDeleteConfirm
            && !viewModel.showDiscardConfirm
            && !showOcclusionDiscardConfirm
    }

    private var selectedDeck: DeckDto? {
        appState.decks.first { $0.id == viewModel.selectedDeckId }
    }

    static func shouldShowBottomToolbar(
        isEditingOcclusionMasks: Bool,
        isFullPreview: Bool,
        activeEditorField: CardEditorField?,
        isFormatPanelPresented: Bool = false
    ) -> Bool {
        if isEditingOcclusionMasks { return true }
        return !isFullPreview && (activeEditorField != nil || isFormatPanelPresented)
    }

    static func canShowImageOcclusionInMediaMenu(
        activeEditorField: CardEditorField?,
        isEditing: Bool,
        isOcclusionNote: Bool,
        isClozeNote: Bool = false
    ) -> Bool {
        activeEditorField == .front && !isEditing && !isOcclusionNote && !isClozeNote
    }

    private var showBottomCapsule: Bool {
        Self.shouldShowBottomToolbar(
            isEditingOcclusionMasks: viewModel.isEditingOcclusionMasks,
            isFullPreview: viewModel.isFullPreview,
            activeEditorField: viewModel.activeEditorField,
            isFormatPanelPresented: viewModel.isFormatPanelPresented
        )
    }

    private var shouldShowFieldJump: Bool {
        viewModel.effectiveEditorField == .front
            || (viewModel.effectiveEditorField == .back && !viewModel.isOcclusionNote)
    }

    private var useTightToolbarIcons: Bool {
        viewportMetrics.isNarrowSlideOver || (!viewportMetrics.isRegularWidth && viewportMetrics.width < 385)
    }

    private var shouldScrollCompactCardCenter: Bool {
        guard !viewportMetrics.isRegularWidth else { return false }
        if viewportMetrics.isNarrowSlideOver || dynamicTypeSize >= .xLarge {
            return true
        }
        if viewportMetrics.width < 385 {
            return true
        }
        return viewportMetrics.width < 410
            && viewModel.activeCanRedo
            && keyboardObserver.isSoftwareKeyboardVisible
    }

    private var useCompactJumpIconOnly: Bool {
        guard !viewportMetrics.isRegularWidth else { return false }
        return viewportMetrics.isNarrowSlideOver
            || dynamicTypeSize >= .xLarge
            || (viewportMetrics.width < 410 && viewModel.activeCanRedo && keyboardObserver.isSoftwareKeyboardVisible)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scrollProxy in
                ZStack {
                    if let occState = viewModel.occlusionEditorState {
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
                            .disabled(viewModel.isSaving)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .remToastOverlay(appState: appState)
                .background(viewModel.isEditingOcclusionMasks ? RemColor.bg : RemColor.groupedBg)
                .background {
                    captureKeyboardShortcuts
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    topToolbarContent
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showBottomCapsule {
                        unifiedBottomCapsule(scrollProxy: scrollProxy)
                            .disabled(viewModel.isSaving)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .move(edge: .bottom).combined(with: .opacity)
                            )
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showBottomCapsule)
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: viewModel.isEditingOcclusionMasks)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: viewModel.previewMode)
            }
        }
        .onRemUnobstructedViewportChange { next in
            let crossedRegularBoundary = hasMeasuredViewport && (viewportMetrics.isRegularWidth != next.isRegularWidth)
            hasMeasuredViewport = true
            if viewportMetrics != next {
                viewportMetrics = next
                if crossedRegularBoundary && viewModel.isFormatPanelPresented {
                    viewModel.isFormatPanelPresented = false
                }
                let wasFullPreview = viewModel.isFullPreview
                viewModel.adaptPreviewModeForWidth(isRegularWidth: next.isRegularWidth)
                if !wasFullPreview && viewModel.isFullPreview {
                    dismissKeyboard()
                }
            }
        }
        .interactiveDismissDisabled(viewModel.isSaving || viewModel.isEditingOcclusionMasks || viewModel.hasUnsavedChanges)
        .tint(RemColor.accent)
        .modifier(QuickCapturePresentationSizingModifier())
        .sheet(
            isPresented: compactFormatPanelBinding,
            onDismiss: {
                if let action = pendingModalAction {
                    pendingModalAction = nil
                    triggerModalAction(action)
                }
            }
        ) {
            CardEditorFormatPanel(viewModel: viewModel) {
                viewModel.isFormatPanelPresented = false
            }
            .presentationDetents(compactFormatPanelDetents)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: compactFormatPanelPreferredDetent))
        }
        .photosPicker(
            isPresented: $viewModel.showPhotoPicker,
            selection: $viewModel.selectedPhotoItem,
            matching: .images
        )
        .photosPicker(
            isPresented: $viewModel.showOcclusionPhotoPicker,
            selection: $viewModel.occlusionPhotoItem,
            matching: .images
        )
        .photosPicker(
            isPresented: $viewModel.showReplaceOcclusionPhotoPicker,
            selection: $viewModel.replaceOcclusionPhotoItem,
            matching: .images
        )
        .fileImporter(
            isPresented: $viewModel.showAudioImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await viewModel.attachAudio(from: url, appState: appState) }
            case .failure(let error):
                appState.showToast("Could not import audio: \(error.remDisplayMessage)")
            }
        }
        .onAppear {
            isSheetVisible = true
            viewModel.configureIfNeeded(decks: appState.decks)
            if !hasAutoFocusedOnAppear {
                hasAutoFocusedOnAppear = true
                if !viewModel.isEditing
                    && initialActiveField == nil
                    && !viewModel.isFullPreview
                    && !viewModel.isFormatPanelPresented
                {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        guard isSheetVisible,
                              !viewModel.isFullPreview,
                              !viewModel.isFormatPanelPresented,
                              !viewModel.isEditingOcclusionMasks,
                              viewModel.activeEditorField == nil,
                              !isTagFieldFocused,
                              !isOcclusionHeaderFocused
                        else { return }
                        viewModel.frontController.focus()
                    }
                }
            }
        }
        .onDisappear {
            isSheetVisible = false
            pendingModalAction = nil
            viewModel.cancelPendingMediaTasks()
        }
        .onChange(of: appState.decks.map(\.id)) { _, _ in
            viewModel.updateAvailableDecks(appState.decks)
        }
        .task(id: viewModel.selectedDeckId) {
            await viewModel.loadDeckTagPoolIfNeeded(store: appState.store)
        }
        .onChange(of: viewModel.selectedPhotoItem) { _, item in
            guard let item else { return }
            Task { await viewModel.attachPhoto(item, appState: appState) }
        }
        .onChange(of: viewModel.occlusionPhotoItem) { _, item in
            guard let item else { return }
            dismissKeyboard()
            Task { await viewModel.startOcclusionFromPhoto(item, appState: appState) }
        }
        .onChange(of: viewModel.replaceOcclusionPhotoItem) { _, item in
            guard let item else { return }
            Task { await viewModel.replaceOcclusionPhoto(item, appState: appState) }
        }
        .onChange(of: viewModel.occlusionHeaderText) { _, _ in
            if viewModel.isOcclusionNote {
                viewModel.syncOcclusionHeaderToFront()
            }
        }
        .onChange(of: isOcclusionHeaderFocused) { _, focused in
            if focused {
                viewModel.isFormatPanelPresented = false
            } else {
                viewModel.syncOcclusionHeaderToFront()
            }
        }
        .onChange(of: isTagFieldFocused) { _, focused in
            if focused {
                viewModel.isFormatPanelPresented = false
            }
        }
        .onChange(of: viewModel.activeEditorField) { _, field in
            if field != nil && !viewportMetrics.isRegularWidth && viewModel.isFormatPanelPresented {
                viewModel.isFormatPanelPresented = false
            }
        }
        .confirmationDialog(
            "Discard unsaved changes?",
            isPresented: $viewModel.showDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) {
                dismissKeyboard()
                viewModel.cancelPendingMediaTasks()
                let store = appState.store
                let vm = viewModel
                Task {
                    await vm.cleanupSessionAssetsOnDiscard(store: store)
                }
                dismiss()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your edits to this card have not been saved.")
        }
        .confirmationDialog(
            "Discard mask changes?",
            isPresented: $showOcclusionDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button("Discard Masks", role: .destructive) {
                viewModel.cancelOcclusionMaskEditing(store: appState.store)
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your unsaved occlusion mask edits will be lost.")
        }
        .alert("Delete card?", isPresented: $viewModel.showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task {
                    let deleted = await viewModel.deleteCard(appState: appState, onSaved: onSaved)
                    if deleted { dismiss() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes the card and its review history.")
        }
    }

    // MARK: - Top Navigation Toolbar

    @ToolbarContentBuilder
    private var topToolbarContent: some ToolbarContent {
        if let occState = viewModel.occlusionEditorState {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) {
                    if occState.hasUnsavedChanges {
                        showOcclusionDiscardConfirm = true
                    } else {
                        viewModel.cancelOcclusionMaskEditing(store: appState.store)
                    }
                }
                .foregroundStyle(.primary)
                .keyboardShortcut(showOcclusionDiscardConfirm ? nil : KeyboardShortcut(.escape, modifiers: []))
            }
            ToolbarItem(placement: .principal) {
                occlusionStatusPill(state: occState)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    viewModel.commitOcclusionMaskEditing()
                    postVoiceOverAnnouncement("Occlusion masks saved")
                }
                .fontWeight(.semibold)
                .disabled(occState.maskCount == 0)
                .keyboardShortcut(.return, modifiers: .command)
            }
        } else {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) {
                    requestCancel()
                }
                .foregroundStyle(.primary)
                .disabled(viewModel.isSaving)
                .keyboardShortcut(
                    areCaptureShortcutsEnabled && !viewModel.isFormatPanelPresented
                        ? KeyboardShortcut(.escape, modifiers: [])
                        : nil
                )
            }
            ToolbarItem(placement: .principal) {
                deckPickerPill
                    .disabled(viewModel.isSaving)
            }
            ToolbarItem(placement: .topBarTrailing) {
                let isRegular = viewportMetrics.isRegularWidth
                let isActivePreview = viewModel.previewMode != .write
                let iconName: String = {
                    if isRegular {
                        return viewModel.isSplitPreview ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
                    }
                    return viewModel.isFullPreview ? "pencil" : "eye"
                }()
                let a11yLabel: String = {
                    if isRegular {
                        return viewModel.isSplitPreview ? "Hide live preview" : "Show live split preview"
                    }
                    return viewModel.isFullPreview ? "Edit card" : "Preview card"
                }()

                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        viewModel.togglePreview(isRegularWidth: isRegular)
                    }
                    if viewModel.isFullPreview {
                        dismissKeyboard()
                    }
                } label: {
                    Image(systemName: iconName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isActivePreview ? RemColor.accent : .primary)
                }
                .disabled(viewModel.isSaving)
                .hoverEffect(.highlight)
                .help("\(a11yLabel) (⌘P)")
                .accessibilityLabel(a11yLabel)
                .accessibilityIdentifier("capture.previewToggleButton")
                .keyboardShortcut(areCaptureShortcutsEnabled ? KeyboardShortcut("p", modifiers: .command) : nil)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(viewModel.isSaving ? "Saving…" : "Save") {
                    viewModel.isFormatPanelPresented = false
                    Task {
                        let outcome = await viewModel.save(
                            addAnother: false,
                            appState: appState,
                            onSaved: onSaved
                        )
                        if outcome == .dismiss { dismiss() }
                    }
                }
                .fontWeight(.semibold)
                .disabled(!viewModel.canSave)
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
            if !viewModel.isSaving
                && !viewModel.showDeleteConfirm
                && !viewModel.showDiscardConfirm
                && !showOcclusionDiscardConfirm
            {
                if let occState = viewModel.occlusionEditorState {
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
                } else {
                    if viewModel.isFormatPanelPresented {
                        Button("Close formatting") {
                            viewModel.isFormatPanelPresented = false
                        }
                        .keyboardShortcut(.escape, modifiers: [])
                    }

                    if !viewModel.isEditing && viewModel.canSave {
                        Button("Save and add another") {
                            saveAndAddAnother()
                        }
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                    }

                    if !viewModel.isFullPreview && viewModel.effectiveEditorField != nil {
                        Button("Undo") { viewModel.performUndo() }
                            .keyboardShortcut("z", modifiers: .command)
                            .disabled(!viewModel.activeCanUndo)
                        Button("Redo") { viewModel.performRedo() }
                            .keyboardShortcut("z", modifiers: [.command, .shift])
                            .disabled(!viewModel.activeCanRedo)
                        Button("Bold") { viewModel.applyFormat(.bold) }
                            .keyboardShortcut("b", modifiers: .command)
                        Button("Italic") { viewModel.applyFormat(.italic) }
                            .keyboardShortcut("i", modifiers: .command)
                        Button("Inline code") { viewModel.applyFormat(.inlineCode) }
                            .keyboardShortcut("e", modifiers: .command)
                        Button("Code block") { viewModel.applyFormat(.codeBlock) }
                            .keyboardShortcut("c", modifiers: [.command, .option])
                        Button("Bullet list") { viewModel.applyFormat(.bulletList) }
                            .keyboardShortcut("l", modifiers: [.command, .shift])
                        Button("Strikethrough") { viewModel.applyFormat(.strikethrough) }
                            .keyboardShortcut("x", modifiers: [.command, .shift])
                        Button("Inline math") { viewModel.applyFormat(.inlineMath) }
                            .keyboardShortcut("m", modifiers: [.command, .shift])
                        if viewModel.effectiveEditorField == .front && viewModel.canInsertCloze && !viewModel.isOcclusionNote {
                            Button("Cloze deletion") {
                                viewModel.insertNextCloze()
                            }
                            .keyboardShortcut("c", modifiers: [.command, .shift])
                        }
                    }
                }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: - Deck Picker Pill

    @ViewBuilder
    private var deckPickerPill: some View {
        if viewModel.isEditing, let deck = selectedDeck {
            HStack(spacing: 6) {
                DeckIconView(
                    icon: deck.icon,
                    size: 13,
                    slotWidth: nil,
                    fallbackColor: RemColor.muted
                )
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
                        viewModel.selectedDeckId = deck.id
                    } label: {
                        let path = DeckTreeBuilder.displayPath(deck.name)
                        let normalizedIcon = DeckIconInput.normalized(deck.icon)
                        let label = normalizedIcon.map { "\($0) \(path)" } ?? path
                        if deck.id == viewModel.selectedDeckId {
                            Label(label, systemImage: "checkmark")
                        } else if normalizedIcon != nil {
                            Text(label)
                        } else {
                            Label(path, systemImage: "rectangle.stack")
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    DeckIconView(
                        icon: selectedDeck?.icon,
                        size: 13,
                        slotWidth: nil,
                        fallbackColor: RemColor.muted
                    )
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

    // MARK: - Adaptive Scroll Canvas (Mobile Single-Column / iPad Side-by-Side Split)

    private var cardScrollCanvas: some View {
        let shortHeight = viewportMetrics.isShortViewport
        let horizontalPad: CGFloat = viewportMetrics.isNarrowSlideOver ? 12 : 16
        return ScrollView {
            Group {
                if viewModel.isFullPreview {
                    CardEditorInteractivePreview(
                        viewModel: viewModel,
                        appState: appState,
                        isSplitPane: false
                    )
                    .remReadableMeasure(RemLayout.readingMeasure)
                } else if viewModel.isSplitPreview && viewportMetrics.isRegularWidth {
                    HStack(alignment: .top, spacing: 16) {
                        editorColumn(compactHeight: shortHeight)
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                        CardEditorInteractivePreview(
                            viewModel: viewModel,
                            appState: appState,
                            isSplitPane: true
                        )
                        .frame(minWidth: 250, idealWidth: 320, maxWidth: 420, alignment: .topLeading)
                    }
                    .frame(maxWidth: 1080)
                    .frame(maxWidth: .infinity)
                } else {
                    editorColumn(compactHeight: shortHeight)
                        .remReadableMeasure(RemLayout.readingMeasure)
                }
            }
            .padding(.horizontal, horizontalPad)
            .padding(.top, shortHeight ? 8 : 14)
            .padding(.bottom, shortHeight ? 20 : 32)
        }
        .environment(\.remViewportHeight, viewportMetrics.unobstructedHeight)
        .scrollDismissesKeyboard(.interactively)
    }

    private func editorColumn(compactHeight: Bool) -> some View {
        VStack(alignment: .leading, spacing: compactHeight ? 12 : 16) {
            CardEditorPaperSurface(
                viewModel: viewModel,
                appState: appState,
                compactHeight: compactHeight,
                isOcclusionHeaderFocused: $isOcclusionHeaderFocused,
                onPrepareFrontFocus: {
                    isTagFieldFocused = false
                },
                onOpenOcclusion: { doc in
                    dismissKeyboard()
                    viewModel.openInSheetOcclusion(doc: doc)
                    postVoiceOverAnnouncement("Editing occlusion masks")
                },
                onStartNewOcclusion: {
                    presentModalAction(.occlusionPhotoPicker)
                }
            )

            if !viewModel.visibleAttachments.isEmpty {
                attachmentsStrip
            }

            CardEditorTagsSection(
                viewModel: viewModel,
                isTagFieldFocused: $isTagFieldFocused
            )
            .id("tags")

            CardEditorFooterSection(
                viewModel: viewModel,
                isRegularWidth: viewportMetrics.isRegularWidth,
                onSaveAndAddAnother: saveAndAddAnother,
                onToggleSuspend: {
                    Task {
                        await viewModel.toggleSuspended(appState: appState, onSaved: onSaved)
                    }
                },
                onRequestDelete: {
                    presentModalAction(.deleteConfirm)
                }
            )
        }
    }

    private var attachmentsStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ATTACHMENTS")
                .font(.caption2.weight(.bold))
                .tracking(0.85)
                .foregroundStyle(RemColor.muted)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(viewModel.visibleAttachments, id: \.self) { hash in
                        let canPromote = !viewModel.isEditing
                            && !viewModel.isOcclusionNote
                            && viewModel.front.contains("asset:\(hash)")
                        CaptureAssetThumbnail(
                            hash: hash,
                            store: appState.store,
                            canPromoteToOcclusion: canPromote,
                            onPromoteToOcclusion: {
                                dismissKeyboard()
                                viewModel.promoteAttachedPhotoToOcclusion(hash: hash, appState: appState)
                            },
                            onRemove: {
                                viewModel.removeAttachment(hash: hash)
                            }
                        )
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
            }
        }
    }

    // MARK: - Single Unified Bottom Capsule (Zero-Modal-Trap)

    @ViewBuilder
    private func unifiedBottomCapsule(scrollProxy: ScrollViewProxy) -> some View {
        if let occState = viewModel.occlusionEditorState {
            RemUnifiedCapsuleToolbar(
                metrics: viewportMetrics,
                accessibilityLabel: "Image occlusion toolbar",
                centerScrollsOnCompact: !occState.selectedIndices.isEmpty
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
                accessibilityLabel: "Editor toolbar",
                centerScrollsOnCompact: shouldScrollCompactCardCenter
            ) {
                leadingUndoRedoCluster
            } center: {
                if viewportMetrics.isRegularWidth {
                    regularCardCenterContent(scrollProxy: scrollProxy)
                } else {
                    compactCardCenterContent
                }
            } trailing: {
                cardTrailingContent(scrollProxy: scrollProxy)
            }
        }
    }

    @ViewBuilder
    private var leadingUndoRedoCluster: some View {
        let showRedo = viewportMetrics.isRegularWidth || viewModel.activeCanRedo
        HStack(spacing: useTightToolbarIcons ? 0 : 2) {
            RemToolbarIconButton(
                systemName: "arrow.uturn.backward",
                label: "Undo",
                tooltip: "Undo (⌘Z)",
                isDisabled: !viewModel.activeCanUndo,
                barHeight: viewportMetrics.barHeight,
                compact: useTightToolbarIcons
            ) {
                viewModel.performUndo()
            }

            if showRedo {
                RemToolbarIconButton(
                    systemName: "arrow.uturn.forward",
                    label: "Redo",
                    tooltip: "Redo (⌘⇧Z)",
                    isDisabled: !viewModel.activeCanRedo,
                    barHeight: viewportMetrics.barHeight,
                    compact: useTightToolbarIcons
                ) {
                    viewModel.performRedo()
                }
            }

            RemToolbarDivider()
        }
    }

    // MARK: Card Toolbar Content

    private var insertMediaMenu: some View {
        let showOcclusionOption = Self.canShowImageOcclusionInMediaMenu(
            activeEditorField: viewModel.effectiveEditorField,
            isEditing: viewModel.isEditing,
            isOcclusionNote: viewModel.isOcclusionNote,
            isClozeNote: viewModel.isClozeNote
        )
        return Menu {
            Button {
                viewModel.pendingMediaTargetField = viewModel.effectiveEditorField ?? viewModel.lastActiveField
                presentModalAction(.photoPicker)
            } label: {
                Label("Attach Photo", systemImage: "photo")
            }

            if showOcclusionOption {
                Button {
                    presentModalAction(.occlusionPhotoPicker)
                } label: {
                    Label("Image Occlusion…", systemImage: "rectangle.dashed")
                }
            }

            Button {
                viewModel.pendingMediaTargetField = viewModel.effectiveEditorField ?? viewModel.lastActiveField
                presentModalAction(.audioImporter)
            } label: {
                Label("Attach Audio…", systemImage: "waveform")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: useTightToolbarIcons ? 15 : 16, weight: .semibold))
                .foregroundStyle(RemColor.text)
                .frame(width: useTightToolbarIcons ? 32 : 34, height: min(32, max(28, viewportMetrics.barHeight - 8)))
                .frame(minWidth: useTightToolbarIcons ? 38 : 40, minHeight: max(viewportMetrics.barHeight, 38))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help(showOcclusionOption ? "Insert photo, image occlusion, or audio" : "Insert photo or audio")
        .accessibilityLabel("Insert media")
        .accessibilityShowsLargeContentViewer {
            Label("Insert media", systemImage: "plus")
        }
    }

    @ViewBuilder
    private func formatPanelButton(isRegular: Bool) -> some View {
        let marks = viewModel.effectiveController?.activeMarks ?? []
        let hasExtendedMark = marks.contains(.heading)
            || marks.contains(.blockquote)
            || marks.contains(.orderedList)
            || marks.contains(.inlineMath)
            || marks.contains(.strikethrough)
        let isActive = viewModel.isFormatPanelPresented
            || viewModel.hasUserTextSelection
            || (isRegular && hasExtendedMark)
        let compact = !isRegular && useTightToolbarIcons
        let visualHeight = min(32, max(28, viewportMetrics.barHeight - 8))

        let button = Button {
            let willOpen = !viewModel.isFormatPanelPresented
            if willOpen && !isRegular {
                resignEditorFocus()
            }
            if reduceMotion {
                viewModel.isFormatPanelPresented = willOpen
            } else {
                withAnimation(.snappy(duration: 0.2)) {
                    viewModel.isFormatPanelPresented = willOpen
                }
            }
        } label: {
            Text("Aa")
                .font(.system(size: compact ? 14 : 15, weight: isActive ? .bold : .semibold))
                .foregroundStyle(isActive ? RemColor.accent : RemColor.text)
                .padding(.horizontal, isActive ? 8 : 6)
                .frame(minWidth: compact ? 34 : 36, minHeight: visualHeight)
                .background {
                    if isActive {
                        Capsule()
                            .fill(RemColor.accentTint)
                            .overlay(
                                Capsule()
                                    .strokeBorder(RemColor.accent.opacity(0.32), lineWidth: 0.75)
                            )
                    }
                }
                .frame(minWidth: compact ? 38 : 40, minHeight: max(viewportMetrics.barHeight, 38))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help("Format text")
        .accessibilityLabel("Format text")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label("Format text", systemImage: "textformat")
        }

        if isRegular {
            button
                .popover(isPresented: regularFormatPanelBinding, arrowEdge: .bottom) {
                    CardEditorFormatPanel(viewModel: viewModel) {
                        viewModel.isFormatPanelPresented = false
                    }
                    .frame(width: 340, height: regularFormatPanelHeight)
                    .presentationCompactAdaptation(.popover)
                }
        } else {
            button
        }
    }

    @ViewBuilder
    private func regularCardCenterContent(scrollProxy: ScrollViewProxy) -> some View {
        insertMediaMenu

        if viewModel.effectiveEditorField != nil {
            RemToolbarDivider()
            formattingButtonsRow(includeCodeBlock: true)
            if viewModel.effectiveEditorField == .front && viewModel.canInsertCloze && !viewModel.isOcclusionNote {
                clozeToolbarButton
            }
            formatPanelButton(isRegular: true)
        }

        if shouldShowFieldJump {
            RemToolbarDivider()
            fieldJumpPill(scrollProxy: scrollProxy)
        }
    }

    /// Clean compact bar on iPhone: `Aa` Format Panel, Cloze, and Insert Media.
    /// Distributes evenly when room permits; scrolls smoothly on tight widths or `.xLarge`+ Dynamic Type.
    @ViewBuilder
    private var compactCardCenterContent: some View {
        let showFormat = viewModel.effectiveEditorField != nil
        let showCloze = viewModel.effectiveEditorField == .front && viewModel.canInsertCloze && !viewModel.isOcclusionNote
        let distributeEvenly = !shouldScrollCompactCardCenter

        if distributeEvenly {
            Spacer(minLength: 0)
        }

        if showFormat {
            formatPanelButton(isRegular: false)
            if distributeEvenly {
                Spacer(minLength: 0)
            }
        }

        if showCloze {
            clozeToolbarButton
            if distributeEvenly {
                Spacer(minLength: 0)
            }
        }

        insertMediaMenu

        if distributeEvenly {
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func formattingButtonsRow(includeCodeBlock: Bool) -> some View {
        let marks = viewModel.effectiveController?.activeMarks ?? []
        let compact = useTightToolbarIcons
        let h = viewportMetrics.barHeight

        RemToolbarIconButton(
            systemName: "bold",
            label: "Bold",
            tooltip: "Bold (⌘B)",
            isActive: marks.contains(.bold),
            barHeight: h,
            compact: compact
        ) {
            viewModel.applyFormat(.bold)
        }

        RemToolbarIconButton(
            systemName: "italic",
            label: "Italic",
            tooltip: "Italic (⌘I)",
            isActive: marks.contains(.italic),
            barHeight: h,
            compact: compact
        ) {
            viewModel.applyFormat(.italic)
        }

        RemToolbarIconButton(
            systemName: "chevron.left.forwardslash.chevron.right",
            label: "Inline code",
            tooltip: "Inline code (⌘E)",
            isActive: marks.contains(.inlineCode),
            barHeight: h,
            compact: compact
        ) {
            viewModel.applyFormat(.inlineCode)
        }

        if includeCodeBlock {
            RemToolbarIconButton(
                systemName: "curlybraces",
                label: "Code block",
                tooltip: "Code block (⌘⌥C)",
                isActive: marks.contains(.codeBlock),
                barHeight: h,
                compact: compact
            ) {
                viewModel.applyFormat(.codeBlock)
            }
        }

        RemToolbarIconButton(
            systemName: "list.bullet",
            label: "Bullet list",
            tooltip: "Bullet list (⌘⇧L)",
            isActive: marks.contains(.bulletList),
            barHeight: h,
            compact: compact
        ) {
            viewModel.applyFormat(.bulletList)
        }
    }

    private var clozeToolbarButton: some View {
        let marks = viewModel.effectiveController?.activeMarks ?? []
        return RemToolbarIconButton(
            text: "[…]",
            monospaced: true,
            label: "Insert cloze deletion",
            tooltip: "Cloze deletion (⌘⇧C)",
            isActive: marks.contains(.cloze),
            tint: RemColor.accent,
            barHeight: viewportMetrics.barHeight,
            compact: useTightToolbarIcons
        ) {
            viewModel.insertNextCloze()
        }
    }

    @ViewBuilder
    private func fieldJumpPill(scrollProxy: ScrollViewProxy) -> some View {
        if viewModel.effectiveEditorField == .front {
            RemToolbarPillButton(
                title: useCompactJumpIconOnly ? nil : "Answer",
                systemImage: "arrow.down",
                accessibilityLabel: "Jump to Answer",
                tooltip: "Jump to Answer",
                style: .subtle,
                barHeight: viewportMetrics.barHeight
            ) {
                viewModel.backController.focus()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    scrollProxy.scrollTo("back", anchor: .top)
                }
            }
        } else if viewModel.effectiveEditorField == .back && !viewModel.isOcclusionNote {
            RemToolbarPillButton(
                title: useCompactJumpIconOnly ? nil : "Question",
                systemImage: "arrow.up",
                accessibilityLabel: "Jump to Question",
                tooltip: "Jump to Question",
                style: .subtle,
                barHeight: viewportMetrics.barHeight
            ) {
                viewModel.frontController.focus()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    scrollProxy.scrollTo("front", anchor: .top)
                }
            }
        }
    }

    @ViewBuilder
    private func cardTrailingContent(scrollProxy: ScrollViewProxy) -> some View {
        let showPinnedJump = !viewportMetrics.isRegularWidth && shouldShowFieldJump
        let showHideKb = keyboardObserver.isSoftwareKeyboardVisible
        if showPinnedJump || showHideKb {
            HStack(spacing: useTightToolbarIcons ? 0 : 2) {
                RemToolbarDivider()
                if showPinnedJump {
                    fieldJumpPill(scrollProxy: scrollProxy)
                }
                if showHideKb {
                    RemToolbarIconButton(
                        systemName: "keyboard.chevron.compact.down",
                        label: "Hide keyboard",
                        tooltip: "Hide keyboard",
                        tint: RemColor.muted,
                        barHeight: viewportMetrics.barHeight,
                        compact: useTightToolbarIcons
                    ) {
                        dismissKeyboard()
                    }
                }
            }
        }
    }

    // MARK: Occlusion Toolbar Content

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
                accessibilityLabel: isHideAll
                    ? "Mode: Hide all masks. Tap to switch to Hide one."
                    : "Mode: Hide one mask. Tap to switch to Hide all.",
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
                    viewModel.showReplaceOcclusionPhotoPicker = true
                } label: {
                    Label("Replace Photo…", systemImage: "photo.badge.arrow.down")
                }

                if !viewModel.isEditing {
                    Button {
                        viewModel.switchOcclusionDraftToTextCard(block: state.block)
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

    private func presentModalAction(_ action: PendingModalAction) {
        if compactFormatPanelBinding.wrappedValue {
            pendingModalAction = action
            viewModel.isFormatPanelPresented = false
        } else {
            if viewModel.isFormatPanelPresented {
                viewModel.isFormatPanelPresented = false
            }
            triggerModalAction(action)
        }
    }

    private func triggerModalAction(_ action: PendingModalAction) {
        switch action {
        case .photoPicker:
            viewModel.showPhotoPicker = true
        case .occlusionPhotoPicker:
            viewModel.showOcclusionPhotoPicker = true
        case .audioImporter:
            viewModel.showAudioImporter = true
        case .deleteConfirm:
            viewModel.showDeleteConfirm = true
        case .discardConfirm:
            viewModel.showDiscardConfirm = true
        }
    }

    private func requestCancel() {
        guard !viewModel.isSaving else { return }
        if viewModel.hasUnsavedChanges {
            resignEditorFocus()
            presentModalAction(.discardConfirm)
        } else {
            dismissKeyboard()
            dismiss()
        }
    }

    private func saveAndAddAnother() {
        viewModel.isFormatPanelPresented = false
        Task {
            let outcome = await viewModel.save(
                addAnother: true,
                appState: appState,
                onSaved: onSaved
            )
            switch outcome {
            case .dismiss:
                dismiss()
            case .savedAndReset:
                guard isSheetVisible, !viewModel.isFullPreview else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    guard isSheetVisible, !viewModel.isFullPreview else { return }
                    viewModel.frontController.focus()
                }
            case .failed:
                break
            }
        }
    }

    /// Resigns editor first responders without closing the Format Panel or clearing `lastActiveField`,
    /// so compact Format Panel actions and Undo/Redo continue targeting the active card field.
    private func resignEditorFocus() {
        viewModel.frontController.blur()
        viewModel.backController.blur()
        isOcclusionHeaderFocused = false
        isTagFieldFocused = false
        viewModel.activeEditorField = nil
        viewModel.hasTextSelection = false
    }

    private func dismissKeyboard() {
        viewModel.isFormatPanelPresented = false
        resignEditorFocus()
    }

    private func postVoiceOverAnnouncement(_ message: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        AccessibilityNotification.Announcement(message).post()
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
                            RemColor.surface
                            VStack(spacing: 4) {
                                Image(systemName: "waveform")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(RemColor.accent)
                                Text("Audio")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(RemColor.muted)
                            }
                        }
                    } else {
                        ZStack {
                            RemColor.surface
                            Image(systemName: "photo")
                                .font(.system(size: 18))
                                .foregroundStyle(RemColor.faint)
                        }
                    }
                }
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(RemColor.borderStrong, lineWidth: 0.75)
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
                    .padding(.bottom, 5)
                    .accessibilityLabel("Create image occlusion from photo")
                }
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 20, height: 20)
                    .background(Color.black.opacity(0.68))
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
