package com.shettyh.rem.features.today

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.CreateNewFolder
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.SyncUiState
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.features.decks.QuietDeckTreeRow
import com.shettyh.rem.features.decks.deckTreeDividerIndent
import com.shettyh.rem.ffi.TodaySummaryModel
import com.shettyh.rem.ui.components.RemCardSurface
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemGroupedDivider
import com.shettyh.rem.ui.components.RemGroupedSection
import com.shettyh.rem.ui.components.RemPillBadge
import com.shettyh.rem.ui.components.RemPillTone
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale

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
        onToggleCollapse = viewModel::toggleCollapse,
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
    onToggleCollapse: ((String) -> Unit)? = null,
    onCreateDeck: (() -> Unit)? = null,
    onImportApkg: (() -> Unit)? = null,
) {
    val colors = RemThemeTokens.colors
    val compact = LocalConfiguration.current.screenWidthDp < 360 || LocalDensity.current.fontScale >= 1.35f
    val showRailNavigation = LocalShowRailNavigation.current
    var showAddMenu by remember { mutableStateOf(false) }

    // Support both ViewModel-owned collapse state and standalone stateless previews/tests.
    var localCollapsed by remember { mutableStateOf(uiState.collapsedPaths) }
    val effectiveCollapsed = if (onToggleCollapse != null) uiState.collapsedPaths else localCollapsed
    val handleToggleCollapse: (String) -> Unit = onToggleCollapse ?: { path ->
        localCollapsed = if (path in localCollapsed) localCollapsed - path else localCollapsed + path
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        containerColor = colors.groupedBg,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "Today",
                        style = if (compact) MaterialTheme.typography.headlineMedium else MaterialTheme.typography.displaySmall,
                        color = colors.text,
                    )
                },
                actions = {
                    Box {
                        IconButton(
                            onClick = { showAddMenu = true },
                            modifier = Modifier.testTag("today.addMenu"),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Add,
                                contentDescription = "New card, deck, or import",
                                tint = colors.text,
                            )
                        }
                        DropdownMenu(
                            expanded = showAddMenu,
                            onDismissRequest = { showAddMenu = false },
                        ) {
                            DropdownMenuItem(
                                text = { Text("New Card") },
                                leadingIcon = {
                                    Icon(
                                        imageVector = Icons.Outlined.Edit,
                                        contentDescription = null,
                                    )
                                },
                                onClick = {
                                    showAddMenu = false
                                    onQuickCapture(null)
                                },
                                modifier = Modifier.testTag("today.quickCaptureButton"),
                            )
                            if (onCreateDeck != null) {
                                DropdownMenuItem(
                                    text = { Text("New Deck") },
                                    leadingIcon = {
                                        Icon(
                                            imageVector = Icons.Outlined.CreateNewFolder,
                                            contentDescription = null,
                                        )
                                    },
                                    onClick = {
                                        showAddMenu = false
                                        onCreateDeck()
                                    },
                                    modifier = Modifier.testTag("today.menu.newDeck"),
                                )
                            }
                            if (onImportApkg != null) {
                                HorizontalDivider(
                                    thickness = RemLayout.hairline,
                                    color = colors.border,
                                )
                                DropdownMenuItem(
                                    text = { Text("Import .apkg") },
                                    leadingIcon = {
                                        Icon(
                                            imageVector = Icons.Outlined.Download,
                                            contentDescription = null,
                                        )
                                    },
                                    onClick = {
                                        showAddMenu = false
                                        onImportApkg()
                                    },
                                    modifier = Modifier.testTag("today.menu.importApkg"),
                                )
                            }
                        }
                    }

                    if (!showRailNavigation) {
                        IconButton(
                            onClick = onOpenSettings,
                            modifier = Modifier.testTag("today.settingsButton"),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Settings,
                                contentDescription = "Settings",
                                tint = colors.text,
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
                    val roots = remember(summary.decks) { DeckTreeBuilder.build(summary.decks) }
                    val showTreeGutter = remember(roots) { roots.any { it.children.isNotEmpty() } }
                    val visibleNodes = remember(roots, effectiveCollapsed) {
                        DeckTreeBuilder.flatten(roots, effectiveCollapsed)
                    }

                    RemReadableContainer(modifier = Modifier.fillMaxSize()) {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxSize()
                                .testTag("today.list"),
                            contentPadding = PaddingValues(
                                start = 16.dp,
                                end = 16.dp,
                                top = 4.dp,
                                bottom = 28.dp,
                            ),
                            verticalArrangement = Arrangement.spacedBy(if (compact) 16.dp else 24.dp),
                        ) {
                            if (uiState.errorMessage != null) {
                                item(key = "error_banner") {
                                    TodayErrorBanner(
                                        message = uiState.errorMessage,
                                        onDismiss = onDismissError,
                                    )
                                }
                            }

                            item(key = "date_header") {
                                TodayDateHeaderRow(
                                    summary = summary,
                                    syncState = uiState.syncState,
                                    onSyncClick = onOpenSettings,
                                )
                            }

                            item(key = "hero") {
                                TodayHeroCard(
                                    compact = compact,
                                    summary = summary,
                                    onStudyAllDue = { onStartStudy(null) },
                                    onCreateDeck = onCreateDeck ?: { onQuickCapture(null) },
                                    createDeckLabel = if (onCreateDeck != null) "Create first deck" else "Add Card",
                                    onImportApkg = onImportApkg,
                                )
                            }

                            if (visibleNodes.isNotEmpty()) {
                                item(key = "decks_tree") {
                                    val deckCount = summary.decks.size
                                    RemGroupedSection(
                                        title = "Your Decks",
                                        trailingHeaderText = "$deckCount ${if (deckCount == 1) "deck" else "decks"}",
                                        modifier = Modifier.testTag("today.decksSection"),
                                    ) {
                                        visibleNodes.forEachIndexed { index, node ->
                                            val isCollapsed = node.path in effectiveCollapsed
                                            QuietDeckTreeRow(
                                                modifier = Modifier.heightIn(min = if (compact) 56.dp else 72.dp),
                                                node = node,
                                                showTreeGutter = showTreeGutter,
                                                isCollapsed = isCollapsed,
                                                onToggleCollapse = { handleToggleCollapse(node.path) },
                                                onClick = {
                                                    val deck = node.deck
                                                    if (deck != null) {
                                                        onOpenDeck(deck.id)
                                                    } else {
                                                        handleToggleCollapse(node.path)
                                                    }
                                                },
                                                rowTestTag = "today.deckRow.${node.id}",
                                                toggleTestTag = "today.toggle.${node.path}",
                                                studyTestTag = node.deck?.let { "today.deckStudy.${it.id}" },
                                                onStudyDue = node.deck?.let { deck ->
                                                    { onStartStudy(deck.id) }
                                                },
                                                showChevron = true,
                                            )
                                            if (index < visibleNodes.lastIndex) {
                                                val nextNode = visibleNodes[index + 1]
                                                RemGroupedDivider(
                                                    startIndent = deckTreeDividerIndent(nextNode, showTreeGutter),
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
    }
}

@Composable
private fun TodayDateHeaderRow(
    summary: TodaySummaryModel,
    syncState: SyncUiState,
    onSyncClick: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val dateLabel = remember { formatTodayDate() }
    val subtitle = remember(summary.decks.size, summary.totalDue) {
        val deckCount = summary.decks.size
        when {
            deckCount == 0 -> "Ready when you are"
            summary.totalDue == 0u ->
                "All caught up across $deckCount ${if (deckCount == 1) "deck" else "decks"}"
            else ->
                "${summary.totalDue} ${if (summary.totalDue == 1u) "card" else "cards"} due across " +
                    "$deckCount ${if (deckCount == 1) "deck" else "decks"}"
        }
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = dateLabel,
                style = MaterialTheme.typography.titleSmall,
                color = colors.muted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("today.dateHeader"),
            )
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodySmall.tabularNums(),
                color = colors.muted,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("today.subtitle"),
            )
        }

        SyncStatusBadge(
            syncState = syncState,
            onClick = onSyncClick,
        )
    }
}

@Composable
private fun TodayHeroCard(
    compact: Boolean,
    summary: TodaySummaryModel,
    onStudyAllDue: () -> Unit,
    onCreateDeck: () -> Unit,
    createDeckLabel: String,
    onImportApkg: (() -> Unit)?,
) {
    val colors = RemThemeTokens.colors
    val fontScale = LocalDensity.current.fontScale

    RemCardSurface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("today.heroCard"),
        contentPadding = PaddingValues(if (compact) 16.dp else 24.dp),
        elevated = false,
    ) {
        when {
            summary.decks.isEmpty() -> {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 4.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(
                        text = "No decks yet",
                        style = MaterialTheme.typography.headlineSmall,
                        color = colors.text,
                        textAlign = TextAlign.Center,
                    )
                    Text(
                        text = "Create your first deck, import an Anki .apkg archive, or connect rem Cloud in Settings.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.muted,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.widthIn(max = 420.dp),
                    )
                    Column(
                        modifier = Modifier
                            .padding(top = if (compact) 4.dp else 12.dp)
                            .widthIn(max = RemLayout.compactActionMaxWidth)
                            .fillMaxWidth(),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = onCreateDeck,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 54.dp)
                                .testTag("today.createFirstDeckButton"),
                            shape = CircleShape,
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.accent,
                                contentColor = colors.onAccent,
                            ),
                        ) {
                            Text(
                                text = createDeckLabel,
                                style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                                textAlign = TextAlign.Center,
                            )
                        }
                        if (onImportApkg != null) {
                            OutlinedButton(
                                onClick = onImportApkg,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 48.dp)
                                    .testTag("today.importApkgButton"),
                                shape = CircleShape,
                                border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                            ) {
                                Text(
                                    text = "Import .apkg",
                                    style = MaterialTheme.typography.labelLarge,
                                    color = if (colors.isDark) colors.easy else colors.accent,
                                    textAlign = TextAlign.Center,
                                )
                            }
                        }
                    }
                }
            }

            summary.totalDue == 0u -> {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(44.dp)
                            .clip(RoundedCornerShape(13.dp))
                            .background(colors.goodBg),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Check,
                            contentDescription = null,
                            tint = colors.good,
                            modifier = Modifier.size(22.dp),
                        )
                    }
                    Text(
                        text = "All caught up for today",
                        style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.text,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.testTag("today.totalDue"),
                    )
                    val supportingText = if (summary.reviewedToday > 0u) {
                        buildString {
                            append("${summary.reviewedToday} reviewed today")
                            summary.recallTodayPercent?.let { append(" · $it% recall") }
                            if (summary.currentStreakDays > 0u) {
                                append(" · ${summary.currentStreakDays}d streak")
                            }
                        }
                    } else {
                        "Use the + button in the toolbar to capture a new card."
                    }
                    Text(
                        text = supportingText,
                        style = MaterialTheme.typography.bodySmall.tabularNums(),
                        color = colors.muted,
                        textAlign = TextAlign.Center,
                    )
                }
            }

            else -> {
                BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
                    val useWideRow = maxWidth >= 500.dp && fontScale < 1.35f
                    if (useWideRow) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(16.dp),
                        ) {
                            DueSummaryHeader(
                                summary = summary,
                                inlineStreak = true,
                                modifier = Modifier.weight(1f),
                            )
                            StartReviewButton(
                                fullWidth = false,
                                onClick = onStudyAllDue,
                            )
                        }
                    } else {
                        Column(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(if (compact) 14.dp else 20.dp),
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                DueSummaryHeader(
                                    summary = summary,
                                    inlineStreak = false,
                                    modifier = Modifier.weight(1f),
                                )
                                if (summary.currentStreakDays > 0u) {
                                    RemPillBadge(
                                        text = "${summary.currentStreakDays}d streak",
                                        tone = RemPillTone.Neutral,
                                        modifier = Modifier
                                            .semantics(mergeDescendants = true) {}
                                            .testTag("today.streakBadge"),
                                    )
                                }
                            }
                            StartReviewButton(
                                fullWidth = true,
                                onClick = onStudyAllDue,
                                modifier = Modifier.widthIn(max = RemLayout.compactActionMaxWidth),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun DueSummaryHeader(
    summary: TodaySummaryModel,
    inlineStreak: Boolean,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val countSize = if (LocalDensity.current.fontScale >= 1.35f || summary.totalDue >= 100u) 38.sp else 48.sp
    val breakdownText = buildString {
        append("${summary.newDue} new · ${summary.reviewDue} review")
        if (summary.estimatedMinutes > 0u) {
            append(" · ~${summary.estimatedMinutes} min")
        }
    }

    Row(
        modifier = modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = summary.totalDue.toString(),
            style = MaterialTheme.typography.displaySmall.copy(
                fontSize = countSize,
                lineHeight = countSize * 1.12f,
                fontWeight = FontWeight.Bold,
                letterSpacing = (-1.0).sp,
            ).tabularNums(),
            color = colors.text,
            maxLines = 1,
            modifier = Modifier.testTag("today.totalDue"),
        )
        Column(
            modifier = Modifier.weight(1f, fill = false),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = if (summary.totalDue == 1u) "card due" else "cards due",
                    style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                    maxLines = 1,
                )
                if (inlineStreak && summary.currentStreakDays > 0u) {
                    RemPillBadge(
                        text = "${summary.currentStreakDays}d streak",
                        tone = RemPillTone.Neutral,
                        modifier = Modifier
                            .semantics(mergeDescendants = true) {}
                            .testTag("today.streakBadge"),
                    )
                }
            }
            Text(
                text = breakdownText,
                style = MaterialTheme.typography.bodySmall.tabularNums(),
                color = colors.muted,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("today.dueBreakdown"),
            )
        }
    }
}

@Composable
private fun StartReviewButton(
    fullWidth: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    Button(
        onClick = onClick,
        modifier = modifier
            .then(if (fullWidth) Modifier.fillMaxWidth() else Modifier)
            .heightIn(min = 54.dp)
            .testTag("today.studyAllButton"),
        shape = CircleShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = colors.accent,
            contentColor = colors.onAccent,
        ),
        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 12.dp),
    ) {
        Text(
            text = "Start review",
            style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
        )
        Spacer(modifier = Modifier.width(8.dp))
        Icon(
            imageVector = Icons.AutoMirrored.Outlined.ArrowForward,
            contentDescription = null,
            modifier = Modifier.size(18.dp),
        )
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

    val needsAttention = !syncState.isSyncing && (
        syncState.subscriptionRequired || syncState.lastError != null
    )

    val label: String
    val dotColor: Color
    val textColor: Color
    val bgColor: Color
    val borderColor: Color

    when {
        syncState.isSyncing -> {
            label = "Syncing…"
            dotColor = colors.accent
            textColor = colors.muted
            bgColor = Color.Transparent
            borderColor = Color.Transparent
        }

        syncState.subscriptionRequired -> {
            label = "Upgrade"
            dotColor = colors.hard
            textColor = colors.hard
            bgColor = colors.hardBg
            borderColor = colors.hard.copy(alpha = 0.3f)
        }

        syncState.lastError != null -> {
            label = if (pending > 0uL) "Offline · $pending pending" else "Sync error"
            dotColor = if (pending > 0uL) colors.hard else colors.again
            textColor = if (pending > 0uL) colors.hard else colors.again
            bgColor = if (pending > 0uL) colors.hardBg else colors.againBg
            borderColor = dotColor.copy(alpha = 0.3f)
        }

        syncState.isOffline && signedIn -> {
            label = "Offline"
            dotColor = colors.faint
            textColor = colors.muted
            bgColor = Color.Transparent
            borderColor = Color.Transparent
        }

        signedIn && pending > 0uL -> {
            label = "$pending pending"
            dotColor = colors.hard
            textColor = colors.muted
            bgColor = Color.Transparent
            borderColor = Color.Transparent
        }

        signedIn -> {
            label = "Synced"
            dotColor = colors.good
            textColor = colors.muted
            bgColor = Color.Transparent
            borderColor = Color.Transparent
        }

        else -> {
            label = "Local only"
            dotColor = colors.faint
            textColor = colors.muted
            bgColor = Color.Transparent
            borderColor = Color.Transparent
        }
    }

    val badgeContent: @Composable () -> Unit = {
        Row(
            modifier = Modifier.padding(
                horizontal = if (needsAttention) 10.dp else 4.dp,
                vertical = 4.dp,
            ),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (syncState.isSyncing) {
                CircularProgressIndicator(
                    modifier = Modifier.size(12.dp),
                    strokeWidth = 1.75.dp,
                    color = colors.accent,
                )
            } else {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(dotColor),
                )
            }
            Text(
                text = label,
                style = if (needsAttention) {
                    MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold)
                } else {
                    MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium)
                },
                color = textColor,
                maxLines = 1,
                softWrap = false,
            )
        }
    }

    if (needsAttention) {
        Surface(
            modifier = Modifier
                .heightIn(min = 48.dp)
                .clip(CircleShape)
                .clickable(role = Role.Button, onClick = onClick)
                .semantics { contentDescription = "Sync status: $label" }
                .testTag("today.syncBadge"),
            shape = CircleShape,
            color = bgColor,
            border = BorderStroke(RemLayout.hairline, borderColor),
        ) {
            badgeContent()
        }
    } else {
        Box(
            modifier = Modifier
                .heightIn(min = 48.dp)
                .clip(CircleShape)
                .clickable(role = Role.Button, onClick = onClick)
                .semantics { contentDescription = "Sync status: $label" }
                .testTag("today.syncBadge"),
            contentAlignment = Alignment.Center,
        ) {
            badgeContent()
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
        border = BorderStroke(RemLayout.hairline, colors.again.copy(alpha = 0.35f)),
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

private fun formatTodayDate(): String {
    val formatter = DateTimeFormatter.ofPattern("EEEE, MMM d", Locale.getDefault())
    return LocalDate.now().format(formatter)
}
