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

/// Focused `@Observable` view model for `QuickCaptureSheet`.
/// Isolates memoized Markdown/Cloze/Occlusion parsing, dirty-state tracking, deck tag
/// suggestions, media ingestion, and save/delete workflows from SwiftUI view re-renders.
@MainActor
@Observable
final class CardEditorViewModel {
    static let maxMediaUploadBytes = 25 * 1024 * 1024

    let editingCard: CardDto?
    private let initialDeckId: String?

    // Editable draft fields
    var selectedDeckId: String = "" {
        didSet {
            if selectedDeckId != oldValue {
                deckTagPoolLoadedForDeckId = nil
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

    // Deck tag suggestions pool
    private(set) var deckTagPool: [String] = []
    @ObservationIgnored private var deckTagPoolLoadedForDeckId: String? = nil

    // Imperative TextKit 2 field controllers
    let frontController = MarkdownFieldController()
    let backController = MarkdownFieldController()

    // Initial snapshot for dirty-state detection
    @ObservationIgnored private var baselineDeckId: String = ""
    @ObservationIgnored private var baselineFront: String = ""
    @ObservationIgnored private var baselineBack: String = ""
    @ObservationIgnored private var baselineTags: [String] = []
    @ObservationIgnored private var didConfigure: Bool = false

    init(initialDeckId: String?, editingCard: CardDto?) {
        self.initialDeckId = initialDeckId
        self.editingCard = editingCard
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

    var hasUserTextSelection: Bool {
        activeEditorField != nil
            && hasTextSelection
            && !(activeController?.isProgrammaticSelection ?? false)
    }

    var activeCanUndo: Bool {
        if let occState = occlusionEditorState {
            return occState.canUndo
        }
        return activeController?.canUndo ?? false
    }

    var activeCanRedo: Bool {
        if let occState = occlusionEditorState {
            return occState.canRedo
        }
        return activeController?.canRedo ?? false
    }

    var hasUnsavedChanges: Bool {
        guard didConfigure else { return false }
        let trimmedDraftTag = newTagText.trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t"))
        if !trimmedDraftTag.isEmpty { return true }
        if front != baselineFront || back != baselineBack || tags != baselineTags {
            return true
        }
        if isOcclusionNote, let doc = occlusionDoc, occlusionHeaderText != doc.header {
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
            selectedDeckId = initialDeckId ?? decks.first?.id ?? ""
        }

        captureBaseline()
    }

    private func captureBaseline() {
        baselineDeckId = selectedDeckId
        baselineFront = front
        baselineBack = back
        baselineTags = tags
    }

    private func recomputeFrontMetadata() {
        if front.contains(ImageOcclusionParser.fenceLang) {
            let doc = ImageOcclusionParser.extractDocument(front)
            occlusionDoc = doc
            occlusionIndices = doc != nil ? ImageOcclusionParser.extractIndices(front) : []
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
        deckTagPoolLoadedForDeckId = deckId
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
            }
        } catch {
            // Non-fatal: suggestions are a progressive enhancement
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
            }
        }
    }

    func adaptPreviewModeForWidth(isRegularWidth: Bool) {
        if !isRegularWidth && previewMode == .split {
            previewMode = .preview
        } else if isRegularWidth && previewMode == .preview {
            previewMode = .split
        }
    }

    // MARK: - Formatting & Undo/Redo

    func applyFormat(_ action: MarkdownFormatAction) {
        let targetField = activeEditorField ?? lastActiveField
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
        let nextIdx = ClozeRenderer.nextIndex(in: front)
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
        let frontBinding = Binding<String>(get: { self.front }, set: { self.front = $0 })
        let backBinding = Binding<String>(get: { self.back }, set: { self.back = $0 })
        if activeEditorField == .front {
            frontController.undo(binding: frontBinding)
        } else if activeEditorField == .back {
            backController.undo(binding: backBinding)
        }
    }

    func performRedo() {
        if let occState = occlusionEditorState {
            occState.redo()
            return
        }
        let frontBinding = Binding<String>(get: { self.front }, set: { self.front = $0 })
        let backBinding = Binding<String>(get: { self.back }, set: { self.back = $0 })
        if activeEditorField == .front {
            frontController.redo(binding: frontBinding)
        } else if activeEditorField == .back {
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
        occlusionDraftHeader = occlusionHeaderText
        occlusionDraftFooter = doc.footer
        occlusionEditorState = ImageOcclusionEditorState(block: doc.block)
    }

    func cancelOcclusionMaskEditing() {
        occlusionEditorState = nil
    }

    func commitOcclusionMaskEditing() {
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
    }

    func syncOcclusionHeaderToFront() {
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

    func switchOcclusionDraftToTextCard(block: OcclusionBlock) {
        let parts = [occlusionDraftHeader, "![](\(block.image))", occlusionDraftFooter]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        front = parts.joined(separator: "\n\n")
        if let hash = block.assetHash, !attachedAssetHashes.contains(hash) {
            attachedAssetHashes.append(hash)
        }
        occlusionHeaderText = ""
        occlusionEditorState = nil
    }

    func promoteAttachedPhotoToOcclusion(hash: String, appState: AppState) {
        guard !isEditing, !isOcclusionNote else { return }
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

    func attachPhoto(_ item: PhotosPickerItem, appState: AppState) async {
        defer { selectedPhotoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            guard data.count <= Self.maxMediaUploadBytes else {
                appState.showToast("Image exceeds the 25 MB upload limit")
                return
            }
            let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            let hash = try await appState.store.putAsset(mime: mime, bytes: data)
            if !attachedAssetHashes.contains(hash) {
                attachedAssetHashes.append(hash)
            }
            insertMarkdownAtTargetField("\n![](asset:\(hash))\n")
            appState.showToast("Photo attached")
        } catch {
            appState.showToast("Could not attach photo: \(error.remDisplayMessage)")
        }
    }

    func attachAudio(from url: URL, appState: AppState) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= Self.maxMediaUploadBytes else {
                appState.showToast("Audio file exceeds the 25 MB upload limit")
                return
            }
            let mime = Self.resolveAudioMime(for: url)
            let hash = try await appState.store.putAsset(mime: mime, bytes: data)
            if !attachedAssetHashes.contains(hash) {
                attachedAssetHashes.append(hash)
            }
            let cleanLabel = url.lastPathComponent
                .replacingOccurrences(of: "[", with: "")
                .replacingOccurrences(of: "]", with: "")
                .replacingOccurrences(of: "(", with: "")
                .replacingOccurrences(of: ")", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let label = cleanLabel.isEmpty ? "Audio" : cleanLabel
            insertMarkdownAtTargetField("\n[Audio: \(label)](asset:\(hash))\n")
            appState.showToast("Audio attached")
        } catch {
            appState.showToast("Could not attach audio: \(error.remDisplayMessage)")
        }
    }

    func startOcclusionFromPhoto(_ item: PhotosPickerItem, appState: AppState) async {
        defer { occlusionPhotoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            guard data.count <= Self.maxMediaUploadBytes else {
                appState.showToast("Image exceeds the 25 MB upload limit")
                return
            }
            let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            let hash = try await appState.store.putAsset(mime: mime, bytes: data)
            let strippedImages = front
                .replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
            let plainTitle = Self.stripClozeSyntax(from: strippedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            occlusionDraftHeader = plainTitle
            occlusionDraftFooter = ""
            occlusionEditorState = ImageOcclusionEditorState(
                block: OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideAll, masks: [])
            )
        } catch {
            appState.showToast("Could not load photo: \(error.remDisplayMessage)")
        }
    }

    func replaceOcclusionPhoto(_ item: PhotosPickerItem, appState: AppState) async {
        defer { replaceOcclusionPhotoItem = nil }
        guard let state = occlusionEditorState else { return }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            guard data.count <= Self.maxMediaUploadBytes else {
                appState.showToast("Image exceeds the 25 MB upload limit")
                return
            }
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

    /// Returns `true` when the sheet should dismiss after saving, `false` when staying open
    /// (for "Save & Add Another" or on error).
    func save(
        addAnother: Bool = false,
        appState: AppState,
        onSaved: (() -> Void)?
    ) async -> Bool {
        guard canSave else { return false }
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
                        suspended: suspended
                    )
                    await appState.refreshAll()
                    onSaved?()
                    appState.showToast("Card updated")
                }
                _ = try? await appState.store.sweepOrphanAssets()
                Task { await appState.syncNow(silent: true) }
                return true
            } else {
                let created = try await appState.store.createCardOrCloze(
                    deckId: selectedDeckId,
                    front: front,
                    back: back,
                    tags: tags
                )
                await appState.refreshAll()
                onSaved?()
                _ = try? await appState.store.sweepOrphanAssets()
                Task { await appState.syncNow(silent: true) }

                if addAnother {
                    sessionSavedCount += max(1, created.count)
                    front = ""
                    back = ""
                    tags = []
                    newTagText = ""
                    attachedAssetHashes = []
                    occlusionHeaderText = ""
                    previewSelectedIndex = nil
                    previewRevealed = false
                    if previewMode == .preview {
                        previewMode = .write
                    }
                    captureBaseline()
                    deckTagPoolLoadedForDeckId = nil
                    let savedWord = created.count > 1 ? "\(created.count) cards saved" : "Card saved"
                    appState.showToast("\(savedWord) · ready for next")
                    Task { await loadDeckTagPoolIfNeeded(store: appState.store) }
                    return false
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
                    return true
                }
            }
        } catch {
            appState.showToast(error.remDisplayMessage)
            return false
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
        guard let existing = editingCard else { return false }
        do {
            try await appState.store.deleteCard(id: existing.id)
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
