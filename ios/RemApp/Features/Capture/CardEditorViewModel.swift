import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum CardEditorField: Equatable {
    case front
    case back
}

enum CardEditorPreviewMode: Equatable {
    case write
    case preview
    case split
}

enum CardEditorSaveOutcome: Equatable {
    case dismiss
    case savedAndReset
    case failed
}

/// Focused `@Observable` view model for `QuickCaptureSheet`.
/// Isolates memoized Markdown/Cloze/Occlusion parsing, dirty-state tracking, deck tag
/// suggestions, media ingestion, and save/delete workflows from SwiftUI view re-renders.
@MainActor
@Observable
final class CardEditorViewModel {
    static let maxMediaUploadBytes = 25 * 1024 * 1024

    private enum AudioLoadError: Error {
        case exceedsSizeLimit
    }

    let editingCard: CardDto?
    private let initialDeckId: String?

    // Editable draft fields
    var selectedDeckId: String = "" {
        didSet {
            if selectedDeckId != oldValue {
                deckTagPoolLoadedForDeckId = nil
                deckTagPool = []
            }
        }
    }

    var front: String = "" {
        didSet {
            if front != oldValue {
                recomputeFrontMetadata()
            }
        }
    }

    var back: String = ""
    var tags: [String] = []
    var newTagText: String = ""
    var suspended: Bool = false
    var attachedAssetHashes: [String] = []

    // Memoized derived metadata from `front` (updated only when `front` changes)
    private(set) var occlusionDoc: OcclusionDocument? = nil
    private(set) var occlusionIndices: [UInt32] = []
    private(set) var clozeIndices: [UInt32] = []

    // UI & workflow state
    var previewMode: CardEditorPreviewMode = .write
    var previewSelectedIndex: UInt32? = nil
    var previewRevealed: Bool = false
    var isSaving: Bool = false
    var sessionSavedCount: Int = 0
    var showDeleteConfirm: Bool = false
    var showDiscardConfirm: Bool = false

    // Media picker presentation state
    var showPhotoPicker: Bool = false
    var showOcclusionPhotoPicker: Bool = false
    var showReplaceOcclusionPhotoPicker: Bool = false
    var showAudioImporter: Bool = false
    var selectedPhotoItem: PhotosPickerItem? = nil
    var occlusionPhotoItem: PhotosPickerItem? = nil
    var replaceOcclusionPhotoItem: PhotosPickerItem? = nil

    // In-sheet Image Occlusion editing state
    var occlusionEditorState: ImageOcclusionEditorState? = nil
    var occlusionDraftHeader: String = ""
    var occlusionDraftFooter: String = ""
    var occlusionHeaderText: String = ""

    // Focus & toolbar state
    var activeEditorField: CardEditorField? = nil
    var lastActiveField: CardEditorField = .front
    var pendingMediaTargetField: CardEditorField = .front
    var hasTextSelection: Bool = false
    var isFormatPanelPresented: Bool = false

    // Deck tag suggestions pool
    private(set) var deckTagPool: [String] = []
    @ObservationIgnored private var deckTagPoolLoadedForDeckId: String? = nil

    // Async media task cancellation & session-uploaded orphan tracking
    @ObservationIgnored private var mediaSessionToken: Int = 0
    @ObservationIgnored private var activeMediaTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var sessionUploadedAssetHashes: Set<String> = []
    @ObservationIgnored private var pendingOcclusionUploadHashes: Set<String> = []
    @ObservationIgnored private var sessionStore: RemStore? = nil

    // Imperative TextKit 2 field controllers
    let frontController = MarkdownFieldController()
    let backController = MarkdownFieldController()

    // Initial snapshot for dirty-state detection
    @ObservationIgnored private var baselineFront: String = ""
    @ObservationIgnored private var baselineBack: String = ""
    @ObservationIgnored private var baselineTags: [String] = []
    private(set) var didConfigure: Bool = false

    init(
        initialDeckId: String?,
        editingCard: CardDto?,
        initialShowFormatPanel: Bool = false
    ) {
        self.initialDeckId = initialDeckId
        self.editingCard = editingCard
        self.isFormatPanelPresented = initialShowFormatPanel
    }

    // MARK: - Computed Properties

    var isEditing: Bool { editingCard != nil }

    var isEditingOcclusionMasks: Bool { occlusionEditorState != nil }

    var isOcclusionNote: Bool { occlusionDoc != nil }

    var isClozeNote: Bool {
        !isOcclusionNote && ((!isEditing && !clozeIndices.isEmpty) || editingCard?.clozeIndex != nil)
    }

    var canInsertCloze: Bool {
        editingCard == nil || editingCard?.clozeIndex != nil
    }

    var nextClozeIndex: UInt32 {
        let highest = clozeIndices.max() ?? 0
        return highest < UInt32.max ? highest + 1 : UInt32.max
    }

    var canSave: Bool {
        let baseOk = !front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !selectedDeckId.isEmpty
            && !isSaving
        if isOcclusionNote {
            return baseOk && !occlusionIndices.isEmpty
        }
        return baseOk
    }

    var isFullPreview: Bool { previewMode == .preview }

    var isSplitPreview: Bool { previewMode == .split }

    var activeController: MarkdownFieldController? {
        switch activeEditorField {
        case .front: return frontController
        case .back: return backController
        case nil: return nil
        }
    }

    var effectiveEditorField: CardEditorField? {
        activeEditorField ?? (isFormatPanelPresented ? lastActiveField : nil)
    }

    var effectiveController: MarkdownFieldController? {
        switch effectiveEditorField {
        case .front: return frontController
        case .back: return backController
        case nil: return nil
        }
    }

    var hasUserTextSelection: Bool {
        activeEditorField != nil
            && hasTextSelection
            && !(activeController?.isProgrammaticSelection ?? false)
    }

    var activeCanUndo: Bool {
        if let occState = occlusionEditorState {
            return occState.canUndo
        }
        if effectiveEditorField == .front && isOcclusionNote {
            return false
        }
        return effectiveController?.canUndo ?? false
    }

    var activeCanRedo: Bool {
        if let occState = occlusionEditorState {
            return occState.canRedo
        }
        if effectiveEditorField == .front && isOcclusionNote {
            return false
        }
        return effectiveController?.canRedo ?? false
    }

    var hasUnsavedChanges: Bool {
        guard didConfigure else { return false }
        let trimmedDraftTag = newTagText.trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t,"))
        if !trimmedDraftTag.isEmpty && trimmedDraftTag.lowercased() != "leech" {
            return true
        }
        if front != baselineFront || back != baselineBack || tags != baselineTags {
            return true
        }
        if isOcclusionNote,
           let doc = occlusionDoc,
           occlusionHeaderText.trimmingCharacters(in: .whitespacesAndNewlines)
               != doc.header.trimmingCharacters(in: .whitespacesAndNewlines)
        {
            return true
        }
        return false
    }

    var systemTags: [String] {
        tags.filter { $0.lowercased() == "leech" }
    }

    var userTags: [String] {
        tags.filter { $0.lowercased() != "leech" }
    }

    var suggestedDeckTags: [String] {
        let existing = Set(tags.map { $0.lowercased() })
        let needle = newTagText
            .trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t"))
            .lowercased()
        return deckTagPool
            .filter { tag in
                let lower = tag.lowercased()
                if lower == "leech" || existing.contains(lower) { return false }
                return needle.isEmpty || lower.contains(needle)
            }
            .prefix(8)
            .map { $0 }
    }

    var visibleAttachments: [String] {
        attachedAssetHashes.filter { $0 != occlusionDoc?.block.assetHash }
    }

    var previewAvailableIndices: [UInt32] {
        if isOcclusionNote { return occlusionIndices }
        if canInsertCloze { return clozeIndices }
        return []
    }

    var resolvedPreviewClozeIndex: UInt32? {
        let available = previewAvailableIndices
        if let selected = previewSelectedIndex, available.contains(selected) {
            return selected
        }
        if let editIdx = editingCard?.clozeIndex, available.contains(editIdx) {
            return editIdx
        }
        return available.first
    }

    var reviewMetaSummary: String? {
        guard let card = editingCard else { return nil }
        if card.reps == 0 {
            return "New card"
        }
        let repWord = card.reps == 1 ? "review" : "reviews"
        if card.lapses > 0 {
            let lapseWord = card.lapses == 1 ? "lapse" : "lapses"
            return "\(card.reps) \(repWord) · \(card.lapses) \(lapseWord)"
        }
        return "\(card.reps) \(repWord)"
    }

    // MARK: - Lifecycle

    func configureIfNeeded(decks: [DeckDto]) {
        guard !didConfigure else { return }
        didConfigure = true

        if let card = editingCard {
            selectedDeckId = card.deckId
            front = card.front
            back = card.back
            tags = card.tags
            suspended = card.suspended
            attachedAssetHashes = card.assetHashes
            if let doc = occlusionDoc {
                occlusionHeaderText = doc.header
            }
        } else {
            let initial = initialDeckId?.isEmpty == false ? initialDeckId : nil
            selectedDeckId = initial ?? decks.first?.id ?? ""
        }

        captureBaseline()
    }

    func updateAvailableDecks(_ decks: [DeckDto]) {
        guard editingCard == nil, selectedDeckId.isEmpty else { return }
        let initial = initialDeckId?.isEmpty == false ? initialDeckId : nil
        let candidate = initial ?? decks.first?.id ?? ""
        if !candidate.isEmpty {
            selectedDeckId = candidate
        }
    }

    private func captureBaseline() {
        baselineFront = front
        baselineBack = back
        baselineTags = tags
    }

    private func recomputeFrontMetadata() {
        if front.range(of: ImageOcclusionParser.fenceLang, options: .caseInsensitive) != nil {
            let doc = ImageOcclusionParser.extractDocument(front)
            occlusionDoc = doc
            let nextIndices = doc != nil ? ImageOcclusionParser.extractIndices(front) : []
            if occlusionIndices != nextIndices { occlusionIndices = nextIndices }
        } else {
            if occlusionDoc != nil { occlusionDoc = nil }
            if !occlusionIndices.isEmpty { occlusionIndices = [] }
        }

        if occlusionDoc == nil && front.contains("{{") {
            let next = ClozeRenderer.extractIndices(front)
            if clozeIndices != next { clozeIndices = next }
        } else if !clozeIndices.isEmpty {
            clozeIndices = []
        }
    }

    func loadDeckTagPoolIfNeeded(store: RemStore) async {
        let deckId = selectedDeckId
        guard !deckId.isEmpty, deckTagPoolLoadedForDeckId != deckId else { return }
        do {
            let cards = try await store.listCards(deckId: deckId)
            var seen = Set<String>()
            var collected: [String] = []
            for card in cards {
                for raw in card.tags {
                    let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t")).lowercased()
                    guard !clean.isEmpty, clean != "leech", seen.insert(clean).inserted else { continue }
                    collected.append(clean)
                }
            }
            collected.sort()
            if selectedDeckId == deckId {
                deckTagPool = collected
                deckTagPoolLoadedForDeckId = deckId
            }
        } catch {
            // Non-fatal: suggestions are a progressive enhancement; leave unloaded so retry can succeed.
        }
    }

    // MARK: - Preview Mode Transitions

    func togglePreview(isRegularWidth: Bool) {
        syncOcclusionHeaderToFront()
        if isRegularWidth {
            // On iPad / wide Duo: cycle cleanly Write <-> Side-by-Side Live Preview
            previewMode = (previewMode == .split) ? .write : .split
            if previewMode == .split {
                previewRevealed = false
            }
        } else {
            previewMode = (previewMode == .preview) ? .write : .preview
            if previewMode == .preview {
                previewRevealed = false
                isFormatPanelPresented = false
            }
        }
    }

    func adaptPreviewModeForWidth(isRegularWidth: Bool) {
        if !isRegularWidth && previewMode == .split {
            previewMode = .preview
            isFormatPanelPresented = false
        } else if isRegularWidth && previewMode == .preview {
            previewMode = .split
        }
    }

    // MARK: - Formatting & Undo/Redo

    func applyFormat(_ action: MarkdownFormatAction) {
        let targetField = activeEditorField ?? lastActiveField
        guard !(targetField == .front && isOcclusionNote) else { return }
        let frontBinding = Binding<String>(
            get: { self.front },
            set: { self.front = $0 }
        )
        let backBinding = Binding<String>(
            get: { self.back },
            set: { self.back = $0 }
        )
        if targetField == .front {
            frontController.apply(action, binding: frontBinding)
        } else {
            backController.apply(action, binding: backBinding)
        }
    }

    func insertNextCloze(withHint: Bool = false) {
        let nextIdx = nextClozeIndex
        applyFormat(withHint ? .clozeWithHint(index: nextIdx) : .cloze(index: nextIdx))
    }

    func insertCloze(index: UInt32, withHint: Bool = false) {
        applyFormat(withHint ? .clozeWithHint(index: index) : .cloze(index: index))
    }

    func performUndo() {
        if let occState = occlusionEditorState {
            occState.undo()
            return
        }
        guard let field = effectiveEditorField else { return }
        let frontBinding = Binding<String>(get: { self.front }, set: { self.front = $0 })
        let backBinding = Binding<String>(get: { self.back }, set: { self.back = $0 })
        switch field {
        case .front:
            guard !isOcclusionNote else { return }
            frontController.undo(binding: frontBinding)
        case .back:
            backController.undo(binding: backBinding)
        }
    }

    func performRedo() {
        if let occState = occlusionEditorState {
            occState.redo()
            return
        }
        guard let field = effectiveEditorField else { return }
        let frontBinding = Binding<String>(get: { self.front }, set: { self.front = $0 })
        let backBinding = Binding<String>(get: { self.back }, set: { self.back = $0 })
        switch field {
        case .front:
            guard !isOcclusionNote else { return }
            frontController.redo(binding: frontBinding)
        case .back:
            backController.redo(binding: backBinding)
        }
    }

    // MARK: - Tag Helpers

    func handleTagDraftChanged(_ nextValue: String) {
        guard nextValue.contains(",") else {
            newTagText = nextValue
            return
        }
        let parts = nextValue.split(separator: ",", omittingEmptySubsequences: false)
        for part in parts.dropLast() {
            addTag(String(part))
        }
        newTagText = String(parts.last ?? "").trimmingCharacters(in: .whitespaces)
    }

    func commitTagDraft() {
        addTag(newTagText)
        newTagText = ""
    }

    func addTag(_ raw: String) {
        let cleaned = raw
            .trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t,"))
            .lowercased()
        guard !cleaned.isEmpty, cleaned != "leech" else { return }
        if !tags.contains(where: { $0.lowercased() == cleaned }) {
            tags.append(cleaned)
        }
    }

    func removeTag(_ tag: String) {
        tags.removeAll { $0 == tag }
    }

    // MARK: - In-Sheet Image Occlusion Transitions

    func openInSheetOcclusion(doc: OcclusionDocument) {
        syncOcclusionHeaderToFront()
        isFormatPanelPresented = false
        pendingOcclusionUploadHashes.removeAll()
        occlusionDraftHeader = occlusionHeaderText
        occlusionDraftFooter = doc.footer
        occlusionEditorState = ImageOcclusionEditorState(block: doc.block)
    }

    func cancelOcclusionMaskEditing(store: RemStore? = nil) {
        occlusionEditorState = nil
        guard !pendingOcclusionUploadHashes.isEmpty else { return }
        let discardedHashes = pendingOcclusionUploadHashes
        pendingOcclusionUploadHashes.removeAll()
        let liveUnsavedAttachments = Set(attachedAssetHashes).intersection(sessionUploadedAssetHashes)
        if liveUnsavedAttachments.isEmpty, let sweepStore = store ?? sessionStore {
            sessionUploadedAssetHashes.subtract(discardedHashes)
            Task { _ = try? await sweepStore.sweepOrphanAssets() }
        }
    }

    func commitOcclusionMaskEditing() {
        guard let state = occlusionEditorState else { return }
        let sanitizedHeader = Self.stripClozeSyntax(from: occlusionDraftHeader)
        front = ImageOcclusionParser.composeDocument(
            header: sanitizedHeader,
            block: state.block,
            footer: occlusionDraftFooter,
            syncAltFromHeader: true
        )
        occlusionHeaderText = sanitizedHeader
        reconcileAttachedAssetHashes(including: state.block.assetHash)
        pendingOcclusionUploadHashes.removeAll()
        occlusionEditorState = nil
    }

    func syncOcclusionHeaderToFront() {
        guard let doc = occlusionDoc else { return }
        let sanitizedHeader = Self.stripClozeSyntax(from: occlusionHeaderText)
        if sanitizedHeader != occlusionHeaderText {
            occlusionHeaderText = sanitizedHeader
        }
        let updated = ImageOcclusionParser.composeDocument(
            header: sanitizedHeader,
            block: doc.block,
            footer: doc.footer,
            syncAltFromHeader: true
        )
        if front != updated {
            front = updated
        }
    }

    func switchOcclusionDraftToTextCard(block: OcclusionBlock) {
        let sanitizedHeader = Self.stripClozeSyntax(from: occlusionDraftHeader)
        let parts = [sanitizedHeader, "![](\(block.image))", occlusionDraftFooter]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        front = parts.joined(separator: "\n\n")
        reconcileAttachedAssetHashes(including: block.assetHash)
        pendingOcclusionUploadHashes.removeAll()
        occlusionHeaderText = ""
        occlusionEditorState = nil
    }

    func promoteAttachedPhotoToOcclusion(hash: String, appState: AppState) {
        guard !isEditing, !isOcclusionNote else { return }
        isFormatPanelPresented = false
        pendingOcclusionUploadHashes.removeAll()
        let withoutPromoted = MarkdownFormatter.removeAssetReference(hash: hash, from: front)
        let hadCloze = !ClozeRenderer.extractIndices(withoutPromoted).isEmpty
        let cleanHeader = Self.stripClozeSyntax(from: withoutPromoted)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        occlusionDraftHeader = cleanHeader
        occlusionDraftFooter = ""
        occlusionEditorState = ImageOcclusionEditorState(
            block: OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideAll, masks: [])
        )
        if hadCloze {
            appState.showToast("Cloze tags flattened for Image Occlusion")
        }
    }

    private func reconcileAttachedAssetHashes(including extraHash: String? = nil) {
        var updated = attachedAssetHashes
        if let extraHash, !updated.contains(extraHash) {
            updated.append(extraHash)
        }
        updated.removeAll { hash in
            if hash == extraHash { return false }
            let token = "asset:\(hash)"
            return !front.contains(token) && !back.contains(token)
        }
        if attachedAssetHashes != updated {
            attachedAssetHashes = updated
        }
    }

    static func stripClozeSyntax(from text: String) -> String {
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

    // MARK: - Media Ingestion (Photo, Occlusion, Audio)

    func cancelPendingMediaTasks() {
        mediaSessionToken &+= 1
        let tasks = activeMediaTasks.values
        activeMediaTasks.removeAll()
        for task in tasks {
            task.cancel()
        }
    }

    func cleanupSessionAssetsOnDiscard(store: RemStore) async {
        cancelPendingMediaTasks()
        guard !sessionUploadedAssetHashes.isEmpty else { return }
        sessionUploadedAssetHashes.removeAll()
        pendingOcclusionUploadHashes.removeAll()
        _ = try? await store.sweepOrphanAssets()
    }

    private func runTrackedMediaTask(
        _ operation: @escaping @MainActor @Sendable (Int) async -> Void
    ) async {
        let token = mediaSessionToken
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeMediaTasks.removeValue(forKey: id) }
            await operation(token)
        }
        activeMediaTasks[id] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func sweepOrTrackOrphanedUpload(hash: String, store: RemStore) async {
        let liveUnsavedAttachments = Set(attachedAssetHashes).intersection(sessionUploadedAssetHashes)
        if liveUnsavedAttachments.isEmpty {
            _ = try? await store.sweepOrphanAssets()
        } else {
            sessionUploadedAssetHashes.insert(hash)
        }
    }

    private nonisolated static func readAudioDataOffMainActor(
        from url: URL,
        maxBytes: Int
    ) async throws -> Data {
        let readTask = Task.detached(priority: .userInitiated) { () throws -> Data in
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            try Task.checkCancellation()
            if let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               fileSize > maxBytes
            {
                throw AudioLoadError.exceedsSizeLimit
            }
            try Task.checkCancellation()
            let data = try Data(contentsOf: url)
            guard data.count <= maxBytes else {
                throw AudioLoadError.exceedsSizeLimit
            }
            return data
        }
        return try await withTaskCancellationHandler {
            try await readTask.value
        } onCancel: {
            readTask.cancel()
        }
    }

    func attachPhoto(_ item: PhotosPickerItem, appState: AppState) async {
        await runTrackedMediaTask { [weak self] token in
            guard let self else { return }
            defer { self.selectedPhotoItem = nil }
            do {
                let loaded = try await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled, self.mediaSessionToken == token else { return }
                guard let data = loaded else {
                    appState.showToast("Could not load selected photo")
                    return
                }
                guard data.count <= Self.maxMediaUploadBytes else {
                    appState.showToast("Image exceeds the 25 MB upload limit")
                    return
                }
                let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
                let hash = try await appState.store.putAsset(mime: mime, bytes: data)
                self.sessionStore = appState.store
                guard !Task.isCancelled, self.mediaSessionToken == token else {
                    await self.sweepOrTrackOrphanedUpload(hash: hash, store: appState.store)
                    return
                }
                self.sessionUploadedAssetHashes.insert(hash)
                if !self.attachedAssetHashes.contains(hash) {
                    self.attachedAssetHashes.append(hash)
                }
                self.insertMarkdownAtTargetField("\n![](asset:\(hash))\n")
                appState.showToast("Photo attached")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.mediaSessionToken == token else { return }
                appState.showToast("Could not attach photo: \(error.remDisplayMessage)")
            }
        }
    }

    func attachAudio(from url: URL, appState: AppState) async {
        await runTrackedMediaTask { [weak self] token in
            guard let self else { return }
            do {
                let data = try await Self.readAudioDataOffMainActor(
                    from: url,
                    maxBytes: Self.maxMediaUploadBytes
                )
                guard !Task.isCancelled, self.mediaSessionToken == token else { return }
                guard data.count <= Self.maxMediaUploadBytes else {
                    appState.showToast("Audio file exceeds the 25 MB upload limit")
                    return
                }
                let mime = Self.resolveAudioMime(for: url)
                let hash = try await appState.store.putAsset(mime: mime, bytes: data)
                self.sessionStore = appState.store
                guard !Task.isCancelled, self.mediaSessionToken == token else {
                    await self.sweepOrTrackOrphanedUpload(hash: hash, store: appState.store)
                    return
                }
                self.sessionUploadedAssetHashes.insert(hash)
                if !self.attachedAssetHashes.contains(hash) {
                    self.attachedAssetHashes.append(hash)
                }
                let cleanLabel = url.lastPathComponent
                    .replacingOccurrences(of: "[", with: "")
                    .replacingOccurrences(of: "]", with: "")
                    .replacingOccurrences(of: "(", with: "")
                    .replacingOccurrences(of: ")", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let label = cleanLabel.isEmpty ? "Audio" : cleanLabel
                self.insertMarkdownAtTargetField("\n[Audio: \(label)](asset:\(hash))\n")
                appState.showToast("Audio attached")
            } catch AudioLoadError.exceedsSizeLimit {
                guard !Task.isCancelled, self.mediaSessionToken == token else { return }
                appState.showToast("Audio file exceeds the 25 MB upload limit")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.mediaSessionToken == token else { return }
                appState.showToast("Could not attach audio: \(error.remDisplayMessage)")
            }
        }
    }

    func startOcclusionFromPhoto(_ item: PhotosPickerItem, appState: AppState) async {
        await runTrackedMediaTask { [weak self] token in
            guard let self else { return }
            defer { self.occlusionPhotoItem = nil }
            do {
                let loaded = try await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled, self.mediaSessionToken == token else { return }
                guard let data = loaded else {
                    appState.showToast("Could not load selected photo")
                    return
                }
                guard data.count <= Self.maxMediaUploadBytes else {
                    appState.showToast("Image exceeds the 25 MB upload limit")
                    return
                }
                let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
                let hash = try await appState.store.putAsset(mime: mime, bytes: data)
                self.sessionStore = appState.store
                guard !Task.isCancelled, self.mediaSessionToken == token else {
                    await self.sweepOrTrackOrphanedUpload(hash: hash, store: appState.store)
                    return
                }
                self.sessionUploadedAssetHashes.insert(hash)
                self.pendingOcclusionUploadHashes.insert(hash)
                self.isFormatPanelPresented = false
                let strippedImages = self.front
                    .replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
                let plainTitle = Self.stripClozeSyntax(from: strippedImages)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                self.occlusionDraftHeader = plainTitle
                self.occlusionDraftFooter = ""
                self.occlusionEditorState = ImageOcclusionEditorState(
                    block: OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideAll, masks: [])
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.mediaSessionToken == token else { return }
                appState.showToast("Could not load photo: \(error.remDisplayMessage)")
            }
        }
    }

    func replaceOcclusionPhoto(_ item: PhotosPickerItem, appState: AppState) async {
        guard let state = occlusionEditorState else {
            replaceOcclusionPhotoItem = nil
            return
        }
        await runTrackedMediaTask { [weak self] token in
            guard let self else { return }
            defer { self.replaceOcclusionPhotoItem = nil }
            do {
                let loaded = try await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled,
                      self.mediaSessionToken == token,
                      self.occlusionEditorState === state
                else { return }
                guard let data = loaded else {
                    appState.showToast("Could not load selected photo")
                    return
                }
                guard data.count <= Self.maxMediaUploadBytes else {
                    appState.showToast("Image exceeds the 25 MB upload limit")
                    return
                }
                let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
                let hash = try await appState.store.putAsset(mime: mime, bytes: data)
                self.sessionStore = appState.store
                guard !Task.isCancelled,
                      self.mediaSessionToken == token,
                      self.occlusionEditorState === state
                else {
                    await self.sweepOrTrackOrphanedUpload(hash: hash, store: appState.store)
                    return
                }
                self.sessionUploadedAssetHashes.insert(hash)
                self.pendingOcclusionUploadHashes.insert(hash)
                state.replaceImage(hash: hash)
                appState.showToast("Diagram photo replaced")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      self.mediaSessionToken == token,
                      self.occlusionEditorState === state
                else { return }
                appState.showToast("Could not replace photo: \(error.remDisplayMessage)")
            }
        }
    }

    func removeAttachment(hash: String) {
        attachedAssetHashes.removeAll { $0 == hash }
        front = MarkdownFormatter.removeAssetReference(hash: hash, from: front)
        back = MarkdownFormatter.removeAssetReference(hash: hash, from: back)
    }

    private func insertMarkdownAtTargetField(_ markdown: String) {
        let targetField = activeEditorField ?? pendingMediaTargetField
        let frontBinding = Binding<String>(get: { self.front }, set: { self.front = $0 })
        let backBinding = Binding<String>(get: { self.back }, set: { self.back = $0 })
        if targetField == .front && !isOcclusionNote {
            frontController.insertTextAtSavedRange(markdown, binding: frontBinding)
        } else {
            backController.insertTextAtSavedRange(markdown, binding: backBinding)
        }
    }

    static func resolveAudioMime(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "aac": return "audio/aac"
        case "ogg", "oga", "opus": return "audio/ogg"
        case "wav": return "audio/wav"
        case "flac": return "audio/flac"
        case "webm": return "audio/webm"
        default:
            if let utType = UTType(filenameExtension: url.pathExtension),
               let mime = utType.preferredMIMEType,
               mime.hasPrefix("audio/")
            {
                return mime
            }
            return "audio/mpeg"
        }
    }

    // MARK: - Persistence (Save, Save & Add Another, Suspend, Delete)

    /// Saves the active card and reports whether the sheet should `.dismiss`, reset for another
    /// card (`.savedAndReset`), or stay open after a failure (`.failed`).
    func save(
        addAnother: Bool = false,
        appState: AppState,
        onSaved: (() -> Void)?
    ) async -> CardEditorSaveOutcome {
        guard canSave else { return .failed }
        cancelPendingMediaTasks()
        syncOcclusionHeaderToFront()
        commitTagDraft()
        isSaving = true
        defer { isSaving = false }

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
                sessionUploadedAssetHashes.removeAll()
                pendingOcclusionUploadHashes.removeAll()
                _ = try? await appState.store.sweepOrphanAssets()
                Task { await appState.syncNow(silent: true) }
                return .dismiss
            } else {
                let created = try await appState.store.createCardOrCloze(
                    deckId: selectedDeckId,
                    front: front,
                    back: back,
                    tags: tags
                )
                await appState.refreshAll()
                onSaved?()
                sessionUploadedAssetHashes.removeAll()
                pendingOcclusionUploadHashes.removeAll()
                _ = try? await appState.store.sweepOrphanAssets()
                Task { await appState.syncNow(silent: true) }

                if addAnother {
                    cancelPendingMediaTasks()
                    sessionSavedCount += max(1, created.count)
                    front = ""
                    back = ""
                    tags = []
                    newTagText = ""
                    attachedAssetHashes = []
                    occlusionHeaderText = ""
                    occlusionDraftHeader = ""
                    occlusionDraftFooter = ""
                    occlusionEditorState = nil
                    previewSelectedIndex = nil
                    previewRevealed = false
                    hasTextSelection = false
                    isFormatPanelPresented = false
                    lastActiveField = .front
                    if previewMode == .preview {
                        previewMode = .write
                    }
                    frontController.resetForNewDocument()
                    backController.resetForNewDocument()
                    sessionUploadedAssetHashes.removeAll()
                    pendingOcclusionUploadHashes.removeAll()
                    captureBaseline()
                    deckTagPoolLoadedForDeckId = nil
                    let savedWord = created.count > 1 ? "\(created.count) cards saved" : "Card saved"
                    appState.showToast("\(savedWord) · ready for next")
                    Task { await loadDeckTagPoolIfNeeded(store: appState.store) }
                    return .savedAndReset
                } else {
                    if created.count > 1 {
                        let kindWord = isOcclusionNote ? "occlusion" : "cloze"
                        appState.showToast(
                            isCloud
                                ? "\(created.count) \(kindWord) cards saved · syncing"
                                : "\(created.count) \(kindWord) cards saved"
                        )
                    } else {
                        appState.showToast(isCloud ? "Card saved · syncing" : "Card saved")
                    }
                    return .dismiss
                }
            }
        } catch {
            appState.showToast(error.remDisplayMessage)
            return .failed
        }
    }

    func toggleSuspended(appState: AppState, onSaved: (() -> Void)?) async {
        guard let existing = editingCard, !isSaving else { return }
        let nextSuspended = !suspended
        isSaving = true
        defer { isSaving = false }
        do {
            try await appState.store.updateCard(
                id: existing.id,
                front: nil,
                back: nil,
                tags: nil,
                suspended: nextSuspended
            )
            suspended = nextSuspended
            await appState.refreshAll()
            onSaved?()
            appState.showToast(nextSuspended ? "Card suspended" : "Card unsuspended")
            Task { await appState.syncNow(silent: true) }
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
    }

    func deleteCard(appState: AppState, onSaved: (() -> Void)?) async -> Bool {
        guard let existing = editingCard, !isSaving else { return false }
        cancelPendingMediaTasks()
        isSaving = true
        defer { isSaving = false }
        do {
            try await appState.store.deleteCard(id: existing.id)
            sessionUploadedAssetHashes.removeAll()
            pendingOcclusionUploadHashes.removeAll()
            _ = try? await appState.store.sweepOrphanAssets()
            await appState.refreshAll()
            onSaved?()
            appState.showToast("Card deleted")
            Task { await appState.syncNow(silent: true) }
            return true
        } catch {
            appState.showToast(error.remDisplayMessage)
            return false
        }
    }
}
