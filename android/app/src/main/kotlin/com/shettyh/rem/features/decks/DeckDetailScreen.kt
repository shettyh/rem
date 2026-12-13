package com.shettyh.rem.features.decks

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PauseCircleOutline
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.PlayCircleOutline
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Style
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ui.components.RemCardSurface
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemGroupedDivider
import com.shettyh.rem.ui.components.RemGroupedSection
import com.shettyh.rem.ui.components.RemPillBadge
import com.shettyh.rem.ui.components.RemPillTone
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

private enum class CardListFilter(val label: String) {
    All("All"),
    Active("Active"),
    Suspended("Suspended"),
}

internal data class DeckAncestorCrumb(
    val path: String,
    val label: String,
    val deckId: String?,
)

internal fun buildDeckAncestorCrumbs(
    deckName: String,
    allSummaries: List<DeckSummaryModel>,
): List<DeckAncestorCrumb> {
    val paths = DeckTreeBuilder.ancestorPaths(deckName)
    if (paths.isEmpty()) return emptyList()
    val byName = LinkedHashMap<String, String>(allSummaries.size)
    for (summary in allSummaries) {
        byName.putIfAbsent(summary.name, summary.id)
    }
    return paths.map { path ->
        DeckAncestorCrumb(
            path = path,
            label = DeckTreeBuilder.leafName(path),
            deckId = byName[path],
        )
    }
}

internal fun matchesInDeckQuery(card: CardModel, query: String): Boolean {
    val trimmed = query.trim().lowercase()
    if (trimmed.isEmpty()) return true
    val terms = trimmed.split(Regex("\\s+")).filter { it.isNotEmpty() }
    if (terms.isEmpty()) return true
    val frontLower = card.front.lowercase()
    val backLower = card.back.lowercase()
    val tagsLower = card.tags.map { it.lowercase() }
    return terms.all { term ->
        frontLower.contains(term) ||
            backLower.contains(term) ||
            tagsLower.any { it.contains(term) }
    }
}

/**
 * Standalone route wrapper for `decks/{deckId}`.
 */
@Composable
fun DeckDetailScreen(
    deckId: String,
    onBack: () -> Unit,
    onStartStudy: (deckId: String, customMode: CustomStudyModeModel?, customValue: UInt?) -> Unit,
    onOpenSubdeck: (deckId: String) -> Unit,
    onAddCard: (deckId: String) -> Unit,
    onEditCard: (deckId: String, cardId: String) -> Unit,
    modifier: Modifier = Modifier,
    services: RemAppServices = LocalRemAppServices.current,
    viewModel: DecksViewModel = viewModel(factory = DecksViewModel.factory(services)),
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    LaunchedEffect(deckId) {
        viewModel.selectDeck(deckId)
    }

    DeckDetailPane(
        deckId = deckId,
        deck = uiState.decksById[deckId],
        summary = uiState.summaries.firstOrNull { it.id == deckId },
        node = DeckTreeBuilder.findNode(deckId, uiState.roots),
        allSummaries = uiState.summaries,
        cards = if (uiState.selectedDeckId == deckId) uiState.selectedDeckCards else emptyList(),
        isLoading = uiState.isLoading || (uiState.selectedDeckId == deckId && uiState.isLoadingCards),
        showBackButton = true,
        services = services,
        onBack = onBack,
        onStartStudy = onStartStudy,
        onOpenSubdeck = onOpenSubdeck,
        onAddCard = onAddCard,
        onEditCard = onEditCard,
        onDeleteCard = { cardId -> viewModel.deleteCard(cardId) },
        onToggleCardSuspended = { card -> viewModel.toggleCardSuspended(card) },
        onRefresh = { viewModel.refresh() },
        onDeckDeleted = onBack,
        modifier = modifier,
    )
}

/**
 * Reusable Deck Detail pane used both by [DeckDetailScreen] and inside [DecksScreen]'s
 * adaptive [androidx.compose.material3.adaptive.layout.ListDetailPaneScaffold].
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun DeckDetailPane(
    deckId: String,
    deck: DeckModel?,
    summary: DeckSummaryModel?,
    node: DeckTreeNode?,
    allSummaries: List<DeckSummaryModel>,
    cards: List<CardModel>,
    isLoading: Boolean,
    showBackButton: Boolean,
    services: RemAppServices,
    onBack: () -> Unit,
    onStartStudy: (deckId: String, customMode: CustomStudyModeModel?, customValue: UInt?) -> Unit,
    onOpenSubdeck: (deckId: String) -> Unit,
    onAddCard: (deckId: String) -> Unit,
    onEditCard: (deckId: String, cardId: String) -> Unit,
    onDeleteCard: suspend (cardId: String) -> Result<Unit>,
    onToggleCardSuspended: suspend (card: CardModel) -> Result<CardModel>,
    onRefresh: () -> Unit,
    onDeckDeleted: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val scope = rememberCoroutineScope()

    var showOptionsSheet by rememberSaveable(deckId) { mutableStateOf(false) }
    var showCustomStudySheet by rememberSaveable(deckId) { mutableStateOf(false) }
    var showOverflowMenu by remember { mutableStateOf(false) }
    var cardPendingDelete by remember { mutableStateOf<CardModel?>(null) }
    var filter by rememberSaveable(deckId) { mutableStateOf(CardListFilter.All) }
    var searchQuery by rememberSaveable(deckId) { mutableStateOf("") }
    var selectedTag by rememberSaveable(deckId) { mutableStateOf<String?>(null) }

    val deckName = deck?.name ?: summary?.name ?: "Deck"
    val deckColor = deck?.color ?: summary?.color
    val deckIcon = deck?.icon ?: summary?.icon
    val dueCount = node?.dueCount ?: summary?.dueCount ?: 0u
    val newDueCount = node?.newDueCount ?: summary?.newDueCount ?: 0u
    val totalCards = node?.totalCards ?: summary?.totalCards ?: cards.size.toUInt()
    val masteredPercent = ((summary?.masteredRatio ?: 0.0) * 100.0).roundToInt().coerceIn(0, 100)
    val subdecks = remember(node) { node?.let(DeckTreeBuilder::navigableChildren) ?: emptyList() }
    val ancestors = remember(deckName, allSummaries) {
        buildDeckAncestorCrumbs(deckName, allSummaries)
    }

    val availableTags = remember(cards) {
        cards.flatMap { it.tags }
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()
            .sortedBy { it.lowercase() }
    }
    val effectiveSelectedTag = selectedTag?.takeIf { tag ->
        availableTags.any { it.equals(tag, ignoreCase = true) }
    }

    val filteredCards = remember(cards, filter, searchQuery, effectiveSelectedTag) {
        cards.filter { card ->
            val matchesStatus = when (filter) {
                CardListFilter.All -> true
                CardListFilter.Active -> !card.suspended
                CardListFilter.Suspended -> card.suspended
            }
            val matchesTag = effectiveSelectedTag == null ||
                card.tags.any { it.equals(effectiveSelectedTag, ignoreCase = true) }
            matchesStatus && matchesTag && matchesInDeckQuery(card, searchQuery)
        }
    }

    val hasActiveFilter = filter != CardListFilter.All ||
        searchQuery.isNotBlank() ||
        effectiveSelectedTag != null

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("deckDetail.root"),
        containerColor = colors.groupedBg,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    if (showBackButton) {
                        IconButton(
                            onClick = onBack,
                            modifier = Modifier.testTag("deckDetail.backButton"),
                        ) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                                contentDescription = "Back",
                                tint = colors.text,
                            )
                        }
                    }
                },
                title = {
                    Text(
                        text = DeckTreeBuilder.leafName(deckName),
                        style = MaterialTheme.typography.titleLarge,
                        color = colors.text,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                actions = {
                    IconButton(
                        onClick = { onAddCard(deckId) },
                        modifier = Modifier.testTag("deckDetail.addCardButton"),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Add,
                            contentDescription = "Add card to deck",
                            tint = colors.text,
                        )
                    }
                    Box {
                        IconButton(
                            onClick = { showOverflowMenu = true },
                            modifier = Modifier.testTag("deckDetail.overflowButton"),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.MoreVert,
                                contentDescription = "More deck actions",
                                tint = colors.text,
                            )
                        }
                        DropdownMenu(
                            expanded = showOverflowMenu,
                            onDismissRequest = { showOverflowMenu = false },
                        ) {
                            DropdownMenuItem(
                                text = { Text("Custom Study") },
                                leadingIcon = {
                                    Icon(Icons.Outlined.Style, contentDescription = null)
                                },
                                onClick = {
                                    showOverflowMenu = false
                                    showCustomStudySheet = true
                                },
                                modifier = Modifier.testTag("deckDetail.menu.customStudy"),
                            )
                            DropdownMenuItem(
                                text = { Text("Deck Options") },
                                leadingIcon = {
                                    Icon(Icons.Outlined.Tune, contentDescription = null)
                                },
                                onClick = {
                                    showOverflowMenu = false
                                    showOptionsSheet = true
                                },
                                modifier = Modifier.testTag("deckDetail.menu.options"),
                            )
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.groupedBg,
                    scrolledContainerColor = colors.chrome,
                ),
            )
        },
    ) { innerPadding ->
        if (isLoading && deck == null && summary == null) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator(color = colors.accent)
            }
        } else {
            RemReadableContainer(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding),
            ) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(
                        start = 16.dp,
                        end = 16.dp,
                        top = 6.dp,
                        bottom = 28.dp,
                    ),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (ancestors.isNotEmpty()) {
                        item(key = "breadcrumbs") {
                            DeckAncestorBreadcrumbBar(
                                ancestors = ancestors,
                                onNavigateToAncestor = onOpenSubdeck,
                            )
                        }
                    }

                    // Quiet Paper Deck Header Card
                    item(key = "header") {
                        DeckDetailHeaderCard(
                            deckName = deckName,
                            deckColor = deckColor,
                            deckIcon = deckIcon,
                            hasSubdecks = subdecks.isNotEmpty(),
                            totalCards = totalCards,
                            dueCount = dueCount,
                            newDueCount = newDueCount,
                            masteredPercent = masteredPercent,
                            onStudy = { onStartStudy(deckId, null, null) },
                            onCustomStudy = { showCustomStudySheet = true },
                        )
                    }

                    // Subdecks section
                    if (subdecks.isNotEmpty()) {
                        item(key = "subdecks_section") {
                            RemGroupedSection(
                                title = "Subdecks",
                                trailingHeaderText = "${subdecks.size}",
                                modifier = Modifier.testTag("deckDetail.subdecksSection"),
                            ) {
                                subdecks.forEachIndexed { index, sub ->
                                    DeckDetailSubdeckRow(
                                        subdeck = sub,
                                        onClick = { onOpenSubdeck(sub.deck.id) },
                                    )
                                    if (index < subdecks.lastIndex) {
                                        RemGroupedDivider(startIndent = 50.dp)
                                    }
                                }
                            }
                        }
                    }

                    // Inline search + status/tag filters
                    if (cards.isNotEmpty() || searchQuery.isNotBlank()) {
                        item(key = "card_filters") {
                            DeckCardFilterBar(
                                searchQuery = searchQuery,
                                onSearchQueryChange = { searchQuery = it },
                                statusFilter = filter,
                                onStatusFilterChange = { filter = it },
                                availableTags = availableTags,
                                selectedTag = effectiveSelectedTag,
                                onSelectTag = { tag ->
                                    selectedTag = if (tag != null && tag.equals(effectiveSelectedTag, ignoreCase = true)) {
                                        null
                                    } else {
                                        tag
                                    }
                                },
                            )
                        }
                    }

                    // Grouped Card Rows or Empty State
                    if (filteredCards.isEmpty()) {
                        item(key = "empty_cards") {
                            RemCardSurface(
                                modifier = Modifier.fillMaxWidth(),
                                elevated = false,
                                contentPadding = PaddingValues(0.dp),
                            ) {
                                RemEmptyState(
                                    icon = Icons.Outlined.Style,
                                    title = if (cards.isEmpty()) "No cards in this deck" else "No matching cards",
                                    subtitle = if (cards.isEmpty()) {
                                        "Add your first flashcard, cloze deletion, or image occlusion card."
                                    } else {
                                        "Try adjusting your search query, status filter, or tag filter."
                                    },
                                    primaryActionLabel = when {
                                        cards.isEmpty() -> "Add Card"
                                        hasActiveFilter -> "Clear filters"
                                        else -> null
                                    },
                                    onPrimaryAction = when {
                                        cards.isEmpty() -> {
                                            { onAddCard(deckId) }
                                        }

                                        hasActiveFilter -> {
                                            {
                                                searchQuery = ""
                                                filter = CardListFilter.All
                                                selectedTag = null
                                            }
                                        }

                                        else -> null
                                    },
                                )
                            }
                        }
                    } else {
                        item(key = "cards_section") {
                            val sectionTitle = if (subdecks.isNotEmpty()) "Cards in this deck" else "Cards"
                            val trailingCount = if (filteredCards.size == cards.size) {
                                "${cards.size}"
                            } else {
                                "${filteredCards.size} of ${cards.size}"
                            }
                            RemGroupedSection(
                                title = sectionTitle,
                                trailingHeaderText = trailingCount,
                                modifier = Modifier.testTag("deckDetail.cardsSection"),
                            ) {
                                filteredCards.forEachIndexed { index, card ->
                                    DeckCardRow(
                                        card = card,
                                        onEdit = { onEditCard(deckId, card.id) },
                                        onToggleSuspend = {
                                            scope.launch { onToggleCardSuspended(card) }
                                        },
                                        onRequestDelete = { cardPendingDelete = card },
                                    )
                                    if (index < filteredCards.lastIndex) {
                                        RemGroupedDivider(startIndent = 16.dp)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showOptionsSheet) {
        DeckOptionsSheet(
            deckId = deckId,
            allSummaries = allSummaries,
            engine = services.engine,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            onDismiss = { showOptionsSheet = false },
            onSaved = { onRefresh() },
            onDeleted = {
                onRefresh()
                onDeckDeleted()
            },
        )
    }

    if (showCustomStudySheet) {
        CustomStudySheet(
            deckName = deckName,
            onDismiss = { showCustomStudySheet = false },
            onStart = { mode, amount ->
                onStartStudy(deckId, mode, amount)
            },
        )
    }

    val deleting = cardPendingDelete
    if (deleting != null) {
        RemConfirmDialog(
            title = "Delete card?",
            message = "This permanently removes the card locally and across synced devices.",
            confirmLabel = "Delete",
            destructive = true,
            onDismiss = { cardPendingDelete = null },
            onConfirm = {
                val id = deleting.id
                cardPendingDelete = null
                scope.launch { onDeleteCard(id) }
            },
        )
    }
}

@Composable
private fun DeckAncestorBreadcrumbBar(
    ancestors: List<DeckAncestorCrumb>,
    onNavigateToAncestor: (String) -> Unit,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 4.dp)
            .testTag("deckDetail.breadcrumbs"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        ancestors.forEachIndexed { index, crumb ->
            if (index > 0) {
                Icon(
                    imageVector = Icons.Outlined.ChevronRight,
                    contentDescription = null,
                    tint = colors.muted,
                    modifier = Modifier.size(14.dp),
                )
            }
            if (crumb.deckId != null) {
                Text(
                    text = crumb.label,
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Medium),
                    color = colors.muted,
                    maxLines = 1,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable(role = Role.Button) { onNavigateToAncestor(crumb.deckId) }
                        .padding(horizontal = 6.dp, vertical = 4.dp)
                        .testTag("deckDetail.breadcrumb.${crumb.deckId}"),
                )
            } else {
                Text(
                    text = crumb.label,
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Medium),
                    color = colors.muted,
                    maxLines = 1,
                    modifier = Modifier
                        .padding(horizontal = 4.dp, vertical = 4.dp)
                        .testTag("deckDetail.breadcrumb.${crumb.path}"),
                )
            }
        }
    }
}

@Composable
private fun DeckDetailHeaderCard(
    deckName: String,
    deckColor: String?,
    deckIcon: String?,
    hasSubdecks: Boolean,
    totalCards: UInt,
    dueCount: UInt,
    newDueCount: UInt,
    masteredPercent: Int,
    onStudy: () -> Unit,
    onCustomStudy: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val fontScale = LocalDensity.current.fontScale

    RemCardSurface(
        modifier = Modifier.fillMaxWidth(),
        contentPadding = PaddingValues(14.dp),
        elevated = false,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                RemDeckBadge(
                    colorHex = deckColor,
                    icon = deckIcon,
                    size = 36.dp,
                    hasSubdecks = hasSubdecks,
                )
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        text = DeckTreeBuilder.displayPath(deckName),
                        style = MaterialTheme.typography.titleLarge,
                        color = colors.text,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = "$totalCards ${if (totalCards == 1u) "card" else "cards"} · $dueCount due ($newDueCount new) · $masteredPercent% mastered",
                        style = MaterialTheme.typography.bodySmall.tabularNums(),
                        color = colors.muted,
                    )
                }
            }

            BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
                val stackActions = maxWidth < 320.dp || fontScale >= 1.35f
                if (stackActions) {
                    Column(
                        modifier = Modifier.fillMaxWidth(),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = onStudy,
                            enabled = dueCount > 0u,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 44.dp)
                                .testTag("deckDetail.studyButton"),
                            shape = RoundedCornerShape(RemLayout.radiusMd),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.accent,
                                contentColor = colors.onAccent,
                            ),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.PlayArrow,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                            Spacer(modifier = Modifier.width(4.dp))
                            Text(if (dueCount > 0u) "Study ($dueCount)" else "Caught up")
                        }

                        OutlinedButton(
                            onClick = onCustomStudy,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 44.dp)
                                .testTag("deckDetail.customStudyButton"),
                            shape = RoundedCornerShape(RemLayout.radiusMd),
                            border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                        ) {
                            Text("Custom Study")
                        }
                    }
                } else {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Button(
                            onClick = onStudy,
                            enabled = dueCount > 0u,
                            modifier = Modifier
                                .weight(1f)
                                .heightIn(min = 44.dp)
                                .testTag("deckDetail.studyButton"),
                            shape = RoundedCornerShape(RemLayout.radiusMd),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.accent,
                                contentColor = colors.onAccent,
                            ),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.PlayArrow,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                            Spacer(modifier = Modifier.width(4.dp))
                            Text(if (dueCount > 0u) "Study ($dueCount)" else "Caught up")
                        }

                        OutlinedButton(
                            onClick = onCustomStudy,
                            modifier = Modifier
                                .heightIn(min = 44.dp)
                                .testTag("deckDetail.customStudyButton"),
                            shape = RoundedCornerShape(RemLayout.radiusMd),
                            border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                        ) {
                            Text("Custom Study")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun DeckDetailSubdeckRow(
    subdeck: NavigableSubdeck,
    onClick: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 11.dp)
            .testTag("deckDetail.subdeck.${subdeck.deck.id}"),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RemDeckBadge(
            colorHex = subdeck.deck.color,
            icon = subdeck.deck.icon,
            size = 26.dp,
            hasSubdecks = subdeck.node.children.isNotEmpty(),
        )
        Spacer(modifier = Modifier.width(10.dp))
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = subdeck.displayLabel,
                style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                color = colors.text,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = buildDeckTreeSubtitle(subdeck.node),
                style = MaterialTheme.typography.bodySmall.tabularNums(),
                color = colors.muted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Spacer(modifier = Modifier.width(8.dp))
        when {
            subdeck.node.dueCount > 0u -> {
                RemPillBadge(text = "${subdeck.node.dueCount} due", tone = RemPillTone.Accent)
            }

            subdeck.node.totalCards > 0u -> {
                RemPillBadge(text = "Done", tone = RemPillTone.Good)
            }

            else -> {
                RemPillBadge(text = "Empty", tone = RemPillTone.Neutral)
            }
        }
        Spacer(modifier = Modifier.width(4.dp))
        Icon(
            imageVector = Icons.Outlined.ChevronRight,
            contentDescription = null,
            tint = colors.faint,
            modifier = Modifier.size(18.dp),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DeckCardFilterBar(
    searchQuery: String,
    onSearchQueryChange: (String) -> Unit,
    statusFilter: CardListFilter,
    onStatusFilterChange: (CardListFilter) -> Unit,
    availableTags: List<String>,
    selectedTag: String?,
    onSelectTag: (String?) -> Unit,
) {
    val colors = RemThemeTokens.colors
    val chipColors = FilterChipDefaults.filterChipColors(
        containerColor = colors.surface,
        labelColor = colors.muted,
        selectedContainerColor = colors.accent,
        selectedLabelColor = colors.onAccent,
    )
    val chipBorder = FilterChipDefaults.filterChipBorder(
        enabled = true,
        selected = false,
        borderColor = colors.border,
        selectedBorderColor = colors.accent,
        borderWidth = RemLayout.hairline,
        selectedBorderWidth = RemLayout.hairline,
    )

    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        OutlinedTextField(
            value = searchQuery,
            onValueChange = onSearchQueryChange,
            placeholder = {
                Text(
                    text = "Filter cards in deck",
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.muted,
                )
            },
            leadingIcon = {
                Icon(
                    imageVector = Icons.Outlined.Search,
                    contentDescription = null,
                    tint = colors.muted,
                    modifier = Modifier.size(18.dp),
                )
            },
            trailingIcon = {
                if (searchQuery.isNotEmpty()) {
                    IconButton(
                        onClick = { onSearchQueryChange("") },
                        modifier = Modifier.testTag("deckDetail.searchClear"),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Close,
                            contentDescription = "Clear search",
                            tint = colors.muted,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
            },
            singleLine = true,
            shape = RoundedCornerShape(RemLayout.radiusMd),
            colors = OutlinedTextFieldDefaults.colors(
                focusedContainerColor = colors.surface,
                unfocusedContainerColor = colors.surface,
                focusedBorderColor = colors.accent,
                unfocusedBorderColor = colors.border,
                focusedTextColor = colors.text,
                unfocusedTextColor = colors.text,
            ),
            modifier = Modifier
                .fillMaxWidth()
                .testTag("deckDetail.searchField"),
        )

        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            CardListFilter.entries.forEach { candidate ->
                val selected = statusFilter == candidate
                FilterChip(
                    selected = selected,
                    onClick = { onStatusFilterChange(candidate) },
                    label = { Text(candidate.label) },
                    colors = chipColors,
                    border = FilterChipDefaults.filterChipBorder(
                        enabled = true,
                        selected = selected,
                        borderColor = colors.border,
                        selectedBorderColor = colors.accent,
                        borderWidth = RemLayout.hairline,
                        selectedBorderWidth = RemLayout.hairline,
                    ),
                    modifier = Modifier.testTag("deckDetail.filter.${candidate.name}"),
                )
            }
        }

        if (availableTags.isNotEmpty()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .testTag("deckDetail.tagFilters"),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val allSelected = selectedTag == null
                FilterChip(
                    selected = allSelected,
                    onClick = { onSelectTag(null) },
                    label = { Text("All tags") },
                    colors = chipColors,
                    border = FilterChipDefaults.filterChipBorder(
                        enabled = true,
                        selected = allSelected,
                        borderColor = colors.border,
                        selectedBorderColor = colors.accent,
                        borderWidth = RemLayout.hairline,
                        selectedBorderWidth = RemLayout.hairline,
                    ),
                    modifier = Modifier.testTag("deckDetail.tag.all"),
                )
                availableTags.forEach { tag ->
                    val isTagSelected = selectedTag != null && selectedTag.equals(tag, ignoreCase = true)
                    FilterChip(
                        selected = isTagSelected,
                        onClick = { onSelectTag(tag) },
                        label = { Text("#$tag") },
                        colors = chipColors,
                        border = if (isTagSelected) {
                            FilterChipDefaults.filterChipBorder(
                                enabled = true,
                                selected = true,
                                borderColor = colors.border,
                                selectedBorderColor = colors.accent,
                                borderWidth = RemLayout.hairline,
                                selectedBorderWidth = RemLayout.hairline,
                            )
                        } else {
                            chipBorder
                        },
                        modifier = Modifier.testTag("deckDetail.tag.$tag"),
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DeckCardRow(
    card: CardModel,
    onEdit: () -> Unit,
    onToggleSuspend: () -> Unit,
    onRequestDelete: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    var menuExpanded by remember { mutableStateOf(false) }
    val isLeech = card.tags.any { it.equals("leech", ignoreCase = true) }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onEdit)
            .padding(start = 16.dp, end = 8.dp, top = 10.dp, bottom = 10.dp)
            .testTag("deckDetail.cardRow.${card.id}"),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.Top,
        ) {
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(
                    text = previewCardSnippet(card.front),
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = if (card.suspended) colors.muted else colors.text,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (card.back.isNotBlank()) {
                    Text(
                        text = previewCardSnippet(card.back),
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.muted,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            Box {
                IconButton(
                    onClick = { menuExpanded = true },
                    modifier = Modifier
                        .size(48.dp)
                        .testTag("deckDetail.cardMenu.${card.id}"),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.MoreVert,
                        contentDescription = "Card actions",
                        tint = colors.muted,
                        modifier = Modifier.size(18.dp),
                    )
                }
                DropdownMenu(
                    expanded = menuExpanded,
                    onDismissRequest = { menuExpanded = false },
                ) {
                    DropdownMenuItem(
                        text = { Text("Edit card") },
                        leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                        onClick = {
                            menuExpanded = false
                            onEdit()
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(if (card.suspended) "Unsuspend" else "Suspend") },
                        leadingIcon = {
                            Icon(
                                imageVector = if (card.suspended) {
                                    Icons.Outlined.PlayCircleOutline
                                } else {
                                    Icons.Outlined.PauseCircleOutline
                                },
                                contentDescription = null,
                            )
                        },
                        onClick = {
                            menuExpanded = false
                            onToggleSuspend()
                        },
                    )
                    DropdownMenuItem(
                        text = { Text("Delete card", color = colors.danger) },
                        leadingIcon = {
                            Icon(
                                imageVector = Icons.Outlined.DeleteOutline,
                                contentDescription = null,
                                tint = colors.danger,
                            )
                        },
                        onClick = {
                            menuExpanded = false
                            onRequestDelete()
                        },
                    )
                }
            }
        }

        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            RemPillBadge(
                text = fsrsStateLabel(card.state),
                tone = when (card.state.toInt()) {
                    0 -> RemPillTone.Accent
                    1, 3 -> RemPillTone.Hard
                    else -> RemPillTone.Neutral
                },
            )
            if (card.suspended) {
                RemPillBadge(
                    text = "Suspended",
                    tone = RemPillTone.Hard,
                )
            }
            if (isLeech) {
                RemPillBadge(
                    text = "Leech",
                    tone = RemPillTone.Again,
                )
            }
            card.tags
                .filterNot { it.equals("leech", ignoreCase = true) }
                .take(4)
                .forEach { tag ->
                    RemPillBadge(
                        text = "#$tag",
                        tone = RemPillTone.Neutral,
                    )
                }
        }
    }
}

internal fun fsrsStateLabel(state: UByte): String = when (state.toInt()) {
    0 -> "New"
    1 -> "Learning"
    2 -> "Review"
    3 -> "Relearning"
    else -> "Card"
}

private val OCCLUSION_BLOCK_REGEX = Regex("""```rem-occlusion[\s\S]*?```""")
private val CLOZE_PREVIEW_REGEX = Regex("""\{\{c\d+::([^:}]+)(?:::[^}]*)?\}\}""")

internal fun previewCardSnippet(raw: String): String {
    if (OCCLUSION_BLOCK_REGEX.containsMatchIn(raw)) {
        val stripped = OCCLUSION_BLOCK_REGEX.replace(raw, "[Image Occlusion]").trim()
        return stripped.replace(Regex("\\s+"), " ")
    }
    val cleaned = CLOZE_PREVIEW_REGEX.replace(raw) { match ->
        "[${match.groupValues[1]}]"
    }
    return cleaned.trim().replace(Regex("\\s+"), " ")
}
