package com.shettyh.rem.features.search

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FilterList
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.CardContentRenderer
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.ffi.CardSearchHitModel
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.components.RemSectionHeader
import com.shettyh.rem.ui.theme.RemColors
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens

/**
 * Global Search tab surfacing matching decks above FTS5 matching cards, with deck &
 * client-side tag filter chips, inline match highlighting (`searchHighlightText` over
 * `accentTint`), card state badges, and card preview/edit actions.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SearchScreen(
    onOpenDeck: (String) -> Unit,
    onEditCard: (String) -> Unit,
    onOpenSettings: (() -> Unit)? = null,
    onCreateDeck: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    viewModel: SearchViewModel? = null,
    cardRenderer: CardContentRenderer? = null,
) {
    val services = LocalRemAppServices.current
    val resolvedRenderer = cardRenderer ?: services.cardRenderer
    val resolvedViewModel = viewModel ?: viewModel(
        factory = SearchViewModel.factory(
            engine = services.engine,
            syncCoordinator = services.syncCoordinator,
        ),
    )

    val uiState by resolvedViewModel.uiState.collectAsState()
    val colors = RemThemeTokens.colors
    val cardTextSize = RemThemeTokens.cardTextSize

    var showDeckFilterSheet by remember { mutableStateOf(false) }
    var previewHit by remember { mutableStateOf<CardSearchHitModel?>(null) }

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("search.screen"),
        containerColor = colors.bg,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.bg,
                    titleContentColor = colors.text,
                ),
                title = { Text("Search", style = MaterialTheme.typography.headlineSmall) },
                actions = {
                    if (onOpenSettings != null) {
                        IconButton(
                            onClick = onOpenSettings,
                            modifier = Modifier.testTag("search.settingsButton"),
                        ) {
                            Icon(Icons.Outlined.Settings, contentDescription = "Settings")
                        }
                    }
                },
            )
        },
    ) { innerPadding ->
        RemReadableContainer(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                // Search bar
                OutlinedTextField(
                    value = uiState.query,
                    onValueChange = resolvedViewModel::onQueryChanged,
                    placeholder = { Text("Search decks, cards, tags…") },
                    singleLine = true,
                    leadingIcon = {
                        Icon(
                            imageVector = Icons.Outlined.Search,
                            contentDescription = null,
                            tint = colors.muted,
                        )
                    },
                    trailingIcon = {
                        if (uiState.query.isNotEmpty()) {
                            IconButton(
                                onClick = resolvedViewModel::clearQuery,
                                modifier = Modifier.testTag("search.clearButton"),
                            ) {
                                Icon(Icons.Outlined.Close, contentDescription = "Clear search")
                            }
                        }
                    },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(
                        onSearch = { resolvedViewModel.submitImmediateSearch() },
                    ),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                        .testTag("search.input"),
                )

                // Deck & client-side Tag filter chips row
                if (uiState.allDecks.isNotEmpty() || uiState.availableTags.isNotEmpty()) {
                    LazyRow(
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.testTag("search.filterRow"),
                    ) {
                        if (uiState.allDecks.isNotEmpty()) {
                            item(key = "filter_deck") {
                                val selectedDeck = uiState.selectedDeck
                                FilterChip(
                                    selected = selectedDeck != null,
                                    onClick = { showDeckFilterSheet = true },
                                    leadingIcon = {
                                        Icon(
                                            imageVector = Icons.Outlined.FilterList,
                                            contentDescription = null,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    },
                                    label = {
                                        Text(
                                            text = selectedDeck?.let { SearchSupport.formatDeckPath(it.name) }
                                                ?: "All decks",
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    },
                                    trailingIcon = if (selectedDeck != null) {
                                        {
                                            IconButton(
                                                onClick = { resolvedViewModel.onSelectDeckFilter(null) },
                                                modifier = Modifier
                                                    .size(18.dp)
                                                    .testTag("search.clearDeckFilter"),
                                            ) {
                                                Icon(
                                                    Icons.Outlined.Close,
                                                    contentDescription = "Clear deck filter",
                                                    modifier = Modifier.size(14.dp),
                                                )
                                            }
                                        }
                                    } else {
                                        null
                                    },
                                    modifier = Modifier.testTag("search.deckFilterChip"),
                                )
                            }
                        }

                        items(
                            items = uiState.availableTags,
                            key = { "tag_$it" },
                        ) { tag ->
                            val isSelected = tag.equals(uiState.selectedTag, ignoreCase = true)
                            FilterChip(
                                selected = isSelected,
                                onClick = { resolvedViewModel.onSelectTagFilter(tag) },
                                label = { Text("#$tag") },
                                modifier = Modifier.testTag("search.tagChip.$tag"),
                            )
                        }
                    }
                }

                // Body content
                SearchResultsBody(
                    uiState = uiState,
                    colors = colors,
                    onOpenDeck = onOpenDeck,
                    onTapCard = { hit -> previewHit = hit },
                    onCreateDeck = onCreateDeck,
                    onRetry = resolvedViewModel::retrySearch,
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }

    if (showDeckFilterSheet) {
        DeckFilterBottomSheet(
            decks = uiState.allDecks,
            selectedDeckId = uiState.selectedDeckId,
            onSelectDeck = { deckId ->
                resolvedViewModel.onSelectDeckFilter(deckId)
                showDeckFilterSheet = false
            },
            onDismiss = { showDeckFilterSheet = false },
        )
    }

    val activePreview = previewHit
    if (activePreview != null) {
        SearchCardPreviewSheet(
            hit = activePreview,
            cardRenderer = resolvedRenderer,
            textScale = cardTextSize.textScale,
            onEditCard = {
                previewHit = null
                onEditCard(activePreview.card.id)
            },
            onOpenDeck = {
                previewHit = null
                onOpenDeck(activePreview.card.deckId)
            },
            onDismiss = { previewHit = null },
        )
    }
}

@Composable
private fun SearchResultsBody(
    uiState: SearchUiState,
    colors: RemColors,
    onOpenDeck: (String) -> Unit,
    onTapCard: (CardSearchHitModel) -> Unit,
    onCreateDeck: (() -> Unit)?,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val query = uiState.trimmedQuery
    val displayedDecks = uiState.displayedDecks
    val filteredCards = uiState.filteredCardHits

    when {
        query.isEmpty() && uiState.allDecks.isEmpty() -> {
            RemEmptyState(
                icon = Icons.Outlined.Search,
                title = "Search your collection",
                subtitle = "Create a deck or capture cards to search across fronts, backs, tags, and rationale.",
                primaryActionLabel = if (onCreateDeck != null) "Create new deck" else null,
                onPrimaryAction = onCreateDeck,
                modifier = modifier.testTag("search.emptyCollection"),
            )
        }

        query.isEmpty() -> {
            LazyColumn(
                modifier = modifier
                    .fillMaxSize()
                    .testTag("search.suggestedDecksList"),
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                item(key = "suggested_header") {
                    RemSectionHeader(title = "Decks")
                }
                items(
                    items = uiState.suggestedDecks,
                    key = { "suggested_${it.id}" },
                ) { deck ->
                    DeckSearchRow(
                        deck = deck,
                        highlightTerms = emptyList(),
                        colors = colors,
                        onClick = { onOpenDeck(deck.id) },
                    )
                }
            }
        }

        uiState.errorMessage != null && displayedDecks.isEmpty() && filteredCards.isEmpty() -> {
            RemEmptyState(
                icon = Icons.Outlined.Search,
                title = "Search unavailable",
                subtitle = uiState.errorMessage,
                primaryActionLabel = "Retry",
                onPrimaryAction = onRetry,
                modifier = modifier,
            )
        }

        uiState.isSearching && displayedDecks.isEmpty() && filteredCards.isEmpty() -> {
            Box(
                modifier = modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator(color = colors.accent)
            }
        }

        !uiState.isSearching && uiState.hasSearched && displayedDecks.isEmpty() && filteredCards.isEmpty() -> {
            RemEmptyState(
                icon = Icons.Outlined.Search,
                title = "No results for \"$query\"",
                subtitle = if (uiState.selectedDeck != null || uiState.selectedTag != null) {
                    "Try clearing active deck or tag filters."
                } else {
                    "Try searching for another word, tag, or deck name."
                },
                modifier = modifier.testTag("search.emptyState"),
            )
        }

        else -> {
            val deckTerms = remember(query) { SearchSupport.deckHighlightTerms(query) }
            LazyColumn(
                modifier = modifier
                    .fillMaxSize()
                    .testTag("search.resultsList"),
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                // Matching Decks ALWAYS surfaced ABOVE matching Cards
                if (displayedDecks.isNotEmpty()) {
                    item(key = "decks_header") {
                        RemSectionHeader(
                            title = "Decks (${displayedDecks.size})",
                            modifier = Modifier.testTag("search.decksHeader"),
                        )
                    }
                    items(
                        items = displayedDecks,
                        key = { "deck_${it.id}" },
                    ) { deck ->
                        DeckSearchRow(
                            deck = deck,
                            highlightTerms = deckTerms,
                            colors = colors,
                            onClick = { onOpenDeck(deck.id) },
                        )
                    }
                }

                // Matching Cards section
                if (filteredCards.isNotEmpty() || uiState.isSearching) {
                    item(key = "cards_header") {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(top = if (displayedDecks.isNotEmpty()) 8.dp else 0.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RemSectionHeader(
                                title = "Cards (${filteredCards.size})",
                                modifier = Modifier.testTag("search.cardsHeader"),
                            )
                            if (uiState.isSearching) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(16.dp),
                                    strokeWidth = 2.dp,
                                    color = colors.accent,
                                )
                            }
                        }
                    }
                    items(
                        items = filteredCards,
                        key = { "card_${it.card.id}" },
                    ) { hit ->
                        val meta = remember(hit, query) { SearchSupport.buildRowMeta(hit, query) }
                        CardSearchRow(
                            hit = hit,
                            meta = meta,
                            selectedTag = uiState.selectedTag,
                            colors = colors,
                            onClick = { onTapCard(hit) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun DeckSearchRow(
    deck: DeckSummaryModel,
    highlightTerms: List<String>,
    colors: RemColors,
    onClick: () -> Unit,
) {
    val displayName = SearchSupport.formatDeckPath(deck.name)
    val highlightedName = remember(displayName, highlightTerms, colors) {
        SearchSupport.buildHighlightedText(
            text = displayName,
            terms = highlightTerms,
            highlightTextColor = colors.searchHighlightText,
            highlightBgColor = colors.accentTint,
        )
    }

    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surface,
        border = BorderStroke(1.dp, colors.border),
        modifier = Modifier
            .fillMaxWidth()
            .testTag("search.deckRow.${deck.id}"),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RemDeckBadge(
                colorHex = deck.color,
                icon = deck.icon,
                size = 34.dp,
            )
            Spacer(modifier = Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = highlightedName,
                    style = MaterialTheme.typography.titleSmall,
                    color = colors.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "${deck.totalCards} cards · ${deck.dueCount} due",
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                )
            }
        }
    }
}

@Composable
private fun CardSearchRow(
    hit: CardSearchHitModel,
    meta: CardSearchRowMeta,
    selectedTag: String?,
    colors: RemColors,
    onClick: () -> Unit,
) {
    val highlightedFront = remember(meta.frontPreview, meta.highlightTerms, colors) {
        SearchSupport.buildHighlightedText(
            text = meta.frontPreview,
            terms = meta.highlightTerms,
            highlightTextColor = colors.searchHighlightText,
            highlightBgColor = colors.accentTint,
        )
    }
    val highlightedBack = remember(meta.backPreview, meta.highlightTerms, colors) {
        meta.backPreview?.let {
            SearchSupport.buildHighlightedText(
                text = it,
                terms = meta.highlightTerms,
                highlightTextColor = colors.searchHighlightText,
                highlightBgColor = colors.accentTint,
            )
        }
    }
    val highlightedRationale = remember(meta.rationalePreview, meta.highlightTerms, colors) {
        meta.rationalePreview?.let {
            SearchSupport.buildHighlightedText(
                text = it,
                terms = meta.highlightTerms,
                highlightTextColor = colors.searchHighlightText,
                highlightBgColor = colors.accentTint,
            )
        }
    }

    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surface,
        border = BorderStroke(1.dp, colors.border),
        modifier = Modifier
            .fillMaxWidth()
            .testTag("search.cardRow.${hit.card.id}"),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            // Header row: Deck badge/path + state badge
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                RemDeckBadge(
                    colorHex = hit.deckColor,
                    icon = hit.deckIcon,
                    size = 20.dp,
                )
                Text(
                    text = meta.displayDeckName,
                    style = MaterialTheme.typography.labelMedium,
                    color = colors.muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                CardStateBadgePill(
                    badge = meta.stateBadge,
                    colors = colors,
                )
            }

            // Front row: optional Cloze/IO pill + highlighted front snippet
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                val clozeBadge = meta.clozeBadge
                if (clozeBadge != null) {
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = if (meta.clozeBadgeEmphasized) colors.accentTint else colors.bgInset,
                    ) {
                        Text(
                            text = clozeBadge,
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.Bold,
                            ),
                            color = if (meta.clozeBadgeEmphasized) colors.accent else colors.muted,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }
                Text(
                    text = highlightedFront,
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = if (hit.card.suspended) colors.muted else colors.text,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            if (highlightedBack != null) {
                Text(
                    text = highlightedBack,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            if (highlightedRationale != null) {
                Text(
                    text = highlightedRationale,
                    style = MaterialTheme.typography.bodySmall.copy(fontStyle = FontStyle.Italic),
                    color = colors.muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            if (meta.visibleTags.isNotEmpty()) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (tag in meta.visibleTags) {
                        val emphasized = tag in meta.matchingTags ||
                            tag.equals(selectedTag, ignoreCase = true)
                        Text(
                            text = "#$tag",
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontWeight = if (emphasized) FontWeight.SemiBold else FontWeight.Normal,
                            ),
                            color = if (emphasized) colors.accent else colors.faint,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun CardStateBadgePill(
    badge: CardStateBadge,
    colors: RemColors,
) {
    val (bgColor, fgColor) = when (badge) {
        CardStateBadge.New -> colors.accentTint to colors.accent
        CardStateBadge.Learning -> colors.hardBg to colors.hard
        CardStateBadge.Review -> colors.goodBg to colors.good
        CardStateBadge.Relearning -> colors.againBg to colors.again
        CardStateBadge.Suspended -> colors.bgInset to colors.muted
    }
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = bgColor,
        modifier = Modifier.testTag("search.cardStateBadge.${badge.name.lowercase()}"),
    ) {
        Text(
            text = badge.label,
            style = MaterialTheme.typography.labelSmall,
            color = fgColor,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DeckFilterBottomSheet(
    decks: List<DeckSummaryModel>,
    selectedDeckId: String?,
    onSelectDeck: (String?) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = colors.surface,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = "Filter by Deck",
                style = MaterialTheme.typography.titleMedium,
            )
            Surface(
                onClick = { onSelectDeck(null) },
                shape = RoundedCornerShape(RemLayout.radiusMd),
                color = if (selectedDeckId == null) colors.accentTint else colors.bg,
                border = BorderStroke(1.dp, if (selectedDeckId == null) colors.accent else colors.border),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("search.deckFilterOption.all"),
            ) {
                Text(
                    text = "All decks",
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.text,
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                )
            }
            for (deck in decks) {
                val selected = deck.id == selectedDeckId
                Surface(
                    onClick = { onSelectDeck(deck.id) },
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    color = if (selected) colors.accentTint else colors.bg,
                    border = BorderStroke(1.dp, if (selected) colors.accent else colors.border),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("search.deckFilterOption.${deck.id}"),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RemDeckBadge(colorHex = deck.color, icon = deck.icon, size = 26.dp)
                        Spacer(modifier = Modifier.width(10.dp))
                        Text(
                            text = SearchSupport.formatDeckPath(deck.name),
                            style = MaterialTheme.typography.bodyMedium,
                            color = colors.text,
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SearchCardPreviewSheet(
    hit: CardSearchHitModel,
    cardRenderer: CardContentRenderer,
    textScale: Float,
    onEditCard: () -> Unit,
    onOpenDeck: () -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = colors.surface,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp)
                .padding(bottom = 26.dp)
                .testTag("search.cardPreviewSheet"),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    RemDeckBadge(colorHex = hit.deckColor, icon = hit.deckIcon, size = 24.dp)
                    Text(
                        text = SearchSupport.formatDeckPath(hit.deckName),
                        style = MaterialTheme.typography.labelLarge,
                        color = colors.muted,
                    )
                }
                CardStateBadgePill(
                    badge = CardStateBadge.fromCard(hit.card),
                    colors = colors,
                )
            }

            Surface(
                shape = RoundedCornerShape(RemLayout.radiusMd),
                color = colors.bg,
                border = BorderStroke(1.dp, colors.border),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    cardRenderer.Render(
                        markdown = hit.card.front,
                        isRevealed = true,
                        clozeIndex = hit.card.clozeIndex?.toInt(),
                        textScale = textScale,
                        modifier = Modifier.fillMaxWidth(),
                        onOpenImageLightbox = { _, _, _ -> },
                    )
                    if (hit.card.back.isNotBlank()) {
                        HorizontalDivider(color = colors.border)
                        cardRenderer.Render(
                            markdown = hit.card.back,
                            isRevealed = true,
                            clozeIndex = hit.card.clozeIndex?.toInt(),
                            textScale = textScale,
                            modifier = Modifier.fillMaxWidth(),
                            onOpenImageLightbox = { _, _, _ -> },
                        )
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedButton(
                    onClick = onOpenDeck,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("search.previewOpenDeckButton"),
                ) {
                    Icon(Icons.Outlined.FolderOpen, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Open Deck")
                }
                Button(
                    onClick = onEditCard,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("search.previewEditCardButton"),
                ) {
                    Icon(Icons.Outlined.Edit, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Edit Card")
                }
            }
        }
    }
}
