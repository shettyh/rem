package com.shettyh.rem.share

import android.content.Context
import android.content.Intent
import com.shettyh.rem.contracts.AppPreferencesStore
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.media.ProcessedImage
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.UUID

data class ShareDraftImage(
    val id: String = UUID.randomUUID().toString(),
    val processed: ProcessedImage,
    val altText: String? = null,
)

data class ShareCaptureUiState(
    val decks: List<DeckModel> = emptyList(),
    val selectedDeckId: String? = null,
    val front: String = "",
    val back: String = "",
    val sourceUrl: String? = null,
    val includeSourceLink: Boolean = true,
    val images: List<ShareDraftImage> = emptyList(),
    val imagePlacement: ShareImagePlacement = ShareImagePlacement.Front,
    val isLoading: Boolean = true,
    val isSaving: Boolean = false,
    val didSave: Boolean = false,
    val savedCards: List<CardModel> = emptyList(),
    val warningMessage: String? = null,
    val errorMessage: String? = null,
) {
    val selectedDeck: DeckModel?
        get() = decks.firstOrNull { it.id == selectedDeckId }

    val canSave: Boolean
        get() = (front.isNotBlank() || images.isNotEmpty()) && !isLoading && !isSaving && !didSave
}

/**
 * State holder for [ShareCaptureActivity].
 *
 * Guarantees:
 * - Never writes assets or cards to [RemEngine] until [save] is explicitly confirmed.
 * - Auto-creates `"Inbox"` deck on save when the user's collection has no decks.
 * - Never invokes [RemEngine.sweepOrphanAssets] on cancel so unsaved assets belonging to an
 *   active QuickCapture draft in the same process are never evicted.
 */
class ShareCaptureViewModel(
    private val engine: RemEngine,
    private val appPreferences: AppPreferencesStore,
    private val syncCoordinator: SyncCoordinator,
    private val widgetRefreshTrigger: WidgetRefreshTrigger,
    private val extractor: ShareIntentExtractor = ShareIntentExtractor(),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val clock: () -> Long = { System.currentTimeMillis() },
) {
    private val _uiState = MutableStateFlow(ShareCaptureUiState())
    val uiState: StateFlow<ShareCaptureUiState> = _uiState.asStateFlow()

    suspend fun initialize(context: Context, intent: Intent?) {
        _uiState.update { it.copy(isLoading = true, errorMessage = null) }
        val (payload, decks) = withContext(ioDispatcher) {
            val extracted = extractor.extract(context.applicationContext, intent)
            val loadedDecks = runCatching { engine.listDecks() }.getOrElse { emptyList() }
            extracted to loadedDecks
        }
        val preferredDeckId = appPreferences.preferences.value.lastSelectedDeckId
        val selectedDeckId = when {
            preferredDeckId != null && decks.any { it.id == preferredDeckId } -> preferredDeckId
            decks.isNotEmpty() -> decks.first().id
            else -> null
        }

        _uiState.value = ShareCaptureUiState(
            decks = decks,
            selectedDeckId = selectedDeckId,
            front = payload.frontText,
            back = payload.backText,
            sourceUrl = payload.sourceUrl,
            includeSourceLink = !payload.sourceUrl.isNullOrBlank(),
            images = payload.images.map { img ->
                ShareDraftImage(
                    processed = img.processed,
                    altText = img.altText,
                )
            },
            imagePlacement = ShareImagePlacement.Front,
            isLoading = false,
            warningMessage = payload.warnings.joinToString("\n").takeIf { it.isNotBlank() },
        )
    }

    fun selectDeck(deckId: String) {
        _uiState.update { it.copy(selectedDeckId = deckId, errorMessage = null) }
    }

    fun updateFront(value: String) {
        _uiState.update { it.copy(front = value, errorMessage = null) }
    }

    fun updateBack(value: String) {
        _uiState.update { it.copy(back = value, errorMessage = null) }
    }

    fun updateImagePlacement(placement: ShareImagePlacement) {
        _uiState.update { it.copy(imagePlacement = placement) }
    }

    fun removeImage(imageId: String) {
        _uiState.update { state ->
            state.copy(images = state.images.filterNot { it.id == imageId })
        }
    }

    fun dismissSourceLink() {
        _uiState.update { it.copy(includeSourceLink = false) }
    }

    /**
     * Cancels capture purely in memory. Explicitly does NOT call `putAsset`, `createCardOrCloze`,
     * or `sweepOrphanAssets()`.
     */
    fun cancel() {
        _uiState.update {
            it.copy(
                images = emptyList(),
                isSaving = false,
            )
        }
    }

    fun saveAsync(scope: CoroutineScope, onSaved: () -> Unit = {}) {
        scope.launch {
            val result = save()
            if (result.isSuccess) {
                onSaved()
            }
        }
    }

    suspend fun save(): Result<List<CardModel>> {
        val snapshot = _uiState.value
        if (!snapshot.canSave) {
            return Result.failure(IllegalStateException("Nothing to save"))
        }

        _uiState.update { it.copy(isSaving = true, errorMessage = null) }
        return try {
            val nowMs = clock()
            val (targetDeckId, createdCards) = withContext(ioDispatcher) {
                val deckId = resolveTargetDeckId(snapshot.selectedDeckId, nowMs)
                val imageMarkdownLines = snapshot.images.map { img ->
                    val hash = engine.putAsset(img.processed.bytes, img.processed.mimeType, nowMs)
                    val safeAlt = (img.altText ?: "image")
                        .replace("[", "")
                        .replace("]", "")
                        .trim()
                        .ifEmpty { "image" }
                    "![$safeAlt](asset:$hash)"
                }

                val composed = composeCardFields(
                    frontInput = snapshot.front,
                    backInput = snapshot.back,
                    imageMarkdownLines = imageMarkdownLines,
                    imagePlacement = snapshot.imagePlacement,
                    sourceUrl = snapshot.sourceUrl.takeIf { snapshot.includeSourceLink },
                )

                val cards = engine.createCardOrCloze(
                    deckId = deckId,
                    front = composed.first,
                    back = composed.second,
                    tags = emptyList(),
                    nowMs = nowMs,
                )
                deckId to cards
            }

            runCatching { appPreferences.setLastSelectedDeckId(targetDeckId) }
            syncCoordinator.notifyLocalMutation()
            syncCoordinator.scheduleDebouncedSync("share_capture")
            widgetRefreshTrigger.requestRefreshAsync()

            _uiState.update {
                it.copy(
                    selectedDeckId = targetDeckId,
                    isSaving = false,
                    didSave = true,
                    savedCards = createdCards,
                    errorMessage = null,
                )
            }
            Result.success(createdCards)
        } catch (e: Exception) {
            _uiState.update {
                it.copy(
                    isSaving = false,
                    errorMessage = e.message ?: "Failed to save card",
                )
            }
            Result.failure(e)
        }
    }

    private suspend fun resolveTargetDeckId(selectedDeckId: String?, nowMs: Long): String {
        if (!selectedDeckId.isNullOrBlank()) {
            val existing = engine.getDeck(selectedDeckId)
            if (existing != null) return existing.id
        }
        val existingDecks = engine.listDecks()
        val existingInbox = existingDecks.firstOrNull {
            it.name.equals(ShareIntentExtractor.DEFAULT_INBOX_DECK_NAME, ignoreCase = true)
        }
        if (existingInbox != null) return existingInbox.id
        if (existingDecks.isNotEmpty() && selectedDeckId == null) {
            return existingDecks.first().id
        }
        val inbox = engine.createDeck(
            name = ShareIntentExtractor.DEFAULT_INBOX_DECK_NAME,
            color = null,
            icon = null,
            nowMs = nowMs,
        )
        return inbox.id
    }

    companion object {
        fun composeCardFields(
            frontInput: String,
            backInput: String,
            imageMarkdownLines: List<String>,
            imagePlacement: ShareImagePlacement,
            sourceUrl: String?,
        ): Pair<String, String> {
            val trimmedFront = frontInput.trim()
            val trimmedBack = backInput.trim()
            val imagesBlock = imageMarkdownLines.joinToString("\n\n")

            val frontWithImages = if (imagesBlock.isNotEmpty() && imagePlacement == ShareImagePlacement.Front) {
                listOf(trimmedFront, imagesBlock).filter { it.isNotEmpty() }.joinToString("\n\n")
            } else {
                trimmedFront.ifEmpty { imagesBlock }
            }

            val backParts = mutableListOf<String>()
            if (trimmedBack.isNotEmpty()) {
                backParts.add(trimmedBack)
            }
            if (imagesBlock.isNotEmpty() && imagePlacement == ShareImagePlacement.Back && trimmedFront.isNotEmpty()) {
                backParts.add(imagesBlock)
            }
            if (!sourceUrl.isNullOrBlank()) {
                val host = ShareIntentExtractor.formatUrlHost(sourceUrl)
                backParts.add("Source: [$host]($sourceUrl)")
            }

            return frontWithImages to backParts.joinToString("\n\n")
        }
    }
}
