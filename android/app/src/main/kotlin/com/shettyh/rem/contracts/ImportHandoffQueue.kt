package com.shettyh.rem.contracts

import android.net.Uri
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * External actions received via OS file handoff (`ACTION_VIEW` `.apkg`/`.colpkg`) or
 * `rem://` deep links, queued safely to avoid colliding with active modal sheets.
 */
sealed interface PendingExternalAction {
    data class ImportApkgUri(
        val uri: Uri,
        val displayName: String? = null,
    ) : PendingExternalAction

    data class OpenReview(
        val deckId: String? = null,
    ) : PendingExternalAction

    data object OpenToday : PendingExternalAction
}

interface ImportHandoffQueue {
    val pendingActions: StateFlow<List<PendingExternalAction>>

    fun enqueue(action: PendingExternalAction)
    fun peek(): PendingExternalAction?
    fun consume(action: PendingExternalAction)
    fun clear()
}

class InMemoryImportHandoffQueue : ImportHandoffQueue {
    private val _pendingActions = MutableStateFlow<List<PendingExternalAction>>(emptyList())
    override val pendingActions: StateFlow<List<PendingExternalAction>> = _pendingActions.asStateFlow()

    override fun enqueue(action: PendingExternalAction) {
        _pendingActions.update { current -> current + action }
    }

    override fun peek(): PendingExternalAction? = _pendingActions.value.firstOrNull()

    override fun consume(action: PendingExternalAction) {
        _pendingActions.update { current ->
            val idx = current.indexOf(action)
            if (idx < 0) current else current.toMutableList().apply { removeAt(idx) }
        }
    }

    override fun clear() {
        _pendingActions.value = emptyList()
    }
}
