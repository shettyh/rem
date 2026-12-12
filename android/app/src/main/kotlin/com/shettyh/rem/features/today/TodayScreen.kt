package com.shettyh.rem.features.today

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
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.CloudDone
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.CloudQueue
import androidx.compose.material.icons.outlined.CloudSync
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Style
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.SyncUiState
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ffi.TodaySummaryModel
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemMetricCard
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.components.RemSectionHeader
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlin.math.roundToInt

@Composable
fun TodayScreen(
    onStartStudy: (deckId: String?) -> Unit,
    onOpenDeck: (deckId: String) -> Unit,
    onQuickCapture: (deckId: String?) -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier,
    onCreateDeck: (() -> Unit)? = null,
    onImportApkg: (() -> Unit)? = null,
    viewModel: TodayViewModel = viewModel(factory = TodayViewModel.factory(LocalRemAppServices.current)),
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    TodayScreenContent(
        uiState = uiState,
        onPullToRefresh = viewModel::pullToRefresh,
        onRetry = viewModel::refreshLocal,
        onDismissError = viewModel::clearError,
        onStartStudy = onStartStudy,
        onOpenDeck = onOpenDeck,
        onQuickCapture = onQuickCapture,
        onOpenSettings = onOpenSettings,
        onCreateDeck = onCreateDeck,
        onImportApkg = onImportApkg,
        modifier = modifier,
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TodayScreenContent(
    uiState: TodayUiState,
    onPullToRefresh: () -> Unit,
    onRetry: () -> Unit,
    onDismissError: () -> Unit,
    onStartStudy: (deckId: String?) -> Unit,
    onOpenDeck: (deckId: String) -> Unit,
    onQuickCapture: (deckId: String?) -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier,
    onCreateDeck: (() -> Unit)? = null,
    onImportApkg: (() -> Unit)? = null,
) {
    val colors = RemThemeTokens.colors

    Scaffold(
        modifier = modifier.fillMaxSize(),
        containerColor = colors.bg,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "Today",
                        style = MaterialTheme.typography.headlineSmall,
                        color = colors.text,
                    )
                },
                actions = {
                    SyncStatusBadge(
                        syncState = uiState.syncState,
                        onClick = onOpenSettings,
                    )
                    IconButton(
                        onClick = { onQuickCapture(null) },
                        modifier = Modifier.testTag("today.quickCaptureButton"),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Add,
                            contentDescription = "Quick capture card",
                            tint = colors.accent,
                        )
                    }
                    IconButton(
                        onClick = onOpenSettings,
                        modifier = Modifier.testTag("today.settingsButton"),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Settings,
                            contentDescription = "Settings",
                            tint = colors.muted,
                        )
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.bg,
                    scrolledContainerColor = colors.chrome,
                ),
            )
        },
    ) { innerPadding ->
        PullToRefreshBox(
            isRefreshing = uiState.isRefreshing,
            onRefresh = onPullToRefresh,
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            when {
                uiState.isLoading && uiState.summary == null -> {
                    Box(
                        modifier = Modifier.fillMaxSize(),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator(color = colors.accent)
                    }
                }

                uiState.summary == null && uiState.errorMessage != null -> {
                    RemReadableContainer(modifier = Modifier.fillMaxSize()) {
                        RemEmptyState(
                            icon = Icons.Outlined.ErrorOutline,
                            title = "Could not load today's summary",
                            subtitle = uiState.errorMessage,
                            primaryActionLabel = "Retry",
                            onPrimaryAction = onRetry,
                        )
                    }
                }

                else -> {
                    val summary = uiState.summary ?: return@PullToRefreshBox
                    val sortedDecks = summary.decks.sortedWith(
                        compareByDescending<DeckSummaryModel> { it.dueCount }
                            .thenBy { it.name.lowercase() },
                    )
                    RemReadableContainer(modifier = Modifier.fillMaxSize()) {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxSize()
                                .testTag("today.list"),
                            contentPadding = PaddingValues(
                                start = 16.dp,
                                end = 16.dp,
                                top = 8.dp,
                                bottom = 28.dp,
                            ),
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            if (uiState.errorMessage != null) {
                                item(key = "error_banner") {
                                    TodayErrorBanner(
                                        message = uiState.errorMessage,
                                        onDismiss = onDismissError,
                                    )
                                }
                            }

                            item(key = "hero") {
                                TodayHeroCard(
                                    summary = summary,
                                    onStudyAllDue = { onStartStudy(null) },
                                )
                            }

                            item(key = "metrics") {
                                TodayMetricsRow(summary = summary)
                            }

                            if (sortedDecks.isEmpty()) {
                                item(key = "empty_decks") {
                                    RemEmptyState(
                                        icon = Icons.Outlined.Style,
                                        title = "No decks yet",
                                        subtitle = "Create a deck or import an Anki .apkg archive to start studying.",
                                        primaryActionLabel = if (onCreateDeck != null) "Create Deck" else "Add Card",
                                        onPrimaryAction = onCreateDeck ?: { onQuickCapture(null) },
                                        secondaryActionLabel = if (onImportApkg != null) "Import .apkg" else null,
                                        onSecondaryAction = onImportApkg,
                                    )
                                }
                            } else {
                                item(key = "decks_header") {
                                    RemSectionHeader(
                                        title = "Decks",
                                        modifier = Modifier.padding(top = 6.dp),
                                    )
                                }
                                items(
                                    items = sortedDecks,
                                    key = { it.id },
                                ) { deck ->
                                    TodayDeckRow(
                                        deck = deck,
                                        onStudyOrOpen = {
                                            if (deck.dueCount > 0u) {
                                                onStartStudy(deck.id)
                                            } else {
                                                onOpenDeck(deck.id)
                                            }
                                        },
                                        onOpenDetail = { onOpenDeck(deck.id) },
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

@Composable
private fun TodayHeroCard(
    summary: TodaySummaryModel,
    onStudyAllDue: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val hasDue = summary.totalDue > 0u

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("today.heroCard"),
        shape = RoundedCornerShape(RemLayout.radiusLg),
        color = colors.surface,
        border = BorderStroke(1.dp, colors.border),
    ) {
        Column(
            modifier = Modifier.padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text = if (hasDue) "DUE TODAY" else "TODAY'S QUEUE",
                        style = MaterialTheme.typography.labelMedium,
                        color = colors.muted,
                    )
                    if (hasDue) {
                        Row(
                            verticalAlignment = Alignment.Bottom,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = summary.totalDue.toString(),
                                style = MaterialTheme.typography.displaySmall,
                                color = colors.text,
                                modifier = Modifier.testTag("today.totalDue"),
                            )
                            Text(
                                text = if (summary.totalDue == 1u) "card due" else "cards due",
                                style = MaterialTheme.typography.titleMedium,
                                color = colors.muted,
                                modifier = Modifier.padding(bottom = 4.dp),
                            )
                        }
                    } else {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.CheckCircle,
                                contentDescription = null,
                                tint = colors.good,
                                modifier = Modifier.size(26.dp),
                            )
                            Text(
                                text = "All caught up",
                                style = MaterialTheme.typography.headlineSmall,
                                color = colors.text,
                                modifier = Modifier.testTag("today.totalDue"),
                            )
                        }
                    }
                }

                if (hasDue && summary.estimatedMinutes > 0u) {
                    Surface(
                        shape = RoundedCornerShape(RemLayout.radiusSm),
                        color = colors.accentTint,
                    ) {
                        Text(
                            text = "~${summary.estimatedMinutes} min",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.accent,
                            modifier = Modifier
                                .padding(horizontal = 10.dp, vertical = 6.dp)
                                .testTag("today.estimatedMinutes"),
                        )
                    }
                }
            }

            if (hasDue) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    DueBreakdownPill(
                        label = "${summary.newDue} new",
                        color = colors.accent,
                        modifier = Modifier.testTag("today.newDue"),
                    )
                    DueBreakdownPill(
                        label = "${summary.reviewDue} review",
                        color = colors.good,
                        modifier = Modifier.testTag("today.reviewDue"),
                    )
                }

                Button(
                    onClick = onStudyAllDue,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(48.dp)
                        .testTag("today.studyAllButton"),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.onAccent,
                    ),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.PlayArrow,
                        contentDescription = null,
                        modifier = Modifier.size(20.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(
                        text = "Study All Due",
                        style = MaterialTheme.typography.labelLarge,
                    )
                }
            } else {
                Text(
                    text = if (summary.reviewedToday > 0u) {
                        "You reviewed ${summary.reviewedToday} ${if (summary.reviewedToday == 1u) "card" else "cards"} today. Great consistency."
                    } else {
                        "Nothing due right now. Open a deck for Custom Study or add new cards."
                    },
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.muted,
                )
            }
        }
    }
}

@Composable
private fun DueBreakdownPill(
    label: String,
    color: Color,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier.semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Surface(
            modifier = Modifier.size(8.dp),
            shape = CircleShape,
            color = color,
        ) {}
        Text(
            text = label,
            style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
            color = RemThemeTokens.colors.muted,
        )
    }
}

@Composable
private fun TodayMetricsRow(summary: TodaySummaryModel) {
    val recallText = summary.recallTodayPercent?.let { "$it%" } ?: "—"
    val streakText = "${summary.currentStreakDays}d"

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("today.metricsRow"),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        RemMetricCard(
            label = "Reviewed",
            value = summary.reviewedToday.toString(),
            supportingText = "today",
            modifier = Modifier
                .weight(1f)
                .testTag("today.metric.reviewed"),
        )
        RemMetricCard(
            label = "Recall",
            value = recallText,
            supportingText = "pass rate",
            modifier = Modifier
                .weight(1f)
                .testTag("today.metric.recall"),
        )
        RemMetricCard(
            label = "Streak",
            value = streakText,
            supportingText = if (summary.currentStreakDays == 1u) "day" else "days",
            modifier = Modifier
                .weight(1f)
                .testTag("today.metric.streak"),
        )
    }
}

@Composable
private fun TodayDeckRow(
    deck: DeckSummaryModel,
    onStudyOrOpen: () -> Unit,
    onOpenDetail: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val masteredPercent = (deck.masteredRatio * 100.0).roundToInt().coerceIn(0, 100)

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(RemLayout.radiusMd))
            .clickable(onClick = onStudyOrOpen)
            .testTag("today.deckRow.${deck.id}"),
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surface,
        border = BorderStroke(1.dp, colors.border),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RemDeckBadge(
                colorHex = deck.color,
                icon = deck.icon,
                size = 38.dp,
            )
            Spacer(modifier = Modifier.width(12.dp))
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = DeckTreeBuilder.displayPath(deck.name),
                    style = MaterialTheme.typography.titleMedium,
                    color = colors.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "${deck.totalCards} ${if (deck.totalCards == 1u) "card" else "cards"} · $masteredPercent% mastered",
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Spacer(modifier = Modifier.width(8.dp))
            if (deck.dueCount > 0u) {
                Surface(
                    shape = RoundedCornerShape(RemLayout.radiusSm),
                    color = colors.accentTint,
                ) {
                    Text(
                        text = "${deck.dueCount} due",
                        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accent,
                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                    )
                }
            } else {
                Text(
                    text = "Done",
                    style = MaterialTheme.typography.labelMedium,
                    color = colors.faint,
                )
            }
            IconButton(
                onClick = onOpenDetail,
                modifier = Modifier
                    .size(32.dp)
                    .testTag("today.deckDetailButton.${deck.id}"),
            ) {
                Icon(
                    imageVector = Icons.Outlined.ChevronRight,
                    contentDescription = "Open ${deck.name} details",
                    tint = colors.faint,
                )
            }
        }
    }
}

@Composable
private fun SyncStatusBadge(
    syncState: SyncUiState,
    onClick: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val signedIn = syncState.status?.signedIn == true
    val pending = syncState.status?.pendingOutboxCount ?: 0uL

    val (icon: ImageVector, label: String, tint: Color) = when {
        syncState.isSyncing -> Triple(Icons.Outlined.CloudSync, "Syncing", colors.accent)
        syncState.subscriptionRequired -> Triple(Icons.Outlined.ErrorOutline, "Upgrade", colors.hard)
        syncState.lastError != null -> Triple(Icons.Outlined.ErrorOutline, "Sync error", colors.danger)
        syncState.isOffline && signedIn -> Triple(Icons.Outlined.CloudOff, "Offline", colors.muted)
        signedIn && pending > 0uL -> Triple(Icons.Outlined.CloudSync, "$pending pending", colors.accent)
        signedIn -> Triple(Icons.Outlined.CloudDone, "Synced", colors.good)
        else -> Triple(Icons.Outlined.CloudQueue, "Local", colors.muted)
    }

    Surface(
        modifier = Modifier
            .padding(end = 4.dp)
            .clip(RoundedCornerShape(999.dp))
            .clickable(onClick = onClick)
            .semantics { contentDescription = "Sync status: $label" }
            .testTag("today.syncBadge"),
        shape = RoundedCornerShape(999.dp),
        color = colors.surfaceInset,
        border = BorderStroke(1.dp, colors.border),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = tint,
                modifier = Modifier.size(15.dp),
            )
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall,
                color = colors.text,
            )
        }
    }
}

@Composable
private fun TodayErrorBanner(
    message: String,
    onDismiss: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.againBg,
        border = BorderStroke(1.dp, colors.again.copy(alpha = 0.35f)),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Outlined.ErrorOutline,
                contentDescription = null,
                tint = colors.again,
                modifier = Modifier.size(18.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = message,
                style = MaterialTheme.typography.bodySmall,
                color = colors.again,
                modifier = Modifier.weight(1f),
            )
            TextButton(onClick = onDismiss) {
                Text("Dismiss", color = colors.again)
            }
        }
    }
}
