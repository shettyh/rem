package com.shettyh.rem.ui.navigation

import android.net.Uri
import com.shettyh.rem.ffi.CustomStudyModeModel

/**
 * Four static top-level navigation destinations shared across Compact NavigationBar
 * and Medium/Expanded NavigationRail. Settings is triggered from the top app bar gear icon
 * on compact widths (`< 600.dp`) or the persistent NavigationRail anchor on expanded widths.
 */
enum class RemTopLevelDestination(
    val route: String,
    val label: String,
) {
    Today(RemRoutes.TODAY, "Today"),
    Decks(RemRoutes.DECKS, "Decks"),
    Stats(RemRoutes.STATS, "Stats"),
    Search(RemRoutes.SEARCH, "Search"),
}

object RemRoutes {
    const val ONBOARDING = "onboarding"
    const val TODAY = "today"
    const val DECKS = "decks"
    const val DECK_DETAIL_ARG_ID = "deckId"
    const val DECK_DETAIL = "decks/{$DECK_DETAIL_ARG_ID}"
    const val STATS = "stats"
    const val SEARCH = "search"
    const val SETTINGS = "settings"

    const val REVIEW_ARG_DECK_ID = "deckId"
    const val REVIEW_ARG_CUSTOM_MODE = "customMode"
    const val REVIEW_ARG_CUSTOM_VALUE = "customValue"
    const val REVIEW =
        "review?$REVIEW_ARG_DECK_ID={$REVIEW_ARG_DECK_ID}&$REVIEW_ARG_CUSTOM_MODE={$REVIEW_ARG_CUSTOM_MODE}&$REVIEW_ARG_CUSTOM_VALUE={$REVIEW_ARG_CUSTOM_VALUE}"

    const val CAPTURE_ARG_DECK_ID = "deckId"
    const val CAPTURE_ARG_CARD_ID = "cardId"
    const val CAPTURE =
        "capture?$CAPTURE_ARG_DECK_ID={$CAPTURE_ARG_DECK_ID}&$CAPTURE_ARG_CARD_ID={$CAPTURE_ARG_CARD_ID}"

    const val IMPORT_APKG = "import_apkg"

    // Deep-link scheme & host partition (strictly separated from OAuthRedirectActivity)
    const val DEEP_LINK_SCHEME = "rem"
    const val DEEP_LINK_HOST_TODAY = "today"
    const val DEEP_LINK_HOST_REVIEW = "review"
    const val DEEP_LINK_HOST_AUTH = "auth"
    const val DEEP_LINK_PATH_AUTH_CALLBACK = "/callback"
    const val DEEP_LINK_QUERY_DECK = "deck"

    fun deckDetail(deckId: String): String = "decks/${Uri.encode(deckId)}"

    fun review(
        deckId: String? = null,
        customMode: CustomStudyModeModel? = null,
        customValue: UInt? = null,
    ): String {
        val params = buildList {
            if (!deckId.isNullOrBlank()) add("$REVIEW_ARG_DECK_ID=${Uri.encode(deckId)}")
            if (customMode != null) add("$REVIEW_ARG_CUSTOM_MODE=${customMode.name}")
            if (customValue != null) add("$REVIEW_ARG_CUSTOM_VALUE=$customValue")
        }
        return if (params.isEmpty()) "review" else "review?${params.joinToString("&")}"
    }

    fun capture(
        deckId: String? = null,
        cardId: String? = null,
    ): String {
        val params = buildList {
            if (!deckId.isNullOrBlank()) add("$CAPTURE_ARG_DECK_ID=${Uri.encode(deckId)}")
            if (!cardId.isNullOrBlank()) add("$CAPTURE_ARG_CARD_ID=${Uri.encode(cardId)}")
        }
        return if (params.isEmpty()) "capture" else "capture?${params.joinToString("&")}"
    }
}
