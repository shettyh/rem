package com.shettyh.rem.features.decks

import com.shettyh.rem.ffi.DeckSummaryModel

/**
 * Hierarchical representation of Anki-style `Parent::Child` deck names with rolled-up counts.
 */
data class DeckTreeNode(
    val path: String,
    val label: String,
    val depth: Int,
    val deck: DeckSummaryModel?,
    val children: List<DeckTreeNode>,
    val dueCount: UInt,
    val newDueCount: UInt,
    val totalCards: UInt,
    /** Total number of real decks in this subtree (self when real + all descendants). */
    val subtreeDeckCount: Int,
    /** Number of strict descendant real decks, excluding self when real. */
    val subdeckCount: Int,
) {
    val id: String
        get() = deck?.id ?: "group:$path"

    val subtreeCardCount: UInt
        get() = totalCards

    val subtreeDeckIds: List<String>
        get() = buildList(subtreeDeckCount) {
            appendSubtreeDeckIds(this)
        }

    private fun appendSubtreeDeckIds(out: MutableList<String>) {
        if (deck != null) out.add(deck.id)
        for (child in children) {
            child.appendSubtreeDeckIds(out)
        }
    }
}

data class DeckDeleteCopy(
    val title: String,
    val message: String,
    val confirmLabel: String,
)

data class NavigableSubdeck(
    val node: DeckTreeNode,
    val deck: DeckSummaryModel,
    val displayLabel: String,
) {
    val id: String
        get() = deck.id
}

object DeckTreeBuilder {
    const val SEPARATOR: String = "::"

    fun segments(name: String): List<String> =
        name.split(SEPARATOR)
            .map { it.trim() }
            .filter { it.isNotEmpty() }

    fun leafName(name: String): String =
        segments(name).lastOrNull() ?: name

    /** Human-readable display path for nested `Parent::Child` deck names (`Parent / Child`). */
    fun displayPath(name: String): String {
        val parts = segments(name)
        return if (parts.size > 1) parts.joinToString(" / ") else (parts.firstOrNull() ?: name)
    }

    fun ancestorPaths(name: String): List<String> {
        val parts = segments(name)
        if (parts.size <= 1) return emptyList()
        return (1 until parts.size).map { len ->
            parts.subList(0, len).joinToString(SEPARATOR)
        }
    }

    fun findNode(deckId: String, roots: List<DeckTreeNode>): DeckTreeNode? {
        for (node in roots) {
            if (node.deck?.id == deckId) return node
            findNode(deckId, node.children)?.let { return it }
        }
        return null
    }

    fun findNodeByPath(path: String, roots: List<DeckTreeNode>): DeckTreeNode? {
        for (node in roots) {
            if (node.path == path) return node
            findNodeByPath(path, node.children)?.let { return it }
        }
        return null
    }

    /**
     * Promote real decks through any virtual intermediate folders so every descendant remains
     * reachable from its parent detail screen.
     */
    fun navigableChildren(parent: DeckTreeNode): List<NavigableSubdeck> {
        val out = mutableListOf<NavigableSubdeck>()
        val prefix = "${parent.path}$SEPARATOR"
        fun visit(nodes: List<DeckTreeNode>, viaVirtual: Boolean) {
            for (child in nodes) {
                val deck = child.deck
                if (deck != null) {
                    val displayLabel = if (viaVirtual && child.path.startsWith(prefix)) {
                        displayPath(child.path.removePrefix(prefix))
                    } else {
                        child.label
                    }
                    out.add(NavigableSubdeck(node = child, deck = deck, displayLabel = displayLabel))
                } else {
                    visit(child.children, viaVirtual = true)
                }
            }
        }
        visit(parent.children, viaVirtual = false)
        return out
    }

    fun isStrictDescendant(candidate: String, ofRoot: String): Boolean =
        candidate.startsWith("$ofRoot$SEPARATOR")

    fun isDescendantOrSelf(candidate: String, ofRoot: String): Boolean =
        candidate == ofRoot || isStrictDescendant(candidate, ofRoot)

    fun build(summaries: List<DeckSummaryModel>): List<DeckTreeNode> {
        class MutableNode(
            val path: String,
            val label: String,
            val depth: Int,
        ) {
            var deck: DeckSummaryModel? = null
            val children: MutableList<MutableNode> = mutableListOf()
        }

        val roots = mutableListOf<MutableNode>()
        val byPath = LinkedHashMap<String, MutableNode>()

        fun ensureNode(parts: List<String>, depth: Int): MutableNode {
            val path = parts.subList(0, depth + 1).joinToString(SEPARATOR)
            byPath[path]?.let { return it }
            val node = MutableNode(path = path, label = parts[depth], depth = depth)
            byPath[path] = node
            if (depth == 0) {
                roots.add(node)
            } else {
                val parent = ensureNode(parts, depth - 1)
                parent.children.add(node)
            }
            return node
        }

        for (summary in summaries) {
            val parts = segments(summary.name)
            if (parts.isEmpty()) continue
            val node = ensureNode(parts, parts.lastIndex)
            if (node.deck == null) {
                node.deck = summary
            } else {
                val dupNode = MutableNode(
                    path = "${node.path}#${summary.id}",
                    label = node.label,
                    depth = node.depth,
                ).apply { deck = summary }
                if (node.depth == 0) {
                    roots.add(dupNode)
                } else {
                    val parent = ensureNode(parts, node.depth - 1)
                    parent.children.add(dupNode)
                }
            }
        }

        fun freeze(node: MutableNode): DeckTreeNode {
            val frozenChildren = node.children.map(::freeze)
            var due = node.deck?.dueCount ?: 0u
            var newDue = node.deck?.newDueCount ?: 0u
            var total = node.deck?.totalCards ?: 0u
            var descendantDecks = 0
            for (child in frozenChildren) {
                due += child.dueCount
                newDue += child.newDueCount
                total += child.totalCards
                descendantDecks += child.subtreeDeckCount
            }
            val totalDecks = descendantDecks + if (node.deck == null) 0 else 1
            return DeckTreeNode(
                path = node.path,
                label = node.label,
                depth = node.depth,
                deck = node.deck,
                children = frozenChildren,
                dueCount = due,
                newDueCount = newDue,
                totalCards = total,
                subtreeDeckCount = totalDecks,
                subdeckCount = descendantDecks,
            )
        }

        return roots.map(::freeze)
    }

    fun flatten(roots: List<DeckTreeNode>, collapsed: Set<String>): List<DeckTreeNode> {
        val out = mutableListOf<DeckTreeNode>()
        fun visit(nodes: List<DeckTreeNode>) {
            for (node in nodes) {
                out.add(node)
                if (node.children.isNotEmpty() && node.path !in collapsed) {
                    visit(node.children)
                }
            }
        }
        visit(roots)
        return out
    }

    fun pruneCollapsedPaths(collapsed: Set<String>, removedPaths: List<String>): Set<String> {
        if (removedPaths.isEmpty()) return collapsed
        return collapsed.filterNot { existing ->
            removedPaths.any { target ->
                existing == target || isStrictDescendant(existing, target)
            }
        }.toSet()
    }

    fun describeDelete(node: DeckTreeNode): DeckDeleteCopy {
        val cards = node.subtreeCardCount.toInt()
        val cardsText = "$cards ${if (cards == 1) "card" else "cards"}"
        if (node.deck == null) {
            val subdecks = node.subtreeDeckCount
            val decksText = "$subdecks ${if (subdecks == 1) "subdeck" else "subdecks"}"
            return DeckDeleteCopy(
                title = "Delete \"${node.label}\"?",
                message = "Permanently deletes $decksText and $cardsText inside \"${node.path}\" locally and on synced devices.",
                confirmLabel = "Delete all",
            )
        }
        val deckName = node.deck.name
        val subdecks = node.subdeckCount
        if (subdecks > 0) {
            val subText = "$subdecks ${if (subdecks == 1) "subdeck" else "subdecks"}"
            return DeckDeleteCopy(
                title = "Delete \"${node.label}\" and subdecks?",
                message = "Permanently deletes \"$deckName\", $subText, and $cardsText total locally and on synced devices.",
                confirmLabel = "Delete all",
            )
        }
        val body = if (cards > 0) {
            "Permanently deletes \"$deckName\" and its $cardsText locally and on synced devices."
        } else {
            "Permanently deletes the empty deck \"$deckName\" locally and on synced devices."
        }
        return DeckDeleteCopy(
            title = "Delete \"${node.label}\"?",
            message = body,
            confirmLabel = "Delete",
        )
    }

    fun describeDelete(
        deckId: String,
        deckName: String,
        allSummaries: List<DeckSummaryModel>,
    ): DeckDeleteCopy {
        val direct = allSummaries.firstOrNull { it.id == deckId }
        val descendants = allSummaries.filter {
            it.id != deckId && isStrictDescendant(it.name, deckName)
        }
        val label = leafName(deckName)
        val totalCards = ((direct?.totalCards ?: 0u) + descendants.sumOf { it.totalCards }).toInt()
        val cardsText = "$totalCards ${if (totalCards == 1) "card" else "cards"}"
        if (descendants.isNotEmpty()) {
            val subText = "${descendants.size} ${if (descendants.size == 1) "subdeck" else "subdecks"}"
            return DeckDeleteCopy(
                title = "Delete \"$label\" and subdecks?",
                message = "Permanently deletes \"$deckName\", $subText, and $cardsText total locally and on synced devices.",
                confirmLabel = "Delete all",
            )
        }
        val body = if (totalCards > 0) {
            "Permanently deletes \"$deckName\" and its $cardsText locally and on synced devices."
        } else {
            "Permanently deletes the empty deck \"$deckName\" locally and on synced devices."
        }
        return DeckDeleteCopy(
            title = "Delete \"$label\"?",
            message = body,
            confirmLabel = "Delete",
        )
    }
}

/**
 * Mirrors `rem-core`'s learning/relearning step parser: `<digits>[s|m|h|d]` or bare `<digits>` (minutes).
 */
object DeckStepParser {
    fun parseTokens(raw: String): List<String> =
        raw.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }

    fun isValidToken(token: String): Boolean {
        val trimmed = token.trim()
        if (trimmed.isEmpty()) return false
        val last = trimmed.last()
        val numberPart = when {
            last == 's' || last == 'm' || last == 'h' || last == 'd' -> trimmed.dropLast(1)
            last in '0'..'9' -> trimmed
            else -> return false
        }
        if (numberPart.isEmpty()) return false
        return numberPart.all { it in '0'..'9' } && numberPart.toULongOrNull() != null
    }

    fun invalidTokens(raw: String): List<String> =
        parseTokens(raw).filterNot(::isValidToken)
}
