package com.shettyh.rem.features.imports

import android.content.Context
import android.net.Uri
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.shettyh.rem.contracts.PendingExternalAction
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.ApkgImportPreviewModel
import com.shettyh.rem.ffi.ApkgImportResultModel
import com.shettyh.rem.ffi.BackupPreviewModel
import com.shettyh.rem.ffi.ImportResultModel
import com.shettyh.rem.ffi.RemEngine
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.getAndUpdate
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

data class PendingBackupImport(
    val json: String,
    val displayName: String?,
    val preview: BackupPreviewModel,
)

data class PendingApkgImport(
    val stagedFile: StagedApkgFile,
    val preview: ApkgImportPreviewModel,
)

sealed class ImportExportEvent {
    data class ShowMessage(val text: String, val isError: Boolean = false) : ImportExportEvent()
    data class BackupExported(val byteCount: Int) : ImportExportEvent()
    data class BackupImported(val result: ImportResultModel) : ImportExportEvent()
    data class ApkgImported(val result: ApkgImportResultModel) : ImportExportEvent()
}

data class ImportExportUiState(
    val isBusy: Boolean = false,
    val busyMessage: String? = null,
    val pendingBackupImport: PendingBackupImport? = null,
    val pendingApkgImport: PendingApkgImport? = null,
    val lastError: String? = null,
) {
    val hasActiveConfirmation: Boolean
        get() = pendingBackupImport != null || pendingApkgImport != null
}

/**
 * Coordinates JSON backup export/import and streaming `.apkg`/`.colpkg` import lifecycles,
 * guaranteeing deterministic `finally` cleanup of staged temporary files and post-import
 * sync + widget refreshes.
 */
class ImportExportController(
    private val engine: RemEngine,
    private val stager: ApkgImportStager,
    private val syncCoordinator: SyncCoordinator? = null,
    private val widgetRefreshTrigger: WidgetRefreshTrigger? = null,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private val operationMutex = Mutex()

    private val _uiState = MutableStateFlow(ImportExportUiState())
    val uiState: StateFlow<ImportExportUiState> = _uiState.asStateFlow()

    private val _events = MutableSharedFlow<ImportExportEvent>(extraBufferCapacity = 16)
    val events: SharedFlow<ImportExportEvent> = _events.asSharedFlow()

    suspend fun exportBackupToUri(uri: Uri): Result<Int> = operationMutex.withLock {
        setBusy("Exporting backup…")
        try {
            val json = engine.exportBackupJson(nowMs = clockMs())
            val bytesWritten = stager.writeBackupJsonUri(uri, json)
            _events.tryEmit(ImportExportEvent.BackupExported(bytesWritten))
            _events.tryEmit(ImportExportEvent.ShowMessage("Backup exported"))
            Result.success(bytesWritten)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val message = "Export failed: ${e.message ?: "unknown error"}"
            recordError(message)
            Result.failure(e)
        } finally {
            clearBusy()
        }
    }

    suspend fun prepareBackupImport(uri: Uri): Result<PendingBackupImport?> = operationMutex.withLock {
        setBusy("Reading backup…")
        try {
            val (json, displayName) = stager.readBackupJsonUri(uri)
            val preview = engine.previewBackupJson(json)
            if (preview.added.isEmpty() && preview.replaced.isEmpty()) {
                _events.tryEmit(ImportExportEvent.ShowMessage("Backup file contains no decks."))
                return@withLock Result.success(null)
            }
            val pending = PendingBackupImport(
                json = json,
                displayName = displayName,
                preview = preview,
            )
            _uiState.update { it.copy(pendingBackupImport = pending, lastError = null) }
            Result.success(pending)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val message = "Backup import failed: ${e.message ?: "invalid JSON backup"}"
            recordError(message)
            Result.failure(e)
        } finally {
            clearBusy()
        }
    }

    suspend fun confirmBackupImport(): Result<ImportResultModel> = operationMutex.withLock {
        val pending = _uiState.getAndUpdate { it.copy(pendingBackupImport = null) }.pendingBackupImport
            ?: return@withLock Result.failure(IllegalStateException("No pending backup import"))
        setBusy("Importing backup…")
        try {
            val result = engine.importBackupJson(
                json = pending.json,
                replaceExisting = pending.preview.replaced.isNotEmpty(),
                nowMs = clockMs(),
            )
            notifyCollectionMutated("backup_import")
            val total = result.added.size + result.replaced.size
            val deckWord = if (total == 1) "deck" else "decks"
            _events.tryEmit(ImportExportEvent.BackupImported(result))
            _events.tryEmit(ImportExportEvent.ShowMessage("Imported $total $deckWord"))
            Result.success(result)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val message = "Backup import failed: ${e.message ?: "unknown error"}"
            recordError(message)
            Result.failure(e)
        } finally {
            clearBusy()
        }
    }

    fun cancelBackupImport() {
        _uiState.update { it.copy(pendingBackupImport = null) }
    }

    suspend fun prepareApkgImport(
        uri: Uri,
        displayNameHint: String? = null,
    ): Result<PendingApkgImport?> = operationMutex.withLock {
        setBusy("Inspecting Anki archive…")
        var staged: StagedApkgFile? = null
        try {
            staged = stager.stageApkgUri(uri, displayNameHint)
            val preview = engine.previewApkgPath(staged.file.absolutePath)
            if (preview.added.isEmpty() && preview.replaced.isEmpty()) {
                stager.cleanupTempFile(staged.file)
                staged = null
                _events.tryEmit(
                    ImportExportEvent.ShowMessage("No importable cards found in this .apkg file."),
                )
                return@withLock Result.success(null)
            }
            val pending = PendingApkgImport(
                stagedFile = staged,
                preview = preview,
            )
            // Replace any prior unconfirmed staged archive without leaking its temp file.
            val previous = _uiState
                .getAndUpdate { it.copy(pendingApkgImport = pending, lastError = null) }
                .pendingApkgImport
            if (previous != null && previous.stagedFile.file != staged.file) {
                stager.cleanupTempFile(previous.stagedFile.file)
            }
            Result.success(pending)
        } catch (e: CancellationException) {
            stager.cleanupTempFile(staged?.file)
            throw e
        } catch (e: Exception) {
            stager.cleanupTempFile(staged?.file)
            val message = "Anki import failed: ${e.message ?: "unable to read archive"}"
            recordError(message)
            Result.failure(e)
        } finally {
            clearBusy()
        }
    }

    suspend fun confirmApkgImport(): Result<ApkgImportResultModel> = operationMutex.withLock {
        val pending = _uiState.getAndUpdate { it.copy(pendingApkgImport = null) }.pendingApkgImport
            ?: return@withLock Result.failure(IllegalStateException("No pending .apkg import"))
        setBusy("Importing Anki deck…")
        try {
            val result = engine.importApkgPath(
                path = pending.stagedFile.file.absolutePath,
                nowMs = clockMs(),
            )
            notifyCollectionMutated("apkg_import")
            val deckCount = result.added.size + result.replaced.size
            val deckWord = if (deckCount == 1) "deck" else "decks"
            val cardWord = if (result.importedCards == 1u) "card" else "cards"
            val warnSuffix = if (result.warnings.isEmpty()) {
                ""
            } else {
                val warnWord = if (result.warnings.size == 1) "warning" else "warnings"
                " (${result.warnings.size} $warnWord)"
            }
            _events.tryEmit(ImportExportEvent.ApkgImported(result))
            _events.tryEmit(
                ImportExportEvent.ShowMessage(
                    "Imported ${result.importedCards} $cardWord across $deckCount $deckWord$warnSuffix",
                ),
            )
            Result.success(result)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val message = "Anki import failed: ${e.message ?: "unknown error"}"
            recordError(message)
            Result.failure(e)
        } finally {
            // Guaranteed cleanup on success, failure, or coroutine cancellation.
            stager.cleanupTempFile(pending.stagedFile.file)
            clearBusy()
        }
    }

    fun cancelApkgImport() {
        val pending = _uiState.getAndUpdate { it.copy(pendingApkgImport = null) }.pendingApkgImport
        stager.cleanupTempFile(pending?.stagedFile?.file)
    }

    fun dismissError() {
        _uiState.update { it.copy(lastError = null) }
    }

    fun clear() {
        val pending = _uiState.getAndUpdate {
            it.copy(
                pendingApkgImport = null,
                pendingBackupImport = null,
                isBusy = false,
                busyMessage = null,
            )
        }.pendingApkgImport
        stager.cleanupTempFile(pending?.stagedFile?.file)
    }

    private fun setBusy(message: String) {
        _uiState.update { it.copy(isBusy = true, busyMessage = message, lastError = null) }
    }

    private fun clearBusy() {
        _uiState.update { it.copy(isBusy = false, busyMessage = null) }
    }

    private fun recordError(message: String) {
        _uiState.update { it.copy(lastError = message) }
        _events.tryEmit(ImportExportEvent.ShowMessage(message, isError = true))
    }

    private fun notifyCollectionMutated(reason: String) {
        syncCoordinator?.notifyLocalMutation()
        syncCoordinator?.scheduleDebouncedSync(reason)
        widgetRefreshTrigger?.requestRefreshAsync()
    }

    companion object {
        private val EXPORT_DATE_FORMATTER: DateTimeFormatter =
            DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.US)

        fun suggestedBackupFilename(
            nowMs: Long = System.currentTimeMillis(),
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): String {
            val date = Instant.ofEpochMilli(nowMs).atZone(zoneId).toLocalDate()
            return "rem-backup-${date.format(EXPORT_DATE_FORMATTER)}.json"
        }

        fun formatApkgPreviewSummary(preview: ApkgImportPreviewModel): String {
            val deckCount = preview.added.size + preview.replaced.size
            val deckWord = if (deckCount == 1) "deck" else "decks"
            val cardWord = if (preview.totalCards == 1u) "card" else "cards"
            val mediaPart = if (preview.mediaCount > 0u) ", ${preview.mediaCount} media" else ""
            val revPart = if (preview.reviewLogs > 0u) ", ${preview.reviewLogs} review logs" else ""
            val base = if (preview.replaced.isEmpty()) {
                "Found $deckCount $deckWord, ${preview.totalCards} $cardWord$mediaPart$revPart."
            } else {
                val names = preview.replaced.joinToString(", ")
                "Found $deckCount $deckWord, ${preview.totalCards} $cardWord$mediaPart$revPart. Existing deck(s) will be replaced: $names."
            }
            return if (preview.warnings.isEmpty()) {
                base
            } else {
                val shown = preview.warnings.take(2).joinToString(" ")
                "$base\n\nNote: $shown"
            }
        }

        fun formatBackupPreviewSummary(preview: BackupPreviewModel): String {
            val deckCount = preview.added.size + preview.replaced.size
            val deckWord = if (deckCount == 1) "deck" else "decks"
            val cardWord = if (preview.totalCards == 1u) "card" else "cards"
            if (preview.replaced.isEmpty()) {
                return "Ready to import $deckCount new $deckWord (${preview.totalCards} $cardWord)."
            }
            val replacedNames = preview.replaced.joinToString(", ")
            return if (preview.added.isEmpty()) {
                "Importing will replace existing deck(s): $replacedNames (${preview.totalCards} $cardWord)."
            } else {
                "Importing will replace existing deck(s): $replacedNames. " +
                    "${preview.added.size} new deck(s) will be added alongside them (${preview.totalCards} $cardWord total)."
            }
        }
    }
}

class ImportExportViewModel(
    val controller: ImportExportController,
) : ViewModel() {

    val uiState: StateFlow<ImportExportUiState> = controller.uiState
    val events: SharedFlow<ImportExportEvent> = controller.events

    fun exportBackup(uri: Uri) {
        viewModelScope.launch {
            controller.exportBackupToUri(uri)
        }
    }

    fun prepareBackupImport(uri: Uri) {
        viewModelScope.launch {
            controller.prepareBackupImport(uri)
        }
    }

    fun confirmBackupImport() {
        viewModelScope.launch {
            controller.confirmBackupImport()
        }
    }

    fun cancelBackupImport() {
        controller.cancelBackupImport()
    }

    fun prepareApkgImport(uri: Uri, displayNameHint: String? = null) {
        viewModelScope.launch {
            controller.prepareApkgImport(uri, displayNameHint)
        }
    }

    fun confirmApkgImport() {
        viewModelScope.launch {
            controller.confirmApkgImport()
        }
    }

    fun cancelApkgImport() {
        controller.cancelApkgImport()
    }

    fun handleExternalApkgAction(action: PendingExternalAction.ImportApkgUri) {
        prepareApkgImport(action.uri, action.displayName)
    }

    override fun onCleared() {
        controller.clear()
        super.onCleared()
    }

    companion object {
        fun factory(
            context: Context,
            services: RemAppServices,
        ): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T {
                require(modelClass.isAssignableFrom(ImportExportViewModel::class.java)) {
                    "Unknown ViewModel class: ${modelClass.name}"
                }
                val stager = ApkgImportStager(context = context)
                val controller = ImportExportController(
                    engine = services.engine,
                    stager = stager,
                    syncCoordinator = services.syncCoordinator,
                    widgetRefreshTrigger = services.widgetRefreshTrigger,
                )
                return ImportExportViewModel(controller) as T
            }
        }
    }
}
