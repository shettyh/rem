package com.shettyh.rem.features.capture

import android.content.Context
import android.net.Uri
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.viewModelScope
import com.shettyh.rem.contracts.AppPreferencesStore
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ffi.RemEngine
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

enum class CardEditorField {
    Front,
    Back,
}

enum class CardEditorPreviewMode {
    Write,
    Preview,
    Split,
}

enum class CardEditorSaveOutcome {
    Dismiss,
    SavedAndReset,
    Failed,
}

data class CardEditorUiState(
    val decks: List<DeckModel> = emptyList(),
    val selectedDeckId: String = "",
    val front: String = "",
    val back: String = "",
    val tags: List<String> = emptyList(),
    val tagInput: String = "",
    val deckTagPool: List<String> = emptyList(),
    val editingCardId: String? = null,
    val editingCard: CardModel? = null,
    val suspended: Boolean = false,
    val previewMode: CardEditorPreviewMode = CardEditorPreviewMode.Write,
    val previewRevealed: Boolean = false,
    val previewSelectedIndex: Int? = null,
    val clozeIndices: List<Int> = emptyList(),
    val occlusionIndices: List<Int> = emptyList(),
    val occlusionDocument: OcclusionDocument? = null,
    val occlusionEditorSnapshot: OcclusionEditorSnapshot? = null,
    val activeField: CardEditorField = CardEditorField.Front,
    val attachedAssetHashes: List<String> = emptyList(),
    val sessionSavedCount: Int = 0,
    val isLoading: Boolean = true,
    val isSaving: Boolean = false,
    val isProcessingMedia: Boolean = false,
    val hasUnsavedChanges: Boolean = false,
    val showDiscardConfirm: Boolean = false,
    val showDeleteConfirm: Boolean = false,
    val toastMessage: String? = null,
    val toastIsError: Boolean = false,
) {
    val isEditing: Boolean
        get() = editingCardId != null

    val isOcclusionNote: Boolean
        get() = occlusionDocument != null

    val isOcclusionEditorOpen: Boolean
        get() = occlusionEditorSnapshot != null

    val isClozeNote: Boolean
        get() = !isOcclusionNote && ((!isEditing && clozeIndices.isNotEmpty()) || editingCard?.clozeIndex != null)

    val canInsertCloze: Boolean
        get() = !isOcclusionNote && (editingCard == null || editingCard.clozeIndex != null)

    val nextClozeIndex: Int
        get() = MarkdownEditorFormatting.nextClozeIndex(front)

    val canSave: Boolean
        get() {
            val baseOk = front.trim().isNotEmpty() && selectedDeckId.isNotEmpty() && !isSaving && !isProcessingMedia
            return if (isOcclusionNote) baseOk && occlusionIndices.isNotEmpty() else baseOk
        }

    val previewAvailableIndices: List<Int>
        get() = when {
            isOcclusionNote -> occlusionIndices
            canInsertCloze -> clozeIndices
            else -> emptyList()
        }

    val resolvedPreviewClozeIndex: Int?
        get() {
            val available = previewAvailableIndices
            if (available.isEmpty()) return null
            previewSelectedIndex?.takeIf { it in available }?.let { return it }
            editingCard?.clozeIndex?.toInt()?.takeIf { it in available }?.let { return it }
            return available.first()
        }

    val suggestedTags: List<String>
        get() {
            val existingLower = tags.map { it.lowercase() }.toSet()
            val needle = tagInput.trim('#', ' ', '\n', '\t', ',').lowercase()
            return deckTagPool
                .filter { candidate ->
                    val lower = candidate.lowercase()
                    lower != "leech" &&
                        lower !in existingLower &&
                        (needle.isEmpty() || lower.contains(needle))
                }
                .take(8)
        }

    val selectedDeck: DeckModel?
        get() = decks.firstOrNull { it.id == selectedDeckId }
}

class CardEditorViewModel(
    private val savedStateHandle: SavedStateHandle,
    private val engine: RemEngine,
    private val syncCoordinator: SyncCoordinator,
    private val widgetRefreshTrigger: WidgetRefreshTrigger,
    private val appPreferences: AppPreferencesStore,
    private val initialDeckId: String? = null,
    initialEditingCardId: String? = null,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val nowProvider: () -> Long = { System.currentTimeMillis() },
) : ViewModel() {

    private val resolvedEditingCardId: String? =
        savedStateHandle.get<String>(KEY_EDITING_CARD_ID)?.takeIf { it.isNotBlank() }
            ?: initialEditingCardId?.takeIf { it.isNotBlank() }

    private val restoredFromSavedState: Boolean =
        savedStateHandle.get<Boolean>(KEY_DRAFT_INITIALIZED) == true

    private var baselineFront: String = ""
    private var baselineBack: String = ""
    private var baselineDeckId: String = ""
    private var baselineTags: List<String> = emptyList()

    private val sessionUploadedAssetHashes = LinkedHashSet<String>()
    private val pendingOcclusionUploadHashes = LinkedHashSet<String>()
    private var loadedTagPoolDeckId: String? = null

    private val _uiState = MutableStateFlow(
        buildInitialState(
            front = savedStateHandle.get<String>(KEY_FRONT).orEmpty(),
            back = savedStateHandle.get<String>(KEY_BACK).orEmpty(),
            selectedDeckId = savedStateHandle.get<String>(KEY_SELECTED_DECK_ID).orEmpty(),
            tags = savedStateHandle.get<ArrayList<String>>(KEY_TAGS)?.toList().orEmpty(),
            editingCardId = resolvedEditingCardId,
        ),
    )
    val uiState: StateFlow<CardEditorUiState> = _uiState.asStateFlow()

    init {
        if (resolvedEditingCardId != null) {
            savedStateHandle[KEY_EDITING_CARD_ID] = resolvedEditingCardId
        }
        viewModelScope.launch {
            loadInitialData()
        }
    }

    private fun buildInitialState(
        front: String,
        back: String,
        selectedDeckId: String,
        tags: List<String>,
        editingCardId: String?,
    ): CardEditorUiState {
        val occDoc = OcclusionCodec.extractDocument(front)
        val occIndices = if (occDoc != null) OcclusionCodec.extractOcclusionIndices(front) else emptyList()
        val clozeIndices = if (occDoc == null) MarkdownEditorFormatting.extractClozeIndices(front) else emptyList()
        return CardEditorUiState(
            selectedDeckId = selectedDeckId,
            front = front,
            back = back,
            tags = tags,
            editingCardId = editingCardId,
            occlusionDocument = occDoc,
            occlusionIndices = occIndices,
            clozeIndices = clozeIndices,
            attachedAssetHashes = MarkdownEditorFormatting.extractAssetHashes("$front\n$back"),
        )
    }

    private suspend fun loadInitialData() {
        val decks = runCatching { engine.listDecks() }.getOrDefault(emptyList())
        val editingCard = resolvedEditingCardId?.let { id ->
            runCatching { engine.getCard(id) }.getOrNull()
        }

        if (restoredFromSavedState) {
            val currentDeckId = _uiState.value.selectedDeckId.ifBlank {
                editingCard?.deckId
                    ?: initialDeckId?.takeIf { it.isNotBlank() }
                    ?: appPreferences.preferences.value.lastSelectedDeckId
                    ?: decks.firstOrNull()?.id.orEmpty()
            }
            if (editingCard != null) {
                baselineFront = editingCard.front
                baselineBack = editingCard.back
                baselineDeckId = editingCard.deckId
                baselineTags = editingCard.tags
            } else {
                baselineDeckId = currentDeckId
            }
            savedStateHandle[KEY_SELECTED_DECK_ID] = currentDeckId
            _uiState.update { state ->
                state.copy(
                    decks = decks,
                    selectedDeckId = currentDeckId,
                    editingCard = editingCard,
                    suspended = editingCard?.suspended ?: state.suspended,
                    isLoading = false,
                ).withRecomputedDirty()
            }
        } else {
            val front = editingCard?.front.orEmpty()
            val back = editingCard?.back.orEmpty()
            val tags = editingCard?.tags.orEmpty()
            val deckId = editingCard?.deckId
                ?: initialDeckId?.takeIf { id -> id.isNotBlank() && (decks.isEmpty() || decks.any { it.id == id }) }
                ?: appPreferences.preferences.value.lastSelectedDeckId?.takeIf { id -> decks.any { it.id == id } }
                ?: decks.firstOrNull()?.id
                ?: initialDeckId.orEmpty()

            baselineFront = front
            baselineBack = back
            baselineDeckId = deckId
            baselineTags = tags

            persistDraftToSavedState(
                front = front,
                back = back,
                selectedDeckId = deckId,
                tags = tags,
                editingCardId = resolvedEditingCardId,
            )

            val occDoc = OcclusionCodec.extractDocument(front)
            val occIndices = if (occDoc != null) OcclusionCodec.extractOcclusionIndices(front) else emptyList()
            val clozeIndices = if (occDoc == null) MarkdownEditorFormatting.extractClozeIndices(front) else emptyList()

            _uiState.update { state ->
                state.copy(
                    decks = decks,
                    selectedDeckId = deckId,
                    front = front,
                    back = back,
                    tags = tags,
                    editingCard = editingCard,
                    editingCardId = resolvedEditingCardId,
                    suspended = editingCard?.suspended ?: false,
                    occlusionDocument = occDoc,
                    occlusionIndices = occIndices,
                    clozeIndices = clozeIndices,
                    attachedAssetHashes = MarkdownEditorFormatting.extractAssetHashes("$front\n$back"),
                    isLoading = false,
                    hasUnsavedChanges = false,
                )
            }
        }

        val targetDeckId = _uiState.value.selectedDeckId
        if (targetDeckId.isNotBlank()) {
            loadDeckTagPool(targetDeckId)
        }
    }

    private suspend fun loadDeckTagPool(deckId: String) {
        if (deckId.isBlank() || loadedTagPoolDeckId == deckId) return
        val cards = runCatching { engine.listCards(deckId) }.getOrNull() ?: return
        val pool = cards
            .asSequence()
            .flatMap { it.tags.asSequence() }
            .map { it.trim('#', ' ', '\n', '\t', ',').lowercase() }
            .filter { it.isNotEmpty() && it != "leech" }
            .distinct()
            .sorted()
            .toList()
        if (_uiState.value.selectedDeckId == deckId) {
            loadedTagPoolDeckId = deckId
            _uiState.update { it.copy(deckTagPool = pool) }
        }
    }

    private fun persistDraftToSavedState(
        front: String = _uiState.value.front,
        back: String = _uiState.value.back,
        selectedDeckId: String = _uiState.value.selectedDeckId,
        tags: List<String> = _uiState.value.tags,
        editingCardId: String? = _uiState.value.editingCardId,
    ) {
        savedStateHandle[KEY_FRONT] = front
        savedStateHandle[KEY_BACK] = back
        savedStateHandle[KEY_SELECTED_DECK_ID] = selectedDeckId
        savedStateHandle[KEY_TAGS] = ArrayList(tags)
        savedStateHandle[KEY_EDITING_CARD_ID] = editingCardId
        savedStateHandle[KEY_DRAFT_INITIALIZED] = true
    }

    private fun CardEditorUiState.withRecomputedDirty(): CardEditorUiState {
        val pendingTag = tagInput.trim('#', ' ', '\n', '\t', ',').lowercase()
        val hasPendingTag = pendingTag.isNotEmpty() && pendingTag != "leech"
        val dirty = hasPendingTag ||
            front != baselineFront ||
            back != baselineBack ||
            tags != baselineTags ||
            (isEditing && selectedDeckId != baselineDeckId)
        return copy(hasUnsavedChanges = dirty)
    }

    fun onFrontChanged(nextFront: String) {
        if (nextFront == _uiState.value.front) return
        val occDoc = if (nextFront.contains(OcclusionCodec.OCCLUSION_FENCE_LANG, ignoreCase = true)) {
            OcclusionCodec.extractDocument(nextFront)
        } else {
            null
        }
        val occIndices = if (occDoc != null) OcclusionCodec.extractOcclusionIndices(nextFront) else emptyList()
        val clozeIndices = if (occDoc == null) MarkdownEditorFormatting.extractClozeIndices(nextFront) else emptyList()
        val assets = MarkdownEditorFormatting.extractAssetHashes("$nextFront\n${_uiState.value.back}")

        savedStateHandle[KEY_FRONT] = nextFront
        savedStateHandle[KEY_DRAFT_INITIALIZED] = true
        _uiState.update { state ->
            state.copy(
                front = nextFront,
                occlusionDocument = occDoc,
                occlusionIndices = occIndices,
                clozeIndices = clozeIndices,
                attachedAssetHashes = assets,
            ).withRecomputedDirty()
        }
    }

    fun onBackChanged(nextBack: String) {
        if (nextBack == _uiState.value.back) return
        val assets = MarkdownEditorFormatting.extractAssetHashes("${_uiState.value.front}\n$nextBack")
        savedStateHandle[KEY_BACK] = nextBack
        savedStateHandle[KEY_DRAFT_INITIALIZED] = true
        _uiState.update { state ->
            state.copy(
                back = nextBack,
                attachedAssetHashes = assets,
            ).withRecomputedDirty()
        }
    }

    fun onActiveFieldChanged(field: CardEditorField) {
        if (_uiState.value.activeField != field) {
            _uiState.update { it.copy(activeField = field) }
        }
    }

    fun onSelectDeck(deckId: String) {
        if (deckId.isBlank() || deckId == _uiState.value.selectedDeckId) return
        loadedTagPoolDeckId = null
        savedStateHandle[KEY_SELECTED_DECK_ID] = deckId
        savedStateHandle[KEY_DRAFT_INITIALIZED] = true
        _uiState.update {
            it.copy(
                selectedDeckId = deckId,
                deckTagPool = emptyList(),
            ).withRecomputedDirty()
        }
        viewModelScope.launch {
            loadDeckTagPool(deckId)
        }
    }

    fun createQuickDeck(name: String, color: String? = null, icon: String? = null) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        viewModelScope.launch {
            runCatching {
                engine.createDeck(
                    name = trimmed,
                    color = color,
                    icon = icon,
                    nowMs = nowProvider(),
                )
            }.onSuccess { created ->
                val decks = runCatching { engine.listDecks() }.getOrDefault(_uiState.value.decks + created)
                loadedTagPoolDeckId = null
                savedStateHandle[KEY_SELECTED_DECK_ID] = created.id
                savedStateHandle[KEY_DRAFT_INITIALIZED] = true
                _uiState.update { state ->
                    state.copy(
                        decks = decks,
                        selectedDeckId = created.id,
                        deckTagPool = emptyList(),
                        toastMessage = "Created deck \"${DeckTreeBuilder.displayPath(created.name)}\"",
                        toastIsError = false,
                    ).withRecomputedDirty()
                }
                syncCoordinator.notifyLocalMutation()
                syncCoordinator.scheduleDebouncedSync("deck_create")
                widgetRefreshTrigger.requestRefreshAsync()
                loadDeckTagPool(created.id)
            }.onFailure { err ->
                showToast(err.message ?: "Could not create deck", isError = true)
            }
        }
    }

    fun onTagInputChanged(raw: String) {
        if (!raw.contains(',')) {
            _uiState.update { it.copy(tagInput = raw).withRecomputedDirty() }
            return
        }
        val parts = raw.split(',')
        parts.dropLast(1).forEach { addTag(it) }
        val remainder = parts.lastOrNull().orEmpty().trimStart()
        _uiState.update { it.copy(tagInput = remainder).withRecomputedDirty() }
    }

    fun commitTagInput() {
        val raw = _uiState.value.tagInput
        if (raw.isBlank()) return
        addTag(raw)
        _uiState.update { it.copy(tagInput = "").withRecomputedDirty() }
    }

    fun addTag(raw: String) {
        val clean = raw.trim('#', ' ', '\n', '\t', ',').lowercase()
        if (clean.isEmpty() || clean == "leech") return
        val currentTags = _uiState.value.tags
        if (currentTags.any { it.equals(clean, ignoreCase = true) }) return
        val nextTags = currentTags + clean
        savedStateHandle[KEY_TAGS] = ArrayList(nextTags)
        savedStateHandle[KEY_DRAFT_INITIALIZED] = true
        _uiState.update { it.copy(tags = nextTags).withRecomputedDirty() }
    }

    fun removeTag(tag: String) {
        val nextTags = _uiState.value.tags.filterNot { it == tag }
        savedStateHandle[KEY_TAGS] = ArrayList(nextTags)
        savedStateHandle[KEY_DRAFT_INITIALIZED] = true
        _uiState.update { it.copy(tags = nextTags).withRecomputedDirty() }
    }

    fun togglePreview(isExpandedWidth: Boolean) {
        _uiState.update { state ->
            val nextMode = if (isExpandedWidth) {
                if (state.previewMode == CardEditorPreviewMode.Split) {
                    CardEditorPreviewMode.Write
                } else {
                    CardEditorPreviewMode.Split
                }
            } else {
                if (state.previewMode == CardEditorPreviewMode.Preview) {
                    CardEditorPreviewMode.Write
                } else {
                    CardEditorPreviewMode.Preview
                }
            }
            state.copy(
                previewMode = nextMode,
                previewRevealed = if (nextMode != CardEditorPreviewMode.Write) false else state.previewRevealed,
            )
        }
    }

    fun adaptPreviewModeForWidth(isExpandedWidth: Boolean) {
        _uiState.update { state ->
            when {
                !isExpandedWidth && state.previewMode == CardEditorPreviewMode.Split ->
                    state.copy(previewMode = CardEditorPreviewMode.Preview)
                isExpandedWidth && state.previewMode == CardEditorPreviewMode.Preview ->
                    state.copy(previewMode = CardEditorPreviewMode.Split)
                else -> state
            }
        }
    }

    fun setPreviewRevealed(revealed: Boolean) {
        _uiState.update { it.copy(previewRevealed = revealed) }
    }

    fun selectPreviewClozeIndex(index: Int) {
        _uiState.update { it.copy(previewSelectedIndex = index, previewRevealed = false) }
    }

    // --- Media Attachment (Photo, Audio, Occlusion) ---

    fun attachPickedImageUri(
        context: Context,
        uri: Uri,
        targetField: CardEditorField = _uiState.value.activeField,
    ) {
        viewModelScope.launch {
            _uiState.update { it.copy(isProcessingMedia = true) }
            try {
                val processed = withContext(ioDispatcher) {
                    MediaUploadHelper.readPickedImageFromUri(context, uri)
                }
                val hash = engine.putAsset(processed.bytes, processed.mimeType, nowProvider())
                sessionUploadedAssetHashes.add(hash)
                appendAssetSnippet(targetField, "\n![](asset:$hash)\n")
                showToast("Photo attached")
            } catch (e: Exception) {
                showToast(e.message ?: "Could not attach photo", isError = true)
            } finally {
                _uiState.update { it.copy(isProcessingMedia = false) }
            }
        }
    }

    suspend fun attachImageBytes(
        bytes: ByteArray,
        mimeType: String,
        targetField: CardEditorField = _uiState.value.activeField,
    ): Result<String> {
        _uiState.update { it.copy(isProcessingMedia = true) }
        return try {
            val processed = withContext(ioDispatcher) {
                MediaUploadHelper.processImageBytes(bytes, mimeType)
            }
            val hash = engine.putAsset(processed.bytes, processed.mimeType, nowProvider())
            sessionUploadedAssetHashes.add(hash)
            appendAssetSnippet(targetField, "\n![](asset:$hash)\n")
            showToast("Photo attached")
            Result.success(hash)
        } catch (e: Exception) {
            showToast(e.message ?: "Could not attach photo", isError = true)
            Result.failure(e)
        } finally {
            _uiState.update { it.copy(isProcessingMedia = false) }
        }
    }

    fun attachPickedAudioUri(
        context: Context,
        uri: Uri,
        targetField: CardEditorField = _uiState.value.activeField,
    ) {
        viewModelScope.launch {
            _uiState.update { it.copy(isProcessingMedia = true) }
            try {
                val processed = withContext(ioDispatcher) {
                    MediaUploadHelper.readPickedAudioFromUri(context, uri)
                }
                val hash = engine.putAsset(processed.bytes, processed.mimeType, nowProvider())
                sessionUploadedAssetHashes.add(hash)
                appendAssetSnippet(targetField, "\n[Audio: ${processed.displayLabel}](asset:$hash)\n")
                showToast("Audio attached")
            } catch (e: Exception) {
                showToast(e.message ?: "Could not attach audio", isError = true)
            } finally {
                _uiState.update { it.copy(isProcessingMedia = false) }
            }
        }
    }

    suspend fun attachAudioBytes(
        bytes: ByteArray,
        mimeType: String?,
        fileName: String?,
        targetField: CardEditorField = _uiState.value.activeField,
    ): Result<String> {
        _uiState.update { it.copy(isProcessingMedia = true) }
        return try {
            val processed = withContext(ioDispatcher) {
                MediaUploadHelper.processAudioBytes(bytes, mimeType, fileName)
            }
            val hash = engine.putAsset(processed.bytes, processed.mimeType, nowProvider())
            sessionUploadedAssetHashes.add(hash)
            appendAssetSnippet(targetField, "\n[Audio: ${processed.displayLabel}](asset:$hash)\n")
            showToast("Audio attached")
            Result.success(hash)
        } catch (e: Exception) {
            showToast(e.message ?: "Could not attach audio", isError = true)
            Result.failure(e)
        } finally {
            _uiState.update { it.copy(isProcessingMedia = false) }
        }
    }

    fun startOcclusionFromPickedImageUri(context: Context, uri: Uri) {
        viewModelScope.launch {
            _uiState.update { it.copy(isProcessingMedia = true) }
            try {
                val processed = withContext(ioDispatcher) {
                    MediaUploadHelper.readPickedImageFromUri(context, uri)
                }
                val hash = engine.putAsset(processed.bytes, processed.mimeType, nowProvider())
                openNewOcclusionWithHash(hash)
            } catch (e: Exception) {
                showToast(e.message ?: "Could not load image for occlusion", isError = true)
            } finally {
                _uiState.update { it.copy(isProcessingMedia = false) }
            }
        }
    }

    suspend fun startOcclusionFromImageBytes(bytes: ByteArray, mimeType: String): Result<String> {
        _uiState.update { it.copy(isProcessingMedia = true) }
        return try {
            val processed = withContext(ioDispatcher) {
                MediaUploadHelper.processImageBytes(bytes, mimeType)
            }
            val hash = engine.putAsset(processed.bytes, processed.mimeType, nowProvider())
            openNewOcclusionWithHash(hash)
            Result.success(hash)
        } catch (e: Exception) {
            showToast(e.message ?: "Could not load image for occlusion", isError = true)
            Result.failure(e)
        } finally {
            _uiState.update { it.copy(isProcessingMedia = false) }
        }
    }

    private fun openNewOcclusionWithHash(hash: String) {
        sessionUploadedAssetHashes.add(hash)
        pendingOcclusionUploadHashes.add(hash)
        val strippedFront = _uiState.value.front
            .replace(Regex("""!\[[^\]]*\]\([^)]*\)"""), "")
            .let(MarkdownEditorFormatting::stripClozeSyntax)
            .trim()
        val snapshot = OcclusionEditorSnapshot.fromBlock(
            block = OcclusionBlock(
                v = 1,
                image = "asset:$hash",
                mode = OcclusionMode.HideAll,
                masks = emptyList(),
            ),
            header = strippedFront,
            footer = "",
        )
        _uiState.update { it.copy(occlusionEditorSnapshot = snapshot) }
    }

    fun openExistingOcclusionEditor() {
        val doc = _uiState.value.occlusionDocument ?: return
        pendingOcclusionUploadHashes.clear()
        val snapshot = OcclusionEditorSnapshot.fromBlock(
            block = doc.block,
            header = doc.header,
            footer = doc.footer,
        )
        _uiState.update { it.copy(occlusionEditorSnapshot = snapshot) }
    }

    fun updateOcclusionEditorSnapshot(transform: (OcclusionEditorSnapshot) -> OcclusionEditorSnapshot) {
        _uiState.update { state ->
            val current = state.occlusionEditorSnapshot ?: return@update state
            state.copy(occlusionEditorSnapshot = transform(current))
        }
    }

    fun commitOcclusionEditor() {
        val snapshot = _uiState.value.occlusionEditorSnapshot ?: return
        val composed = snapshot.toComposedMarkdown()
        pendingOcclusionUploadHashes.clear()
        _uiState.update { it.copy(occlusionEditorSnapshot = null) }
        onFrontChanged(composed)
    }

    fun cancelOcclusionEditor() {
        val discarded = pendingOcclusionUploadHashes.toSet()
        pendingOcclusionUploadHashes.clear()
        _uiState.update { it.copy(occlusionEditorSnapshot = null) }
        if (discarded.isNotEmpty()) {
            val liveReferenced = _uiState.value.attachedAssetHashes.toSet()
            val hasOtherUnsaved = sessionUploadedAssetHashes.any { it !in discarded && it in liveReferenced }
            if (!hasOtherUnsaved) {
                sessionUploadedAssetHashes.removeAll(discarded)
                viewModelScope.launch {
                    runCatching { engine.sweepOrphanAssets(nowProvider()) }
                }
            }
        }
    }

    private fun appendAssetSnippet(targetField: CardEditorField, snippet: String) {
        val useBack = targetField == CardEditorField.Back || _uiState.value.isOcclusionNote
        if (useBack) {
            val current = _uiState.value.back
            onBackChanged(if (current.isBlank()) snippet.trim() else "$current$snippet")
        } else {
            val current = _uiState.value.front
            onFrontChanged(if (current.isBlank()) snippet.trim() else "$current$snippet")
        }
    }

    // --- Persistence (Save, Save & Add Another, Delete, Suspend, Discard) ---

    fun save(
        addAnother: Boolean = false,
        onOutcome: (CardEditorSaveOutcome) -> Unit = {},
    ) {
        viewModelScope.launch {
            val outcome = saveSuspending(addAnother = addAnother)
            onOutcome(outcome)
        }
    }

    suspend fun saveSuspending(addAnother: Boolean = false): CardEditorSaveOutcome {
        commitTagInput()
        val state = _uiState.value
        if (!state.canSave) return CardEditorSaveOutcome.Failed

        _uiState.update { it.copy(isSaving = true) }
        return try {
            val nowMs = nowProvider()
            val existing = state.editingCard
            if (existing != null) {
                val isClozeOrOcclusionNote = existing.clozeIndex != null || existing.siblingGroupId != null
                if (isClozeOrOcclusionNote) {
                    val updated = engine.updateClozeNote(
                        noteId = existing.id,
                        deckId = state.selectedDeckId,
                        front = state.front,
                        back = state.back,
                        tags = state.tags,
                        nowMs = nowMs,
                    )
                    if (state.suspended != existing.suspended) {
                        engine.updateCard(
                            id = existing.id,
                            deckId = null,
                            front = null,
                            back = null,
                            tags = null,
                            suspended = state.suspended,
                            nowMs = nowMs,
                        )
                    }
                    val kind = if (state.isOcclusionNote) "occlusion" else "cloze"
                    showToast(
                        if (updated.size > 1) "Updated ${updated.size} $kind cards" else "Card updated",
                    )
                } else {
                    engine.updateCard(
                        id = existing.id,
                        deckId = state.selectedDeckId,
                        front = state.front,
                        back = state.back,
                        tags = state.tags,
                        suspended = state.suspended,
                        nowMs = nowMs,
                    )
                    showToast("Card updated")
                }

                sessionUploadedAssetHashes.clear()
                pendingOcclusionUploadHashes.clear()
                clearDraftSavedState()
                notifySavedMutation()
                CardEditorSaveOutcome.Dismiss
            } else {
                val created = engine.createCardOrCloze(
                    deckId = state.selectedDeckId,
                    front = state.front,
                    back = state.back,
                    tags = state.tags,
                    nowMs = nowMs,
                )
                appPreferences.setLastSelectedDeckId(state.selectedDeckId)
                sessionUploadedAssetHashes.clear()
                pendingOcclusionUploadHashes.clear()
                notifySavedMutation()

                if (addAnother) {
                    val savedCount = maxOf(1, created.size)
                    baselineFront = ""
                    baselineBack = ""
                    baselineTags = emptyList()
                    baselineDeckId = state.selectedDeckId
                    loadedTagPoolDeckId = null
                    persistDraftToSavedState(
                        front = "",
                        back = "",
                        selectedDeckId = state.selectedDeckId,
                        tags = emptyList(),
                        editingCardId = null,
                    )
                    _uiState.update { current ->
                        current.copy(
                            front = "",
                            back = "",
                            tags = emptyList(),
                            tagInput = "",
                            clozeIndices = emptyList(),
                            occlusionIndices = emptyList(),
                            occlusionDocument = null,
                            occlusionEditorSnapshot = null,
                            attachedAssetHashes = emptyList(),
                            previewSelectedIndex = null,
                            previewRevealed = false,
                            previewMode = if (current.previewMode == CardEditorPreviewMode.Preview) {
                                CardEditorPreviewMode.Write
                            } else {
                                current.previewMode
                            },
                            activeField = CardEditorField.Front,
                            sessionSavedCount = current.sessionSavedCount + savedCount,
                            hasUnsavedChanges = false,
                            isSaving = false,
                            toastMessage = if (created.size > 1) {
                                "${created.size} cards saved · ready for next"
                            } else {
                                "Card saved · ready for next"
                            },
                            toastIsError = false,
                        )
                    }
                    loadDeckTagPool(state.selectedDeckId)
                    CardEditorSaveOutcome.SavedAndReset
                } else {
                    clearDraftSavedState()
                    val kind = if (state.isOcclusionNote) "occlusion" else "cloze"
                    showToast(
                        if (created.size > 1) "${created.size} $kind cards saved" else "Card saved",
                    )
                    CardEditorSaveOutcome.Dismiss
                }
            }
        } catch (e: Exception) {
            showToast(e.message ?: "Failed to save card", isError = true)
            CardEditorSaveOutcome.Failed
        } finally {
            _uiState.update { it.copy(isSaving = false) }
        }
    }

    fun toggleSuspended() {
        _uiState.update { it.copy(suspended = !it.suspended).withRecomputedDirty() }
    }

    fun requestDeleteCard() {
        if (_uiState.value.editingCard == null) return
        _uiState.update { it.copy(showDeleteConfirm = true) }
    }

    fun dismissDeleteConfirm() {
        _uiState.update { it.copy(showDeleteConfirm = false) }
    }

    fun confirmDeleteCard(onDeleted: () -> Unit) {
        val cardId = _uiState.value.editingCard?.id ?: return
        viewModelScope.launch {
            _uiState.update { it.copy(showDeleteConfirm = false, isSaving = true) }
            try {
                engine.deleteCard(cardId, nowProvider())
                if (sessionUploadedAssetHashes.isNotEmpty()) {
                    sessionUploadedAssetHashes.clear()
                    pendingOcclusionUploadHashes.clear()
                    runCatching { engine.sweepOrphanAssets(nowProvider()) }
                }
                clearDraftSavedState()
                notifySavedMutation()
                showToast("Card deleted")
                onDeleted()
            } catch (e: Exception) {
                showToast(e.message ?: "Could not delete card", isError = true)
            } finally {
                _uiState.update { it.copy(isSaving = false) }
            }
        }
    }

    fun requestDismiss(onDismiss: () -> Unit) {
        val state = _uiState.value
        if (state.hasUnsavedChanges) {
            _uiState.update { it.copy(showDiscardConfirm = true) }
        } else {
            viewModelScope.launch {
                cleanupDraftAssetsOnCancel()
                clearDraftSavedState()
                onDismiss()
            }
        }
    }

    fun dismissDiscardConfirm() {
        _uiState.update { it.copy(showDiscardConfirm = false) }
    }

    fun confirmDiscard(onDismiss: () -> Unit) {
        _uiState.update { it.copy(showDiscardConfirm = false) }
        viewModelScope.launch {
            cleanupDraftAssetsOnCancel()
            clearDraftSavedState()
            onDismiss()
        }
    }

    suspend fun cleanupDraftAssetsOnCancel() {
        if (sessionUploadedAssetHashes.isEmpty()) return
        sessionUploadedAssetHashes.clear()
        pendingOcclusionUploadHashes.clear()
        runCatching { engine.sweepOrphanAssets(nowProvider()) }
    }

    fun clearToast() {
        _uiState.update { it.copy(toastMessage = null) }
    }

    private fun showToast(message: String, isError: Boolean = false) {
        _uiState.update { it.copy(toastMessage = message, toastIsError = isError) }
    }

    private fun notifySavedMutation() {
        syncCoordinator.notifyLocalMutation()
        syncCoordinator.scheduleDebouncedSync("card_mutation")
        widgetRefreshTrigger.requestRefreshAsync()
    }

    private fun clearDraftSavedState() {
        savedStateHandle.remove<String>(KEY_FRONT)
        savedStateHandle.remove<String>(KEY_BACK)
        savedStateHandle.remove<String>(KEY_SELECTED_DECK_ID)
        savedStateHandle.remove<ArrayList<String>>(KEY_TAGS)
        savedStateHandle.remove<String>(KEY_EDITING_CARD_ID)
        savedStateHandle.remove<Boolean>(KEY_DRAFT_INITIALIZED)
    }

    companion object {
        const val KEY_FRONT = "capture_front"
        const val KEY_BACK = "capture_back"
        const val KEY_SELECTED_DECK_ID = "capture_selected_deck_id"
        const val KEY_TAGS = "capture_tags"
        const val KEY_EDITING_CARD_ID = "capture_editing_card_id"
        const val KEY_DRAFT_INITIALIZED = "capture_draft_initialized"

        fun factory(
            engine: RemEngine,
            syncCoordinator: SyncCoordinator,
            widgetRefreshTrigger: WidgetRefreshTrigger,
            appPreferences: AppPreferencesStore,
            initialDeckId: String? = null,
            editingCardId: String? = null,
        ): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(
                modelClass: Class<T>,
                extras: androidx.lifecycle.viewmodel.CreationExtras,
            ): T {
                val handle = extras.createSavedStateHandle()
                return CardEditorViewModel(
                    savedStateHandle = handle,
                    engine = engine,
                    syncCoordinator = syncCoordinator,
                    widgetRefreshTrigger = widgetRefreshTrigger,
                    appPreferences = appPreferences,
                    initialDeckId = initialDeckId,
                    initialEditingCardId = editingCardId,
                ) as T
            }
        }
    }
}
