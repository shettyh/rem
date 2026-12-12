package com.shettyh.rem.features.search

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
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
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.ChevronRight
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
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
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
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.CardSearchHitModel
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ui.components.RemCardSurface
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemGroupedDivider
import com.shettyh.rem.ui.components.RemGroupedSection
import com.shettyh.rem.ui.components.RemPillBadge
import com.shettyh.rem.ui.components.RemPillTone
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.components.RemSectionHeader
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
import com.shettyh.rem.ui.theme.RemColors
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums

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
    val showRailNavigation = LocalShowRailNavigation.current

    var showDeckFilterSheet by remember { mutableStateOf(false) }
    var previewHit by remember { mutableStateOf<CardSearchHitModel?>(null) }

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("search.screen"),
        containerColor = colors.groupedBg,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.groupedBg,
                    scrolledContainerColor = colors.chrome,
                    titleContentColor = colors.text,
                ),
                title = {
                    Text(
                        text = "Search",
                        style = MaterialTheme.typography.headlineSmall,
                        color = colors.text,
                    )
                },
                actions = {
                    if (onOpenSettings != null && !showRailNavigation) {
                        IconButton(
                            onClick = onOpenSettings,
                            modifier = Modifier.testTag("search.settingsButton"),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Settings,
                                contentDescription = "Settings",
                                tint = colors.text,
                            )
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
                    placeholder = { Text("Search decks, cards, tags…", color = colors.muted) },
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
                                Icon(
                                    imageVector = Icons.Outlined.Close,
                                    contentDescription = "Clear search",
                                    tint = colors.muted,
                                )
                            }
                        }
                    },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(
                        onSearch = { resolvedViewModel.submitImmediateSearch() },
                    ),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedContainerColor = colors.surface,
                        unfocusedContainerColor = colors.surface,
                        focusedBorderColor = colors.accent,
                        unfocusedBorderColor = colors.border,
                        focusedTextColor = colors.text,
                        unfocusedTextColor = colors.text,
                        cursorColor = colors.accent,
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                        .testTag("search.input"),
                )

                // Deck & client-side Tag filter chips row
                if (uiState.allDecks.isNotEmpty() || uiState.availableTags.isNotEmpty()) {
                    val accentText = if (colors.isDark) colors.easy else colors.accent
                    val chipColors = FilterChipDefaults.filterChipColors(
                        containerColor = colors.surface,
                        labelColor = colors.text,
                        iconColor = colors.muted,
                        selectedContainerColor = colors.accentTint,
                        selectedLabelColor = accentText,
                        selectedLeadingIconColor = accentText,
                        selectedTrailingIconColor = accentText,
                    )

                    LazyRow(
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.testTag("search.filterRow"),
                    ) {
                        if (uiState.allDecks.isNotEmpty()) {
                            item(key = "filter_deck") {
                                val selectedDeck = uiState.selectedDeck
                                val isDeckSelected = selectedDeck != null
                                FilterChip(
                                    selected = isDeckSelected,
                                    onClick = { showDeckFilterSheet = true },
                                    colors = chipColors,
                                    border = FilterChipDefaults.filterChipBorder(
                                        enabled = true,
                                        selected = isDeckSelected,
                                        borderColor = colors.border,
                                        selectedBorderColor = colors.accent.copy(alpha = 0.45f),
                                        borderWidth = RemLayout.hairline,
                                        selectedBorderWidth = RemLayout.hairline,
                                    ),
                                    leadingIcon = {
                                        Icon(
                                            imageVector = Icons.Outlined.FilterList,
                                            contentDescription = null,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    },
                                    label = {
                                        Text(
                                            text = selectedDeck?.let { DeckTreeBuilder.displayPath(it.name) }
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
                                colors = chipColors,
                                border = FilterChipDefaults.filterChipBorder(
                                    enabled = true,
                                    selected = isSelected,
                                    borderColor = colors.border,
                                    selectedBorderColor = colors.accent.copy(alpha = 0.45f),
                                    borderWidth = RemLayout.hairline,
                                    selectedBorderWidth = RemLayout.hairline,
                                ),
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
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                item(key = "suggested_decks_section") {
                    val deckWord = if (uiState.suggestedDecks.size == 1) "deck" else "decks"
                    RemGroupedSection(
                        title = "Jump to Deck",
                        trailingHeaderText = "${uiState.suggestedDecks.size} $deckWord",
                    ) {
                        uiState.suggestedDecks.forEachIndexed { index, deck ->
                            DeckSearchRow(
                                deck = deck,
                                highlightTerms = emptyList(),
                                colors = colors,
                                onClick = { onOpenDeck(deck.id) },
                            )
                            if (index < uiState.suggestedDecks.lastIndex) {
                                RemGroupedDivider(startIndent = 52.dp)
                            }
                        }
                    }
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
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                // Matching Decks ALWAYS surfaced ABOVE matching Cards inside a grouped section
                if (displayedDecks.isNotEmpty()) {
                    item(key = "decks_section") {
                        Column {
                            val deckWord = if (displayedDecks.size == 1) "deck" else "decks"
                            RemSectionHeader(
                                title = "Decks",
                                trailingText = "${displayedDecks.size} $deckWord",
                                uppercase = false,
                                modifier = Modifier.testTag("search.decksHeader"),
                            )
                            RemGroupedSection {
                                displayedDecks.forEachIndexed { index, deck ->
                                    DeckSearchRow(
                                        deck = deck,
                                        highlightTerms = deckTerms,
                                        colors = colors,
                                        onClick = { onOpenDeck(deck.id) },
                                    )
                                    if (index < displayedDecks.lastIndex) {
                                        RemGroupedDivider(startIndent = 52.dp)
                                    }
                                }
                            }
                        }
                    }
                }

                // Matching Cards section inside a grouped section
                if (filteredCards.isNotEmpty() || uiState.isSearching) {
                    item(key = "cards_section") {
                        Column {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                val cardWord = if (filteredCards.size == 1) "card" else "cards"
                                RemSectionHeader(
                                    title = "Cards",
                                    trailingText = "${filteredCards.size} $cardWord",
                                    uppercase = false,
                                    modifier = Modifier
                                        .weight(1f)
                                        .testTag("search.cardsHeader"),
                                )
                                if (uiState.isSearching) {
                                    CircularProgressIndicator(
                                        modifier = Modifier
                                            .padding(end = 4.dp)
                                            .size(16.dp),
                                        strokeWidth = 2.dp,
                                        color = colors.accent,
                                    )
                                }
                            }
                            if (filteredCards.isNotEmpty()) {
                                RemGroupedSection {
                                    filteredCards.forEachIndexed { index, hit ->
                                        val meta = remember(hit, query) { SearchSupport.buildRowMeta(hit, query) }
                                        CardSearchRow(
                                            hit = hit,
                                            meta = meta,
                                            selectedTag = uiState.selectedTag,
                                            colors = colors,
                                            onClick = { onTapCard(hit) },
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
    }
}

@Composable
private fun DeckSearchRow(
    deck: DeckSummaryModel,
    highlightTerms: List<String>,
    colors: RemColors,
    onClick: () -> Unit,
) {
    val displayName = DeckTreeBuilder.displayPath(deck.name)
    val highlightedName = remember(displayName, highlightTerms, colors) {
        SearchSupport.buildHighlightedText(
            text = displayName,
            terms = highlightTerms,
            highlightTextColor = colors.searchHighlightText,
            highlightBgColor = colors.accentTint,
        )
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 12.dp)
            .testTag("search.deckRow.${deck.id}"),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RemDeckBadge(
            colorHex = deck.color,
            icon = deck.icon,
            size = 28.dp,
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
            val cardWord = if (deck.totalCards == 1u) "card" else "cards"
            Text(
                text = "${deck.totalCards} $cardWord",
                style = MaterialTheme.typography.bodySmall.tabularNums(),
                color = colors.muted,
            )
        }
        if (deck.dueCount > 0u) {
            Spacer(modifier = Modifier.width(8.dp))
            RemPillBadge(
                text = "${deck.dueCount} due",
                tone = RemPillTone.Accent,
            )
        }
        Spacer(modifier = Modifier.width(6.dp))
        Icon(
            imageVector = Icons.Outlined.ChevronRight,
            contentDescription = null,
            tint = colors.faint,
            modifier = Modifier.size(16.dp),
        )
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
    val accentText = if (colors.isDark) colors.easy else colors.accent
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

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 12.dp)
            .testTag("search.cardRow.${hit.card.id}"),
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
                        color = if (meta.clozeBadgeEmphasized) accentText else colors.muted,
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
                        color = if (emphasized) accentText else colors.faint,
                    )
                }
            }
        }
    }
}

@Composable
private fun CardStateBadgePill(
    badge: CardStateBadge,
) {
    val tone = when (badge) {
        CardStateBadge.New -> RemPillTone.Accent
        CardStateBadge.Learning -> RemPillTone.Hard
        CardStateBadge.Review -> RemPillTone.Good
        CardStateBadge.Relearning -> RemPillTone.Again
        CardStateBadge.Suspended -> RemPillTone.Neutral
    }
    RemPillBadge(
        text = badge.label,
        tone = tone,
        modifier = Modifier.testTag("search.cardStateBadge.${badge.name.lowercase()}"),
    )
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
        containerColor = colors.groupedBg,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = "Filter by Deck",
                style = MaterialTheme.typography.titleMedium,
                color = colors.text,
            )
            RemGroupedSection {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onSelectDeck(null) }
                        .padding(horizontal = 14.dp, vertical = 12.dp)
                        .testTag("search.deckFilterOption.all"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "All decks",
                        style = MaterialTheme.typography.bodyMedium.copy(
                            fontWeight = if (selectedDeckId == null) FontWeight.SemiBold else FontWeight.Normal,
                        ),
                        color = colors.text,
                    )
                    if (selectedDeckId == null) {
                        Icon(
                            imageVector = Icons.Outlined.Check,
                            contentDescription = "Selected",
                            tint = colors.accent,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
                for (deck in decks) {
                    val selected = deck.id == selectedDeckId
                    RemGroupedDivider(startIndent = 14.dp)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onSelectDeck(deck.id) }
                            .padding(horizontal = 14.dp, vertical = 12.dp)
                            .testTag("search.deckFilterOption.${deck.id}"),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RemDeckBadge(colorHex = deck.color, icon = deck.icon, size = 24.dp)
                        Spacer(modifier = Modifier.width(10.dp))
                        Text(
                            text = DeckTreeBuilder.displayPath(deck.name),
                            style = MaterialTheme.typography.bodyMedium.copy(
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                            ),
                            color = colors.text,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        if (selected) {
                            Spacer(modifier = Modifier.width(8.dp))
                            Icon(
                                imageVector = Icons.Outlined.Check,
                                contentDescription = "Selected",
                                tint = colors.accent,
                                modifier = Modifier.size(18.dp),
                            )
                        }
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
        containerColor = colors.groupedBg,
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
                    modifier = Modifier.weight(1f),
                ) {
                    RemDeckBadge(colorHex = hit.deckColor, icon = hit.deckIcon, size = 24.dp)
                    Text(
                        text = DeckTreeBuilder.displayPath(hit.deckName),
                        style = MaterialTheme.typography.labelLarge,
                        color = colors.muted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                CardStateBadgePill(
                    badge = CardStateBadge.fromCard(hit.card),
                )
            }

            RemCardSurface(
                modifier = Modifier.fillMaxWidth(),
                contentPadding = PaddingValues(14.dp),
                elevated = false,
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    cardRenderer.Render(
                        markdown = hit.card.front,
                        isRevealed = true,
                        clozeIndex = hit.card.clozeIndex?.toInt(),
                        textScale = textScale,
                        modifier = Modifier.fillMaxWidth(),
                        onOpenImageLightbox = { _, _, _ -> },
                    )
                    if (hit.card.back.isNotBlank()) {
                        HorizontalDivider(
                            thickness = RemLayout.hairline,
                            color = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f),
                        )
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
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    border = BorderStroke(RemLayout.hairline, colors.borderStrong),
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
                    shape = RoundedCornerShape(RemLayout.radiusMd),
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
