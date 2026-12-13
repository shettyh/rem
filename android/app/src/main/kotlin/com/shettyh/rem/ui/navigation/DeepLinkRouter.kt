package com.shettyh.rem.ui.navigation

import android.content.Intent
import android.net.Uri
import com.shettyh.rem.contracts.ImportHandoffQueue
import com.shettyh.rem.contracts.PendingExternalAction
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.sync.OAuthRedirectActivity
import java.util.Locale

sealed interface ReviewDeepLinkResolution {
    data class StartReview(val deckId: String?) : ReviewDeepLinkResolution
    data class AllCaughtUp(val deckName: String?) : ReviewDeepLinkResolution
    data object DeckNotFound : ReviewDeepLinkResolution
}

/**
 * Parses and routes `MainActivity` external intents (`rem://today`, `rem://review`,
 * `rem://review?deck=<id>`, and `.apkg`/`.colpkg` `ACTION_VIEW` file handoffs).
 *
 * Strictly ignores `rem://auth/callback` (owned exclusively by [OAuthRedirectActivity] and
 * consumed by [com.shettyh.rem.sync.OAuthManager] prior to `ON_RESUME`) as well as unsupported
 * schemes (`http`, `https`, `javascript`, etc.).
 */
object DeepLinkRouter {

    private val ANKI_MIME_TYPES: Set<String> = setOf(
        "application/apkg",
        "application/colpkg",
        "application/vnd.anki",
        "application/x-apkg",
        "application/x-colpkg",
    )

    private val GENERIC_ARCHIVE_MIME_TYPES: Set<String> = setOf(
        "application/zip",
        "application/octet-stream",
        "*/*",
    )

    /**
     * Parses an incoming [Intent] into a [PendingExternalAction], or `null` if the intent is not
     * a supported `rem://` deep link or `.apkg`/`.colpkg` file handoff.
     */
    fun parseIntent(intent: Intent?): PendingExternalAction? {
        if (intent == null) return null
        if (intent.action != Intent.ACTION_VIEW) return null

        val uri = intent.data ?: return null
        if (OAuthRedirectActivity.isValidCallbackUri(uri)) {
            return null
        }

        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
        return when (scheme) {
            RemRoutes.DEEP_LINK_SCHEME -> parseRemSchemeUri(uri)
            "content", "file" -> parseFileHandoffUri(uri, intent.type)
            else -> null
        }
    }

    private fun parseRemSchemeUri(uri: Uri): PendingExternalAction? {
        val host = uri.host?.lowercase(Locale.ROOT) ?: return null
        return when (host) {
            RemRoutes.DEEP_LINK_HOST_TODAY -> PendingExternalAction.OpenToday
            RemRoutes.DEEP_LINK_HOST_REVIEW -> {
                val deckId = uri.getQueryParameter(RemRoutes.DEEP_LINK_QUERY_DECK)
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() }
                PendingExternalAction.OpenReview(deckId = deckId)
            }

            else -> null
        }
    }

    private fun parseFileHandoffUri(uri: Uri, rawMimeType: String?): PendingExternalAction? {
        val mime = rawMimeType?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT)
        val hasAnkiMime = mime != null && mime in ANKI_MIME_TYPES
        val lastSegment = uri.lastPathSegment
            ?.substringAfterLast('/')
            ?.substringAfterLast(':')
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val lowerPath = (uri.path ?: lastSegment).orEmpty().lowercase(Locale.ROOT)
        val hasAnkiExtension = lowerPath.endsWith(".apkg") || lowerPath.endsWith(".colpkg")

        if (!hasAnkiMime && !hasAnkiExtension) {
            // Allow opaque content:// URIs only when an explicit archive/generic MIME was routed
            // through our manifest intent filter and the URI path has no contradictory extension.
            val isOpaqueContent = uri.scheme.equals("content", ignoreCase = true) &&
                mime != null &&
                mime in GENERIC_ARCHIVE_MIME_TYPES &&
                !hasContradictoryExtension(lastSegment)
            if (!isOpaqueContent) {
                return null
            }
        }

        val displayNameHint = lastSegment?.takeIf {
            val lower = it.lowercase(Locale.ROOT)
            lower.endsWith(".apkg") || lower.endsWith(".colpkg")
        }
        return PendingExternalAction.ImportApkgUri(
            uri = uri,
            displayName = displayNameHint,
        )
    }

    private fun hasContradictoryExtension(name: String?): Boolean {
        val cleaned = name?.trim()?.takeIf { it.isNotEmpty() } ?: return false
        val dot = cleaned.lastIndexOf('.')
        if (dot <= 0 || dot == cleaned.lastIndex) return false
        val ext = cleaned.substring(dot + 1).lowercase(Locale.ROOT)
        if (ext.isEmpty() || ext.any { !it.isLetterOrDigit() }) return false
        return ext !in setOf("apkg", "colpkg", "zip")
    }

    /**
     * Parses [intent], enqueues any resulting [PendingExternalAction] onto [queue], and scrubs
     * the intent payload so configuration changes never replay a stale deep link.
     */
    fun enqueueFromIntent(
        intent: Intent?,
        queue: ImportHandoffQueue,
    ): PendingExternalAction? {
        val action = parseIntent(intent) ?: return null
        queue.enqueue(action)
        scrubIntent(intent)
        return action
    }

    fun scrubIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.action == Intent.ACTION_VIEW) {
            intent.data = null
            intent.action = Intent.ACTION_MAIN
        }
    }

    /**
     * Modal-collision guard: returns the next queued [PendingExternalAction] only when no
     * blocking modal, active review, or editor screen is open.
     */
    fun nextDispatchableAction(
        pendingActions: List<PendingExternalAction>,
        isBlockedByModal: Boolean,
    ): PendingExternalAction? {
        if (isBlockedByModal) return null
        return pendingActions.firstOrNull()
    }

    /**
     * Checks live due counts before launching `rem://review` or `rem://review?deck=<id>` so
     * 0-due queues display an `"All caught up"` toast instead of opening an empty review session.
     */
    suspend fun resolveReviewDestination(
        engine: RemEngine,
        deckId: String?,
        nowMs: Long = System.currentTimeMillis(),
    ): ReviewDeepLinkResolution {
        val summary = engine.getTodaySummary(nowMs)
        if (deckId.isNullOrBlank()) {
            return if (summary.totalDue > 0u) {
                ReviewDeepLinkResolution.StartReview(deckId = null)
            } else {
                ReviewDeepLinkResolution.AllCaughtUp(deckName = null)
            }
        }

        val targetDeck = summary.decks.firstOrNull { it.id == deckId }
            ?: return ReviewDeepLinkResolution.DeckNotFound

        val tree = DeckTreeBuilder.build(summary.decks)
        val node = DeckTreeBuilder.findNode(deckId, tree)
        val dueCount = node?.dueCount ?: targetDeck.dueCount

        return if (dueCount > 0u) {
            ReviewDeepLinkResolution.StartReview(deckId = deckId)
        } else {
            ReviewDeepLinkResolution.AllCaughtUp(deckName = DeckTreeBuilder.leafName(targetDeck.name))
        }
    }

    /**
     * Formats the `Today` tab badge count capped at `99+`, returning `null` when 0 cards are due.
     */
    fun formatDueBadge(totalDue: UInt): String? = when {
        totalDue == 0u -> null
        totalDue > 99u -> "99+"
        else -> totalDue.toString()
    }
}
