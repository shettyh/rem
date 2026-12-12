package com.shettyh.rem.features.search

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import com.shettyh.rem.features.capture.MarkdownEditorFormatting
import com.shettyh.rem.features.capture.OcclusionCodec
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.CardSearchHitModel
import kotlin.math.max
import kotlin.math.min

enum class CardStateBadge(val label: String) {
    New("New"),
    Learning("Learning"),
    Review("Review"),
    Relearning("Relearning"),
    Suspended("Suspended");

    companion object {
        fun fromCard(card: CardModel): CardStateBadge = when {
            card.suspended -> Suspended
            card.state == 0.toUByte() -> New
            card.state == 1.toUByte() -> Learning
            card.state == 2.toUByte() -> Review
            else -> Relearning
        }
    }
}

data class CardSearchRowMeta(
    val displayDeckName: String,
    val frontPreview: String,
    val backPreview: String?,
    val rationalePreview: String?,
    val clozeBadge: String?,
    val clozeBadgeEmphasized: Boolean,
    val stateBadge: CardStateBadge,
    val visibleTags: List<String>,
    val matchingTags: Set<String>,
    val highlightTerms: List<String>,
)

/**
 * Pure Kotlin search matching, snippet windowing, plain-text extraction, and inline
 * highlighting helpers mirroring `ios/RemApp/Features/Search/CardSearchSupport.swift`.
 */
object SearchSupport {
    const val DEFAULT_FRONT_SNIPPET_LIMIT = 120
    const val DEFAULT_BACK_SNIPPET_LIMIT = 120
    const val DEFAULT_RATIONALE_SNIPPET_LIMIT = 110

    private val QUOTE_CHARS = charArrayOf('"', '\'', '\u2018', '\u2019', '\u201C', '\u201D')
    private val FURIGANA_REGEX = Regex("""\{([^|{}]+)\|([^{}]+)\}""")
    private val IMAGE_MD_REGEX = Regex("""!\[([^\]]*)\]\([^)]*\)""")
    private val LINK_MD_REGEX = Regex("""\[([^\]]+)\]\([^)]*\)""")
    private val MARKDOWN_NOISE_REGEX = Regex("""[*_`~#>-]+""")
    private val WHITESPACE_REGEX = Regex("""\s+""")

    fun formatDeckPath(name: String): String = DeckTreeBuilder.displayPath(name)

    fun matchesDeck(name: String, query: String): Boolean {
        val normalized = normalizeSmartPunctuation(query).trim()
        if (normalized.isEmpty()) return true
        val normalizedName = normalizeSmartPunctuation(name)
        val formatted = formatDeckPath(normalizedName)
        if (normalizedName.contains(normalized, ignoreCase = true) ||
            formatted.contains(normalized, ignoreCase = true)
        ) {
            return true
        }
        if (hasCodePunctuation(normalized)) return false
        val words = normalized
            .split(WHITESPACE_REGEX)
            .map { it.trim(*QUOTE_CHARS) }
            .filter { it.isNotEmpty() }
        return words.size > 1 && words.all { formatted.contains(it, ignoreCase = true) }
    }

    fun deckHighlightTerms(query: String): List<String> {
        val trimmed = normalizeSmartPunctuation(query).trim()
        if (trimmed.isEmpty()) return emptyList()
        if (trimmed.contains("::")) {
            val normalized = formatDeckPath(trimmed)
            val parts = trimmed.split("::")
                .map { it.trim() }
                .filter { it.isNotEmpty() }
            return uniqueSortedLongestFirst(listOf(normalized) + parts)
        }
        return searchTerms(trimmed)
    }

    fun searchTerms(query: String): List<String> {
        val normalized = normalizeSmartPunctuation(query).trim()
        if (normalized.isEmpty()) return emptyList()
        if (hasCodePunctuation(normalized)) return listOf(normalized)
        val rawTokens = normalized
            .split(WHITESPACE_REGEX)
            .map { it.trim(*QUOTE_CHARS) }
            .filter { it.isNotEmpty() }
        val expanded = buildList {
            for (token in rawTokens) {
                add(token)
                if (token.contains('-')) {
                    token.split('-').filter { it.isNotEmpty() }.forEach { add(it) }
                }
            }
        }
        return uniqueSortedLongestFirst(expanded.ifEmpty { listOf(normalized) })
    }

    /**
     * Computes sorted, merged, non-overlapping case-insensitive match ranges inside [text].
     */
    fun highlightRanges(text: String, terms: List<String>): List<IntRange> {
        if (text.isEmpty() || terms.isEmpty()) return emptyList()
        val variants = expandedMatchVariants(terms)
        val rawRanges = mutableListOf<IntRange>()
        for (term in variants) {
            if (term.isEmpty()) continue
            var start = 0
            while (start < text.length) {
                val found = text.indexOf(term, startIndex = start, ignoreCase = true)
                if (found < 0) break
                val endExclusive = found + term.length
                if (endExclusive > found) {
                    rawRanges.add(found until endExclusive)
                }
                start = max(found + 1, endExclusive)
            }
        }
        if (rawRanges.isEmpty()) return emptyList()
        rawRanges.sortWith(compareBy<IntRange> { it.first }.thenByDescending { it.last })

        val merged = mutableListOf<IntRange>()
        for (range in rawRanges) {
            val last = merged.lastOrNull()
            if (last != null && range.first <= last.last + 1) {
                if (range.last > last.last) {
                    merged[merged.lastIndex] = last.first..range.last
                }
            } else {
                merged.add(range)
            }
        }
        return merged
    }

    /**
     * Builds an [AnnotatedString] with inline match highlighting using `searchHighlightText`
     * over `accentTint`.
     */
    fun buildHighlightedText(
        text: String,
        terms: List<String>,
        highlightTextColor: Color,
        highlightBgColor: Color,
    ): AnnotatedString {
        val ranges = highlightRanges(text, terms)
        if (ranges.isEmpty()) return AnnotatedString(text)
        return buildAnnotatedString {
            append(text)
            for (range in ranges) {
                addStyle(
                    style = SpanStyle(
                        color = highlightTextColor,
                        background = highlightBgColor,
                        fontWeight = FontWeight.SemiBold,
                    ),
                    start = range.first,
                    end = (range.last + 1).coerceAtMost(text.length),
                )
            }
        }
    }

    /**
     * Returns a `<= maxLength` plain-text snippet, centering a window around the earliest match
     * when that match falls past the visible prefix.
     */
    fun windowedSnippet(
        plain: String,
        terms: List<String>,
        maxLength: Int = DEFAULT_FRONT_SNIPPET_LIMIT,
    ): String {
        if (maxLength <= 2 || plain.length <= maxLength) return plain
        val ranges = highlightRanges(plain, terms)
        val earliest = ranges.firstOrNull()
        if (earliest != null) {
            val matchStart = earliest.first
            val matchLen = earliest.last - earliest.first + 1
            if (matchStart + matchLen > maxLength - 8) {
                val lead = max(0, (maxLength - matchLen) / 3)
                val startOffset = max(0, matchStart - lead)
                val hasLeadEllipsis = startOffset > 0
                val leadBudget = if (hasLeadEllipsis) 1 else 0
                val preliminaryBudget = max(1, maxLength - leadBudget)
                val hasTrailEllipsis = startOffset + preliminaryBudget < plain.length
                val trailBudget = if (hasTrailEllipsis) 1 else 0
                val sliceBudget = max(1, maxLength - leadBudget - trailBudget)
                val endOffset = min(plain.length, startOffset + sliceBudget)
                val slice = plain.substring(startOffset, endOffset).trim()
                val prefix = if (hasLeadEllipsis) "…" else ""
                val suffix = if (endOffset < plain.length) "…" else ""
                return "$prefix$slice$suffix"
            }
        }
        return "${plain.substring(0, maxLength - 1).trimEnd()}…"
    }

    fun plainTextPreview(markdown: String): String {
        if (markdown.isBlank()) return ""
        val withoutOcclusion = OcclusionCodec.stripOcclusionMarkup(markdown)
        val withoutCloze = MarkdownEditorFormatting.stripClozeSyntax(withoutOcclusion)
        val withoutFurigana = FURIGANA_REGEX.replace(withoutCloze) { it.groupValues[1] }
        val withoutImages = IMAGE_MD_REGEX.replace(withoutFurigana) { match ->
            val alt = match.groupValues[1].trim()
            if (alt.isNotEmpty()) "[Image: $alt]" else "[Image]"
        }
        val withoutLinks = LINK_MD_REGEX.replace(withoutImages) { it.groupValues[1] }
        val cleaned = withoutLinks
            .replace("$$", "")
            .replace("$", "")
            .replace(MARKDOWN_NOISE_REGEX, " ")
            .replace(WHITESPACE_REGEX, " ")
            .trim()
        return cleaned
    }

    fun buildRowMeta(hit: CardSearchHitModel, query: String): CardSearchRowMeta {
        val card = hit.card
        val terms = searchTerms(query)
        val isOcclusion = OcclusionCodec.hasImageOcclusion(card.front)

        val frontRaw = plainTextPreview(card.front).ifBlank { card.front.trim() }
        val frontPreview = if (frontRaw.isEmpty()) {
            "(empty front)"
        } else {
            windowedSnippet(frontRaw, terms, DEFAULT_FRONT_SNIPPET_LIMIT)
        }

        val backRaw = plainTextPreview(card.back).ifBlank { card.back.trim() }
        val backPreview = if (backRaw.isEmpty() || backRaw == frontRaw) {
            null
        } else {
            windowedSnippet(backRaw, terms, DEFAULT_BACK_SNIPPET_LIMIT)
        }

        val clozeIdx = card.clozeIndex?.toInt()
        val (clozeBadge, clozeEmphasized) = when {
            isOcclusion && clozeIdx != null && clozeIdx > 0 -> "IO #$clozeIdx" to true
            isOcclusion -> "IO" to false
            clozeIdx != null && clozeIdx > 0 -> "c$clozeIdx" to true
            else -> null to false
        }

        val matchingTagList = card.tags.filter { matchesAny(it, terms) }
        val matchingTagSet = matchingTagList.toSet()
        val orderedTags = matchingTagList + card.tags.filterNot { it in matchingTagSet }
        val visibleTags = orderedTags.take(4)

        val matchedPrimary = matchesAny(frontRaw, terms) ||
            matchesAny(card.front, terms) ||
            (backRaw.isNotEmpty() && matchesAny(backRaw, terms)) ||
            matchesAny(card.back, terms) ||
            matchingTagSet.isNotEmpty()

        val rationaleRaw = card.rationale?.let { plainTextPreview(it).ifBlank { it.trim() } }.orEmpty()
        val rationalePreview = if (!matchedPrimary && rationaleRaw.isNotEmpty() && matchesAny(rationaleRaw, terms)) {
            windowedSnippet(rationaleRaw, terms, DEFAULT_RATIONALE_SNIPPET_LIMIT)
        } else {
            null
        }

        return CardSearchRowMeta(
            displayDeckName = formatDeckPath(hit.deckName),
            frontPreview = frontPreview,
            backPreview = backPreview,
            rationalePreview = rationalePreview,
            clozeBadge = clozeBadge,
            clozeBadgeEmphasized = clozeEmphasized,
            stateBadge = CardStateBadge.fromCard(card),
            visibleTags = visibleTags,
            matchingTags = matchingTagSet,
            highlightTerms = terms,
        )
    }

    private fun normalizeSmartPunctuation(value: String): String = value
        .replace('\u2018', '\'')
        .replace('\u2019', '\'')
        .replace('\u201C', '"')
        .replace('\u201D', '"')

    private fun expandedMatchVariants(terms: List<String>): List<String> {
        val seen = LinkedHashSet<String>()
        val result = mutableListOf<String>()
        for (term in terms) {
            if (term.isEmpty()) continue
            val candidates = if (term.contains('\'')) {
                listOf(term, term.replace('\'', '\u2019'))
            } else {
                listOf(term)
            }
            for (c in candidates) {
                if (seen.add(c.lowercase())) {
                    result.add(c)
                }
            }
        }
        return result
    }

    private fun uniqueSortedLongestFirst(raw: List<String>): List<String> {
        val seen = LinkedHashSet<String>()
        val unique = mutableListOf<String>()
        for (item in raw) {
            if (seen.add(item.lowercase())) {
                unique.add(item)
            }
        }
        return unique.sortedWith(compareByDescending<String> { it.length }.thenBy { it.lowercase() })
    }

    private fun hasCodePunctuation(query: String): Boolean {
        return query.any { ch ->
            !ch.isLetterOrDigit() &&
                !ch.isWhitespace() &&
                ch != '-' &&
                ch != '\'' &&
                ch != '"' &&
                ch != '\u2018' &&
                ch != '\u2019' &&
                ch != '\u201C' &&
                ch != '\u201D'
        }
    }

    private fun matchesAny(text: String, terms: List<String>): Boolean {
        if (text.isEmpty() || terms.isEmpty()) return false
        val normalized = normalizeSmartPunctuation(text)
        return terms.any { normalized.contains(it, ignoreCase = true) }
    }
}
