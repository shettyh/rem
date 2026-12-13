package com.shettyh.rem.features.stats

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.FilterList
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.DeckStatsModel
import com.shettyh.rem.ffi.StatsModel
import com.shettyh.rem.ui.components.RemCardSurface
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemGroupedDivider
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums

private val WIDE_DASHBOARD_THRESHOLD = 720.dp
private val WIDE_DASHBOARD_MEASURE = 960.dp

@Composable
fun StatsScreen(
    modifier: Modifier = Modifier,
    onOpenSettings: (() -> Unit)? = null,
    viewModel: StatsViewModel = createDefaultStatsViewModel(),
) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    StatsScreenContent(
        state = state,
        onSelectRange = viewModel::selectRange,
        onSelectDeck = viewModel::selectDeck,
        onClearDeckFilter = viewModel::clearDeckFilter,
        onSelectActivityBar = viewModel::selectActivityBar,
        onSelectForecastBar = viewModel::selectForecastBar,
        onRetry = viewModel::refresh,
        onOpenSettings = onOpenSettings,
        modifier = modifier,
    )
}

@Composable
private fun createDefaultStatsViewModel(): StatsViewModel {
    val services = LocalRemAppServices.current
    return viewModel(
        factory = StatsViewModel.factory(
            engine = services.engine,
            syncCoordinator = services.syncCoordinator,
        ),
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StatsScreenContent(
    state: StatsUiState,
    onSelectRange: (StatsRange) -> Unit,
    onSelectDeck: (String?) -> Unit,
    onClearDeckFilter: () -> Unit,
    onSelectActivityBar: (Int?) -> Unit,
    onSelectForecastBar: (Int?) -> Unit,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
    onOpenSettings: (() -> Unit)? = null,
) {
    val colors = RemThemeTokens.colors
    val showRailNavigation = LocalShowRailNavigation.current
    var deckMenuExpanded by remember { mutableStateOf(false) }

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("stats.screen"),
        containerColor = colors.groupedBg,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "Stats",
                        style = MaterialTheme.typography.headlineSmall,
                        color = colors.text,
                    )
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.groupedBg,
                    scrolledContainerColor = colors.chrome,
                    titleContentColor = colors.text,
                ),
                actions = {
                    if (state.decks.isNotEmpty()) {
                        Box {
                            IconButton(
                                onClick = { deckMenuExpanded = true },
                                modifier = Modifier
                                    .testTag("stats.deckFilterMenu")
                                    .semantics {
                                        contentDescription =
                                            "Filter stats by deck: ${state.selectedDeckDisplayName}"
                                    },
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.FilterList,
                                    contentDescription = "Filter by deck",
                                    tint = if (state.selectedDeckId != null) colors.accent else colors.text,
                                )
                            }
                            DeckFilterDropdownMenu(
                                expanded = deckMenuExpanded,
                                decks = state.decks,
                                selectedDeckId = state.selectedDeckId,
                                onDismiss = { deckMenuExpanded = false },
                                onSelectDeck = { deckId ->
                                    deckMenuExpanded = false
                                    onSelectDeck(deckId)
                                },
                            )
                        }
                    }
                    if (onOpenSettings != null && !showRailNavigation) {
                        IconButton(
                            onClick = onOpenSettings,
                            modifier = Modifier.testTag("stats.settingsButton"),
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
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            val isWideLayout = maxWidth >= WIDE_DASHBOARD_THRESHOLD
            val maxMeasure = if (isWideLayout) WIDE_DASHBOARD_MEASURE else RemLayout.contentMeasure
            val horizontalPad = if (isWideLayout) 24.dp else 16.dp

            Box(
                modifier = Modifier.fillMaxSize(),
                contentAlignment = Alignment.TopCenter,
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .widthIn(max = maxMeasure)
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = horizontalPad, vertical = 8.dp)
                        .padding(bottom = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    StatsHeaderControlsRow(
                        state = state,
                        isWideLayout = isWideLayout,
                        onSelectRange = onSelectRange,
                        onClearDeckFilter = onClearDeckFilter,
                    )

                    if (state.errorMessage != null) {
                        StatsErrorBanner(
                            message = state.errorMessage,
                            onRetry = onRetry,
                        )
                    }

                    val stats = state.stats
                    when {
                        stats == null && state.isLoading -> {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(180.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                CircularProgressIndicator(color = colors.accent)
                            }
                        }

                        stats != null -> {
                            if (stats.reviews == 0u) {
                                StatsEmptyHistoryCard(
                                    isFilteredOrUpcoming = state.selectedDeckId != null || state.upcomingTotal > 0,
                                )
                                if (state.upcomingTotal > 0 && state.forecastPoints.isNotEmpty()) {
                                    UpcomingForecastCard(
                                        points = state.forecastPoints,
                                        selectedIndex = state.selectedForecastIndex,
                                        onSelectIndex = onSelectForecastBar,
                                        isWideLayout = isWideLayout,
                                    )
                                }
                            } else {
                                StatsKpiGrid(
                                    stats = stats,
                                    isWideLayout = isWideLayout,
                                )

                                if (isWideLayout && state.forecastPoints.isNotEmpty()) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(14.dp),
                                    ) {
                                        ReviewActivityCard(
                                            stats = stats,
                                            state = state,
                                            onSelectIndex = onSelectActivityBar,
                                            isWideLayout = true,
                                            modifier = Modifier.weight(1f),
                                        )
                                        UpcomingForecastCard(
                                            points = state.forecastPoints,
                                            selectedIndex = state.selectedForecastIndex,
                                            onSelectIndex = onSelectForecastBar,
                                            isWideLayout = true,
                                            modifier = Modifier.weight(1f),
                                        )
                                    }
                                } else {
                                    ReviewActivityCard(
                                        stats = stats,
                                        state = state,
                                        onSelectIndex = onSelectActivityBar,
                                        isWideLayout = false,
                                    )
                                    if (state.forecastPoints.isNotEmpty()) {
                                        UpcomingForecastCard(
                                            points = state.forecastPoints,
                                            selectedIndex = state.selectedForecastIndex,
                                            onSelectIndex = onSelectForecastBar,
                                            isWideLayout = false,
                                        )
                                    }
                                }

                                val showByDeck = state.selectedDeckId == null && stats.byDeck.isNotEmpty()
                                if (isWideLayout && showByDeck) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(14.dp),
                                    ) {
                                        GradeDistributionCard(
                                            items = state.gradeDistribution,
                                            modifier = Modifier.weight(1f),
                                        )
                                        ByDeckStatsCard(
                                            items = stats.byDeck,
                                            onSelectDeck = onSelectDeck,
                                            modifier = Modifier.weight(1f),
                                        )
                                    }
                                } else {
                                    GradeDistributionCard(items = state.gradeDistribution)
                                    if (showByDeck) {
                                        ByDeckStatsCard(
                                            items = stats.byDeck,
                                            onSelectDeck = onSelectDeck,
                                        )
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
private fun DeckFilterDropdownMenu(
    expanded: Boolean,
    decks: List<DeckFilterOption>,
    selectedDeckId: String?,
    onDismiss: () -> Unit,
    onSelectDeck: (String?) -> Unit,
) {
    val colors = RemThemeTokens.colors
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        containerColor = colors.surface,
    ) {
        DropdownMenuItem(
            text = {
                Text(
                    text = "All decks",
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = if (selectedDeckId == null) FontWeight.SemiBold else FontWeight.Normal,
                    color = colors.text,
                )
            },
            trailingIcon = if (selectedDeckId == null) {
                {
                    Icon(
                        imageVector = Icons.Outlined.Check,
                        contentDescription = "Selected",
                        tint = colors.accent,
                        modifier = Modifier.size(18.dp),
                    )
                }
            } else {
                null
            },
            onClick = { onSelectDeck(null) },
        )
        HorizontalDivider(
            thickness = RemLayout.hairline,
            color = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f),
        )
        decks.forEach { deck ->
            val selected = selectedDeckId == deck.id
            val indentDp = (deck.depth * 14).dp
            DropdownMenuItem(
                text = {
                    Row(
                        modifier = Modifier.padding(start = indentDp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        RemDeckBadge(
                            colorHex = deck.color,
                            icon = deck.icon,
                            size = 22.dp,
                        )
                        Text(
                            text = if (deck.depth > 0) deck.leafName else deck.displayPath,
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                            color = colors.text,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                },
                trailingIcon = if (selected) {
                    {
                        Icon(
                            imageVector = Icons.Outlined.Check,
                            contentDescription = "Selected",
                            tint = colors.accent,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                } else {
                    null
                },
                onClick = { onSelectDeck(deck.id) },
            )
        }
    }
}

@Composable
private fun StatsHeaderControlsRow(
    state: StatsUiState,
    isWideLayout: Boolean,
    onSelectRange: (StatsRange) -> Unit,
    onClearDeckFilter: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val selectedDeck = state.selectedDeck

    val hairlineBorder = BorderStroke(
        width = RemLayout.hairline,
        color = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f),
    )

    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (selectedDeck != null) {
            Box(
                modifier = Modifier.weight(1f),
                contentAlignment = Alignment.CenterStart,
            ) {
                Surface(
                    shape = CircleShape,
                    color = colors.surface,
                    border = hairlineBorder,
                ) {
                    Row(
                        modifier = Modifier.padding(start = 10.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        RemDeckBadge(
                            colorHex = selectedDeck.color,
                            icon = selectedDeck.icon,
                            size = 20.dp,
                        )
                        Text(
                            text = selectedDeck.displayPath,
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.text,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        Box(
                            modifier = Modifier
                                .size(22.dp)
                                .clip(CircleShape)
                                .clickable(onClick = onClearDeckFilter)
                                .testTag("stats.clearDeckFilterButton")
                                .semantics { contentDescription = "Clear deck filter" },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Close,
                                contentDescription = null,
                                tint = colors.muted,
                                modifier = Modifier.size(14.dp),
                            )
                        }
                    }
                }
            }
        } else if (isWideLayout) {
            Text(
                text = "All decks",
                style = MaterialTheme.typography.titleSmall,
                color = colors.muted,
            )
            Spacer(modifier = Modifier.weight(1f))
        }

        Surface(
            shape = RoundedCornerShape(10.dp),
            color = colors.surfaceInset,
            border = hairlineBorder,
            modifier = Modifier
                .then(
                    if (isWideLayout || selectedDeck != null) {
                        Modifier.widthIn(min = 168.dp, max = 216.dp)
                    } else {
                        Modifier.fillMaxWidth()
                    },
                )
                .testTag("stats.rangePicker"),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .selectableGroup()
                    .padding(3.dp),
                horizontalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                StatsRange.entries.forEach { range ->
                    val isSelected = state.range == range
                    Surface(
                        shape = RoundedCornerShape(8.dp),
                        color = if (isSelected) colors.surface else Color.Transparent,
                        border = if (isSelected) hairlineBorder else null,
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .selectable(
                                selected = isSelected,
                                role = Role.Tab,
                                onClick = { onSelectRange(range) },
                            )
                            .testTag("stats.range.${range.label}"),
                    ) {
                        Box(
                            modifier = Modifier.padding(vertical = 7.dp, horizontal = 8.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = range.label,
                                style = MaterialTheme.typography.labelMedium
                                    .copy(
                                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                                    )
                                    .tabularNums(),
                                color = if (isSelected) colors.accent else colors.muted,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun StatsKpiGrid(
    stats: StatsModel,
    isWideLayout: Boolean,
) {
    val cards = listOf(
        Triple("stats.kpi.reviews", stats.reviews.toString(), "Reviews"),
        Triple("stats.kpi.recall_rate", StatsFormatter.formatRecallRate(stats.recallRatePercent), "Recall rate"),
        Triple("stats.kpi.current_streak", StatsFormatter.formatStreak(stats.currentStreakDays), "Current streak"),
        Triple("stats.kpi.active_days", stats.activeDays.toString(), "Active days"),
    )

    if (isWideLayout) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            cards.forEach { (tag, value, label) ->
                StatsKpiCard(
                    value = value,
                    label = label,
                    modifier = Modifier
                        .weight(1f)
                        .testTag(tag),
                )
            }
        }
    } else {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                StatsKpiCard(
                    value = cards[0].second,
                    label = cards[0].third,
                    modifier = Modifier
                        .weight(1f)
                        .testTag(cards[0].first),
                )
                StatsKpiCard(
                    value = cards[1].second,
                    label = cards[1].third,
                    modifier = Modifier
                        .weight(1f)
                        .testTag(cards[1].first),
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                StatsKpiCard(
                    value = cards[2].second,
                    label = cards[2].third,
                    modifier = Modifier
                        .weight(1f)
                        .testTag(cards[2].first),
                )
                StatsKpiCard(
                    value = cards[3].second,
                    label = cards[3].third,
                    modifier = Modifier
                        .weight(1f)
                        .testTag(cards[3].first),
                )
            }
        }
    }
}

@Composable
private fun StatsKpiCard(
    value: String,
    label: String,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    RemCardSurface(
        modifier = modifier.semantics(mergeDescendants = true) {
            contentDescription = "$label: $value"
        },
        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp),
        elevated = false,
    ) {
        Text(
            text = value,
            style = MaterialTheme.typography.headlineSmall
                .copy(fontWeight = FontWeight.Bold)
                .tabularNums(),
            color = colors.text,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Spacer(modifier = Modifier.height(2.dp))
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = colors.muted,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun ReviewActivityCard(
    stats: StatsModel,
    state: StatsUiState,
    onSelectIndex: (Int?) -> Unit,
    isWideLayout: Boolean,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val selected = state.selectedActivityPoint
    RemCardSurface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("stats.reviewActivityCard"),
        elevated = false,
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.Top,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "Review activity",
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                )
                Spacer(modifier = Modifier.height(2.dp))
                if (selected != null) {
                    val word = if (selected.count == 1) "review" else "reviews"
                    Text(
                        text = "${selected.accessibleDateLabel} · ${selected.count} $word",
                        style = MaterialTheme.typography.labelSmall
                            .copy(fontWeight = FontWeight.SemiBold)
                            .tabularNums(),
                        color = colors.accent,
                    )
                } else {
                    Text(
                        text = "Tap or drag to inspect daily reviews",
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.muted,
                    )
                }
            }
            Text(
                text = "last ${state.range.days} days",
                style = MaterialTheme.typography.labelSmall.tabularNums(),
                color = colors.muted,
            )
        }

        Spacer(modifier = Modifier.height(12.dp))

        DailyActivityBarChart(
            points = state.activityPoints,
            range = state.range,
            totalReviews = stats.reviews,
            activeDays = stats.activeDays,
            selectedIndex = state.selectedActivityIndex,
            onSelectIndex = onSelectIndex,
            chartHeight = if (isWideLayout) 180.dp else 136.dp,
        )
    }
}

@Composable
private fun UpcomingForecastCard(
    points: List<ForecastChartPoint>,
    selectedIndex: Int?,
    onSelectIndex: (Int?) -> Unit,
    isWideLayout: Boolean,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val upcomingTotal = points.sumOf { it.count }
    val selected = selectedIndex?.let { points.getOrNull(it) }

    RemCardSurface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("stats.upcomingForecastCard"),
        elevated = false,
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.Top,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "Upcoming workload",
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                )
                Spacer(modifier = Modifier.height(2.dp))
                when {
                    selected != null -> {
                        val cardWord = if (selected.count == 1) "card" else "cards"
                        Text(
                            text = "${selected.label} (${selected.fullDateLabel}) · ${selected.count} $cardWord due",
                            style = MaterialTheme.typography.labelSmall
                                .copy(fontWeight = FontWeight.SemiBold)
                                .tabularNums(),
                            color = colors.accent,
                        )
                    }

                    upcomingTotal == 0 -> {
                        Text(
                            text = "No scheduled reviews due in the next 7 days",
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.muted,
                        )
                    }

                    else -> {
                        Text(
                            text = "Scheduled reviews due over the next 7 days",
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.muted,
                        )
                    }
                }
            }
            Column(horizontalAlignment = Alignment.End) {
                Text(
                    text = upcomingTotal.toString(),
                    style = MaterialTheme.typography.titleSmall
                        .copy(fontWeight = FontWeight.Bold)
                        .tabularNums(),
                    color = colors.text,
                )
                Text(
                    text = "next 7 days",
                    style = MaterialTheme.typography.labelSmall,
                    color = colors.muted,
                )
            }
        }

        Spacer(modifier = Modifier.height(12.dp))

        UpcomingForecastBarChart(
            points = points,
            selectedIndex = selectedIndex,
            onSelectIndex = onSelectIndex,
            chartHeight = if (isWideLayout) 168.dp else 132.dp,
        )
    }
}

@Composable
private fun GradeDistributionCard(
    items: List<GradeDistributionItem>,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    RemCardSurface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("stats.gradeDistributionCard"),
        elevated = false,
    ) {
        Text(
            text = "Grade distribution",
            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
            color = colors.text,
        )
        Spacer(modifier = Modifier.height(12.dp))
        GradeDistributionSection(items = items)
    }
}

@Composable
private fun ByDeckStatsCard(
    items: List<DeckStatsModel>,
    onSelectDeck: (String?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    RemCardSurface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("stats.byDeckCard"),
        elevated = false,
    ) {
        Text(
            text = "By deck",
            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
            color = colors.text,
        )
        Spacer(modifier = Modifier.height(8.dp))
        items.forEachIndexed { index, item ->
            val displayPath = DeckTreeBuilder.displayPath(item.deckName)
            val recallText = StatsFormatter.formatRecallRate(item.recallRatePercent)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .clickable { onSelectDeck(item.deckId) }
                    .padding(horizontal = 4.dp, vertical = 8.dp)
                    .testTag("stats.byDeck.${item.deckId}")
                    .semantics(mergeDescendants = true) {
                        contentDescription = "$displayPath: ${item.reviews} reviews, recall $recallText"
                    },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                RemDeckBadge(
                    colorHex = item.deckColor,
                    icon = item.deckIcon,
                    size = 26.dp,
                )
                Text(
                    text = displayPath,
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = colors.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = item.reviews.toString(),
                    style = MaterialTheme.typography.labelLarge.tabularNums(),
                    color = colors.text,
                )
                Text(
                    text = recallText,
                    style = MaterialTheme.typography.bodySmall.tabularNums(),
                    color = colors.muted,
                    modifier = Modifier.width(40.dp),
                )
                Icon(
                    imageVector = Icons.Outlined.ChevronRight,
                    contentDescription = null,
                    tint = colors.faint,
                    modifier = Modifier.size(16.dp),
                )
            }
            if (index < items.lastIndex) {
                RemGroupedDivider(startIndent = 40.dp)
            }
        }
    }
}

@Composable
private fun StatsEmptyHistoryCard(isFilteredOrUpcoming: Boolean) {
    val title = if (isFilteredOrUpcoming) {
        "No activity in this range"
    } else {
        "No review history yet"
    }
    val subtitle = if (isFilteredOrUpcoming) {
        "Try a longer range or another deck."
    } else {
        "Complete reviews to start tracking your recall rate and daily momentum."
    }
    RemCardSurface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("stats.emptyHistoryCard"),
        contentPadding = PaddingValues(8.dp),
        elevated = false,
    ) {
        RemEmptyState(
            icon = Icons.Outlined.BarChart,
            title = title,
            subtitle = subtitle,
        )
    }
}

@Composable
private fun StatsErrorBanner(
    message: String,
    onRetry: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    Surface(
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.againBg,
        border = BorderStroke(RemLayout.hairline, colors.again.copy(alpha = 0.35f)),
        modifier = Modifier
            .fillMaxWidth()
            .testTag("stats.errorBanner"),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = message,
                style = MaterialTheme.typography.bodySmall,
                color = colors.again,
                modifier = Modifier.weight(1f),
            )
            TextButton(onClick = onRetry) {
                Text(text = "Retry", color = colors.again)
            }
        }
    }
}
