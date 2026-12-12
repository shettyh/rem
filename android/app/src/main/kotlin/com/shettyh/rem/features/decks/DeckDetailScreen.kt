package com.shettyh.rem.features.decks

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PauseCircleOutline
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.PlayCircleOutline
import androidx.compose.material.icons.outlined.Style
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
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
import androidx.compose.ui.platform.testTag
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
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.components.RemSectionHeader
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

private enum class CardListFilter(val label: String) {
    All("All"),
    Active("Active"),
    Suspended("Suspended"),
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

    val deckName = deck?.name ?: summary?.name ?: "Deck"
    val deckColor = deck?.color ?: summary?.color
    val deckIcon = deck?.icon ?: summary?.icon
    val dueCount = node?.dueCount ?: summary?.dueCount ?: 0u
    val newDueCount = node?.newDueCount ?: summary?.newDueCount ?: 0u
    val totalCards = node?.totalCards ?: summary?.totalCards ?: cards.size.toUInt()
    val masteredPercent = ((summary?.masteredRatio ?: 0.0) * 100.0).roundToInt().coerceIn(0, 100)
    val subdecks = remember(node) { node?.let(DeckTreeBuilder::navigableChildren) ?: emptyList() }

    val filteredCards = remember(cards, filter) {
        when (filter) {
            CardListFilter.All -> cards
            CardListFilter.Active -> cards.filterNot { it.suspended }
            CardListFilter.Suspended -> cards.filter { it.suspended }
        }
    }

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("deckDetail.root"),
        containerColor = colors.bg,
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
                            tint = colors.accent,
                        )
                    }
                    IconButton(
                        onClick = { showOptionsSheet = true },
                        modifier = Modifier.testTag("deckDetail.optionsButton"),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Tune,
                            contentDescription = "Deck options",
                            tint = colors.muted,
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
                            )
                        }
                        DropdownMenu(
                            expanded = showOverflowMenu,
                            onDismissRequest = { showOverflowMenu = false },
                        ) {
                            DropdownMenuItem(
                                text = { Text("Custom Study") },
                                onClick = {
                                    showOverflowMenu = false
                                    showCustomStudySheet = true
                                },
                            )
                            DropdownMenuItem(
                                text = { Text("Deck Options") },
                                onClick = {
                                    showOverflowMenu = false
                                    showOptionsSheet = true
                                },
                            )
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.bg,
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
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    // Header card
                    item(key = "header") {
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(RemLayout.radiusLg),
                            color = colors.surface,
                            border = BorderStroke(1.dp, colors.border),
                        ) {
                            Column(
                                modifier = Modifier.padding(18.dp),
                                verticalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                                ) {
                                    RemDeckBadge(
                                        colorHex = deckColor,
                                        icon = deckIcon,
                                        size = 44.dp,
                                    )
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = DeckTreeBuilder.displayPath(deckName),
                                            style = MaterialTheme.typography.titleLarge,
                                            color = colors.text,
                                        )
                                        Text(
                                            text = "$totalCards ${if (totalCards == 1u) "card" else "cards"} · $dueCount due ($newDueCount new) · $masteredPercent% mastered",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = colors.muted,
                                        )
                                    }
                                }

                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Button(
                                        onClick = { onStartStudy(deckId, null, null) },
                                        enabled = dueCount > 0u,
                                        modifier = Modifier
                                            .weight(1f)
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
                                        onClick = { showCustomStudySheet = true },
                                        modifier = Modifier.testTag("deckDetail.customStudyButton"),
                                        shape = RoundedCornerShape(RemLayout.radiusMd),
                                    ) {
                                        Text("Custom Study")
                                    }
                                }
                            }
                        }
                    }

                    // Subdecks section
                    if (subdecks.isNotEmpty()) {
                        item(key = "subdecks_header") {
                            RemSectionHeader("Subdecks (${subdecks.size})")
                        }
                        items(
                            items = subdecks,
                            key = { "sub_${it.id}" },
                        ) { sub ->
                            Surface(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(RemLayout.radiusMd))
                                    .clickable { onOpenSubdeck(sub.deck.id) }
                                    .testTag("deckDetail.subdeck.${sub.deck.id}"),
                                shape = RoundedCornerShape(RemLayout.radiusMd),
                                color = colors.surface,
                                border = BorderStroke(1.dp, colors.border),
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    RemDeckBadge(
                                        colorHex = sub.deck.color,
                                        icon = sub.deck.icon,
                                        size = 32.dp,
                                    )
                                    Spacer(modifier = Modifier.width(10.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = sub.displayLabel,
                                            style = MaterialTheme.typography.titleSmall,
                                            color = colors.text,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            text = "${sub.node.totalCards} cards · ${sub.node.dueCount} due",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = colors.muted,
                                        )
                                    }
                                    Icon(
                                        imageVector = Icons.Outlined.ChevronRight,
                                        contentDescription = null,
                                        tint = colors.faint,
                                    )
                                }
                            }
                        }
                    }

                    // Cards section + filter chips
                    item(key = "cards_header") {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            RemSectionHeader("Cards (${cards.size})")
                            if (cards.isNotEmpty()) {
                                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    CardListFilter.entries.forEach { candidate ->
                                        FilterChip(
                                            selected = filter == candidate,
                                            onClick = { filter = candidate },
                                            label = { Text(candidate.label) },
                                            modifier = Modifier.testTag("deckDetail.filter.${candidate.name}"),
                                        )
                                    }
                                }
                            }
                        }
                    }

                    if (filteredCards.isEmpty()) {
                        item(key = "empty_cards") {
                            RemEmptyState(
                                icon = Icons.Outlined.Style,
                                title = if (cards.isEmpty()) "No cards in this deck" else "No matching cards",
                                subtitle = if (cards.isEmpty()) {
                                    "Add your first flashcard, cloze deletion, or image occlusion card."
                                } else {
                                    "Try another filter to see cards in this deck."
                                },
                                primaryActionLabel = if (cards.isEmpty()) "Add Card" else null,
                                onPrimaryAction = if (cards.isEmpty()) {
                                    { onAddCard(deckId) }
                                } else {
                                    null
                                },
                            )
                        }
                    } else {
                        items(
                            items = filteredCards,
                            key = { it.id },
                        ) { card ->
                            DeckCardRow(
                                card = card,
                                onEdit = { onEditCard(deckId, card.id) },
                                onToggleSuspend = {
                                    scope.launch { onToggleCardSuspended(card) }
                                },
                                onRequestDelete = { cardPendingDelete = card },
                            )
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

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(RemLayout.radiusMd))
            .clickable(onClick = onEdit)
            .testTag("deckDetail.cardRow.${card.id}"),
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surface,
        border = BorderStroke(1.dp, colors.border),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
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
                        style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Medium),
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
                            .size(32.dp)
                            .testTag("deckDetail.cardMenu.${card.id}"),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.MoreVert,
                            contentDescription = "Card actions",
                            tint = colors.muted,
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
                CardMetaBadge(
                    label = fsrsStateLabel(card.state),
                    containerColor = colors.surfaceInset,
                    contentColor = colors.muted,
                )
                if (card.suspended) {
                    CardMetaBadge(
                        label = "Suspended",
                        containerColor = colors.hardBg,
                        contentColor = colors.hard,
                    )
                }
                if (isLeech) {
                    CardMetaBadge(
                        label = "Leech",
                        containerColor = colors.againBg,
                        contentColor = colors.again,
                    )
                }
                card.tags
                    .filterNot { it.equals("leech", ignoreCase = true) }
                    .take(4)
                    .forEach { tag ->
                        CardMetaBadge(
                            label = "#$tag",
                            containerColor = colors.accentTint,
                            contentColor = colors.accent,
                        )
                    }
            }
        }
    }
}

@Composable
private fun CardMetaBadge(
    label: String,
    containerColor: androidx.compose.ui.graphics.Color,
    contentColor: androidx.compose.ui.graphics.Color,
) {
    Surface(
        shape = RoundedCornerShape(6.dp),
        color = containerColor,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = contentColor,
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp),
        )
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
