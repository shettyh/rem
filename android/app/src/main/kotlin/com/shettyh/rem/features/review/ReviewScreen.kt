package com.shettyh.rem.features.review

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Celebration
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.FormatSize
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PauseCircleOutline
import androidx.compose.material.icons.outlined.Timer
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.CardContentRenderer
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ffi.GradeIntervalsModel
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.LeechNoticeModel
import com.shettyh.rem.ffi.StudyViewModelData
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemMetricCard
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.components.RemToastHost
import com.shettyh.rem.ui.components.rememberRemToastState
import com.shettyh.rem.ui.theme.CardTextSize
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.launch
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Full-screen focused FSRS-7 review experience driven by [ReviewViewModel].
 *
 * Launch parameters (`deckId`, `customMode`, `customValue`) are persisted in `SavedStateHandle`.
 * Card content is rendered through [CardContentRenderer] (`services.cardRenderer`).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReviewScreen(
    onClose: () -> Unit,
    onEditCard: (deckId: String, cardId: String) -> Unit,
    modifier: Modifier = Modifier,
    deckId: String? = null,
    customMode: CustomStudyModeModel? = null,
    customValue: UInt? = null,
    reloadToken: Int = 0,
    onRenderLightbox: (
        @Composable (
            request: ReviewLightboxRequest,
            onDismiss: () -> Unit,
        ) -> Unit
    )? = null,
    services: RemAppServices = LocalRemAppServices.current,
    viewModel: ReviewViewModel = viewModel(
        factory = ReviewViewModel.factory(
            services = services,
            deckId = deckId,
            customMode = customMode,
            customValue = customValue,
        ),
    ),
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val preferences by services.appPreferences.preferences.collectAsStateWithLifecycle()
    val lifecycleOwner = LocalLifecycleOwner.current
    val haptics = LocalHapticFeedback.current
    val toastState = rememberRemToastState()
    val scope = rememberCoroutineScope()
    val rootFocusRequester = remember { FocusRequester() }

    // Auto-pause timer on ON_PAUSE; resume and reload edited card on ON_RESUME.
    DisposableEffect(lifecycleOwner, viewModel) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> viewModel.setLifecyclePaused(true)
                Lifecycle.Event.ON_RESUME -> {
                    viewModel.setLifecyclePaused(false)
                    if (viewModel.uiState.value.isEditingCard) {
                        viewModel.setEditingCard(false)
                        viewModel.reloadCurrent()
                    }
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // Reload current card whenever an external editor completes and bumps reloadToken.
    LaunchedEffect(reloadToken) {
        if (reloadToken > 0) {
            viewModel.setEditingCard(false)
            viewModel.reloadCurrent()
        }
    }

    // Bridge one-shot ViewModel toast events to RemToastHost.
    LaunchedEffect(uiState.toast?.id) {
        val event = uiState.toast ?: return@LaunchedEffect
        toastState.show(text = event.message, isError = event.isError)
        viewModel.consumeToast(event.id)
    }

    // Haptic celebration when session transitions to complete with > 0 reviewed cards.
    val isCompleteWithReviews = uiState.view != null &&
        uiState.view?.current == null &&
        (uiState.view?.reviewed ?: 0u) > 0u
    LaunchedEffect(isCompleteWithReviews) {
        if (isCompleteWithReviews) {
            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
        }
    }

    LaunchedEffect(Unit) {
        runCatching { rootFocusRequester.requestFocus() }
    }

    fun triggerReveal() {
        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        viewModel.reveal()
    }

    fun triggerGrade(grade: GradeModel) {
        haptics.performHapticFeedback(
            if (grade == GradeModel.Again) HapticFeedbackType.LongPress else HapticFeedbackType.TextHandleMove,
        )
        viewModel.grade(grade)
    }

    fun triggerUndo() {
        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        viewModel.undoLastGrade()
    }

    fun triggerAdvancePreview() {
        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        viewModel.advancePreview()
    }

    val colors = RemThemeTokens.colors
    var showOverflowMenu by remember { mutableStateOf(false) }

    Box(
        modifier = modifier
            .fillMaxSize()
            .focusRequester(rootFocusRequester)
            .focusable()
            .onPreviewKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                if (!uiState.areShortcutsEnabled) return@onPreviewKeyEvent false
                val view = uiState.view
                when {
                    event.key == Key.Escape -> {
                        onClose()
                        true
                    }

                    (event.isCtrlPressed || event.isMetaPressed) && event.key == Key.Z -> {
                        if (view?.canUndo == true) {
                            triggerUndo()
                            true
                        } else {
                            false
                        }
                    }

                    event.key == Key.Spacebar && view?.current != null -> {
                        if (!view.revealed) {
                            triggerReveal()
                            true
                        } else if (view.preview) {
                            triggerAdvancePreview()
                            true
                        } else {
                            false
                        }
                    }

                    (event.key == Key.One || event.key == Key.NumPad1) &&
                        view?.current != null && view.revealed && !view.preview -> {
                        triggerGrade(GradeModel.Again)
                        true
                    }

                    (event.key == Key.Two || event.key == Key.NumPad2) &&
                        view?.current != null && view.revealed && !view.preview -> {
                        triggerGrade(GradeModel.Hard)
                        true
                    }

                    (event.key == Key.Three || event.key == Key.NumPad3) &&
                        view?.current != null && view.revealed && !view.preview -> {
                        triggerGrade(GradeModel.Good)
                        true
                    }

                    (event.key == Key.Four || event.key == Key.NumPad4) &&
                        view?.current != null && view.revealed && !view.preview -> {
                        triggerGrade(GradeModel.Easy)
                        true
                    }

                    event.key == Key.S && !event.isCtrlPressed && !event.isMetaPressed &&
                        view?.current != null && !view.preview -> {
                        viewModel.suspendCurrent()
                        true
                    }

                    else -> false
                }
            }
            .testTag("review.root"),
    ) {
        Scaffold(
            containerColor = colors.bg,
            topBar = {
                Column {
                    TopAppBar(
                        navigationIcon = {
                            IconButton(
                                onClick = onClose,
                                modifier = Modifier.testTag("review.closeButton"),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.Close,
                                    contentDescription = "End study session",
                                )
                            }
                        },
                        title = {
                            val currentView = uiState.view
                            val titleText = currentView?.deckName
                                ?.takeIf { it.isNotBlank() }
                                ?.let(DeckTreeBuilder::leafName)
                                ?: "Study"
                            Column(
                                verticalArrangement = Arrangement.spacedBy(1.dp),
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    uiState.deckIcon?.takeIf { it.isNotBlank() }?.let { icon ->
                                        Text(text = icon, style = MaterialTheme.typography.titleSmall)
                                    }
                                    Text(
                                        text = titleText,
                                        style = MaterialTheme.typography.titleMedium,
                                        color = colors.text,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                                if (currentView?.current != null) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        Text(
                                            text = "${uiState.progressCurrentIndex} / ${uiState.progressTotal}",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = colors.muted,
                                            modifier = Modifier.testTag("review.counter"),
                                        )
                                        if (currentView.preview) {
                                            Text(
                                                text = "Preview",
                                                style = MaterialTheme.typography.labelSmall,
                                                color = colors.accent,
                                                modifier = Modifier.testTag("review.previewBadge"),
                                            )
                                        }
                                        if (currentView.showTimer) {
                                            Row(
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(3.dp),
                                                modifier = Modifier.testTag("review.timer"),
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Outlined.Timer,
                                                    contentDescription = null,
                                                    tint = if (uiState.isTimerPaused) colors.faint else colors.muted,
                                                    modifier = Modifier.size(12.dp),
                                                )
                                                Text(
                                                    text = formatElapsedTimer(uiState.cardElapsedSeconds),
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = if (uiState.isTimerPaused) colors.faint else colors.muted,
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        },
                        actions = {
                            if (uiState.view?.canUndo == true) {
                                IconButton(
                                    onClick = ::triggerUndo,
                                    enabled = uiState.areShortcutsEnabled,
                                    modifier = Modifier.testTag("review.undoButton"),
                                ) {
                                    Icon(
                                        imageVector = Icons.AutoMirrored.Outlined.Undo,
                                        contentDescription = "Undo last grade",
                                    )
                                }
                            }
                            if (uiState.view?.current != null) {
                                Box {
                                    IconButton(
                                        onClick = { showOverflowMenu = true },
                                        enabled = !uiState.isMutating,
                                        modifier = Modifier.testTag("review.menuButton"),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Outlined.MoreVert,
                                            contentDescription = "Card and session options",
                                        )
                                    }
                                    DropdownMenu(
                                        expanded = showOverflowMenu,
                                        onDismissRequest = { showOverflowMenu = false },
                                    ) {
                                        val activeCard = uiState.view?.current
                                        if (activeCard != null) {
                                            DropdownMenuItem(
                                                text = { Text("Edit Card") },
                                                leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                                                onClick = {
                                                    showOverflowMenu = false
                                                    viewModel.setEditingCard(true)
                                                    onEditCard(activeCard.deckId, activeCard.id)
                                                },
                                                modifier = Modifier.testTag("review.menu.editCard"),
                                            )
                                            DropdownMenuItem(
                                                text = { Text("Card Info") },
                                                leadingIcon = { Icon(Icons.Outlined.Info, contentDescription = null) },
                                                onClick = {
                                                    showOverflowMenu = false
                                                    viewModel.setShowCardInfo(true)
                                                },
                                                modifier = Modifier.testTag("review.menu.cardInfo"),
                                            )
                                        }
                                        CardTextSize.entries.forEach { size ->
                                            val selected = preferences.cardTextSize == size
                                            DropdownMenuItem(
                                                text = {
                                                    Text(
                                                        text = "Text Size: ${size.menuLabel}${if (selected) " ✓" else ""}",
                                                    )
                                                },
                                                leadingIcon = { Icon(Icons.Outlined.FormatSize, contentDescription = null) },
                                                onClick = {
                                                    showOverflowMenu = false
                                                    scope.launch {
                                                        services.appPreferences.setCardTextSize(size)
                                                    }
                                                },
                                            )
                                        }
                                        if (uiState.view?.preview != true) {
                                            DropdownMenuItem(
                                                text = { Text("Suspend Card") },
                                                leadingIcon = {
                                                    Icon(
                                                        imageVector = Icons.Outlined.PauseCircleOutline,
                                                        contentDescription = null,
                                                    )
                                                },
                                                onClick = {
                                                    showOverflowMenu = false
                                                    viewModel.suspendCurrent()
                                                },
                                                modifier = Modifier.testTag("review.menu.suspendCard"),
                                            )
                                        }
                                    }
                                }
                            }
                        },
                        colors = TopAppBarDefaults.topAppBarColors(
                            containerColor = colors.bg,
                        ),
                    )
                    if (uiState.view?.current != null) {
                        LinearProgressIndicator(
                            progress = { uiState.progressFraction.coerceIn(0f, 1f) },
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(3.dp)
                                .testTag("review.progressBar"),
                            color = colors.accent,
                            trackColor = colors.border,
                        )
                    }
                }
            },
            bottomBar = {
                val activeView = uiState.view
                if (activeView?.current != null) {
                    ReviewBottomDock(
                        view = activeView,
                        isMutating = uiState.isMutating,
                        onReveal = ::triggerReveal,
                        onGrade = ::triggerGrade,
                        onAdvancePreview = ::triggerAdvancePreview,
                    )
                }
            },
        ) { innerPadding ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding),
            ) {
                when {
                    uiState.isLoading -> {
                        Box(
                            modifier = Modifier.fillMaxSize(),
                            contentAlignment = Alignment.Center,
                        ) {
                            CircularProgressIndicator(color = colors.accent)
                        }
                    }

                    uiState.loadError != null -> {
                        RemReadableContainer(modifier = Modifier.fillMaxSize()) {
                            RemEmptyState(
                                icon = Icons.Outlined.ErrorOutline,
                                title = "Could not start session",
                                subtitle = uiState.loadError!!,
                                primaryActionLabel = "Done",
                                onPrimaryAction = onClose,
                            )
                        }
                    }

                    else -> {
                        val activeView = uiState.view ?: return@Box
                        val card = activeView.current
                        if (card != null) {
                            ReviewCardCanvas(
                                card = card,
                                view = activeView,
                                cardTextSize = preferences.cardTextSize,
                                leechNotice = uiState.activeLeechNotice,
                                cardRenderer = services.cardRenderer,
                                onDismissLeechNotice = viewModel::dismissLeechNotice,
                                onOpenLightbox = viewModel::openLightbox,
                            )
                        } else {
                            ReviewSessionComplete(
                                view = activeView,
                                passedCount = uiState.sessionPassedCount,
                                elapsedMs = max(
                                    0L,
                                    (uiState.sessionFinishedAtMs ?: uiState.sessionStartedAtMs) -
                                        uiState.sessionStartedAtMs,
                                ),
                                onDone = onClose,
                            )
                        }
                    }
                }
            }
        }

        // Toast overlay positioned cleanly above the bottom action dock.
        RemToastHost(
            state = toastState,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .navigationBarsPadding()
                .padding(bottom = if (uiState.view?.current != null) 96.dp else 16.dp),
        )
    }

    // Card Info & Provenance Bottom Sheet
    val infoCard = uiState.view?.current
    if (uiState.showCardInfo && infoCard != null) {
        CardProvenanceSheet(
            card = infoCard,
            deckName = uiState.view?.deckName,
            onDismiss = { viewModel.setShowCardInfo(false) },
        )
    }

    // Image Lightbox Overlay (pauses timer while visible)
    val lightbox = uiState.lightboxRequest
    if (lightbox != null) {
        if (onRenderLightbox != null) {
            onRenderLightbox(lightbox) { viewModel.closeLightbox() }
        } else {
            AlertDialog(
                onDismissRequest = { viewModel.closeLightbox() },
                title = { Text("Image Preview") },
                text = { Text("Asset ${lightbox.assetHash.take(12)}…") },
                confirmButton = {
                    TextButton(onClick = { viewModel.closeLightbox() }) {
                        Text("Close")
                    }
                },
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReviewCardCanvas(
    card: CardModel,
    view: StudyViewModelData,
    cardTextSize: CardTextSize,
    leechNotice: LeechNoticeModel?,
    cardRenderer: CardContentRenderer,
    onDismissLeechNotice: () -> Unit,
    onOpenLightbox: (assetHash: String, occlusionJson: String?, isRevealed: Boolean) -> Unit,
) {
    val colors = RemThemeTokens.colors
    val scrollState = rememberScrollState()

    LaunchedEffect(card.id) {
        scrollState.scrollTo(0)
    }

    RemReadableContainer(modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(scrollState)
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            AnimatedVisibility(visible = leechNotice != null) {
                val notice = leechNotice ?: return@AnimatedVisibility
                LeechNoticeBanner(
                    notice = notice,
                    onDismiss = onDismissLeechNotice,
                )
            }

            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("review.cardSurface"),
                shape = RoundedCornerShape(RemLayout.radiusLg),
                color = colors.surface,
                border = BorderStroke(1.dp, colors.border),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp, vertical = 22.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    // Front content
                    Box(modifier = Modifier.testTag("review.frontContent")) {
                        cardRenderer.Render(
                            markdown = card.front,
                            isRevealed = view.revealed,
                            clozeIndex = card.clozeIndex?.toInt(),
                            textScale = cardTextSize.textScale,
                            modifier = Modifier.fillMaxWidth(),
                            onOpenImageLightbox = onOpenLightbox,
                        )
                    }

                    // Revealed back + tags + provenance
                    if (view.revealed) {
                        if (card.back.isNotBlank()) {
                            HorizontalDivider(color = colors.border)
                            Box(modifier = Modifier.testTag("review.backContent")) {
                                cardRenderer.Render(
                                    markdown = card.back,
                                    isRevealed = true,
                                    clozeIndex = card.clozeIndex?.toInt(),
                                    textScale = cardTextSize.textScale,
                                    modifier = Modifier.fillMaxWidth(),
                                    onOpenImageLightbox = onOpenLightbox,
                                )
                            }
                        }

                        if (card.tags.isNotEmpty()) {
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                card.tags.forEach { tag ->
                                    Surface(
                                        shape = RoundedCornerShape(6.dp),
                                        color = colors.surfaceInset,
                                    ) {
                                        Text(
                                            text = "#$tag",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = colors.muted,
                                            modifier = Modifier.padding(horizontal = 7.dp, vertical = 3.dp),
                                        )
                                    }
                                }
                            }
                        }

                        if (card.hasProvenance) {
                            CardProvenanceDisclosure(card = card)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun LeechNoticeBanner(
    notice: LeechNoticeModel,
    onDismiss: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val text = when (notice) {
        LeechNoticeModel.Tagged -> "Marked as leech — tagged for extra review."
        LeechNoticeModel.Suspended -> "Marked as leech — card has been suspended."
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .semantics { liveRegion = LiveRegionMode.Polite }
            .testTag("review.leechBanner"),
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.hardBg,
        border = BorderStroke(1.dp, colors.hard.copy(alpha = 0.4f)),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Outlined.WarningAmber,
                contentDescription = null,
                tint = colors.hard,
                modifier = Modifier.size(18.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = text,
                style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
                color = colors.hard,
                modifier = Modifier.weight(1f),
            )
            TextButton(
                onClick = onDismiss,
                modifier = Modifier.testTag("review.leechDismiss"),
            ) {
                Text("Dismiss", color = colors.hard)
            }
        }
    }
}

@Composable
private fun ReviewBottomDock(
    view: StudyViewModelData,
    isMutating: Boolean,
    onReveal: () -> Unit,
    onGrade: (GradeModel) -> Unit,
    onAdvancePreview: () -> Unit,
) {
    val colors = RemThemeTokens.colors

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = colors.bg,
        border = BorderStroke(1.dp, colors.border),
    ) {
        RemReadableContainer(
            modifier = Modifier
                .navigationBarsPadding()
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            when {
                !view.revealed -> {
                    Button(
                        onClick = onReveal,
                        enabled = !isMutating,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(52.dp)
                            .testTag("review.showAnswerButton"),
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.onAccent,
                        ),
                    ) {
                        Text(
                            text = "Show Answer",
                            style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                        )
                    }
                }

                view.preview -> {
                    Button(
                        onClick = onAdvancePreview,
                        enabled = !isMutating,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(52.dp)
                            .testTag("review.advancePreviewButton"),
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.onAccent,
                        ),
                    ) {
                        Text(
                            text = if (view.remaining <= 1u) "Finish Preview" else "Next Card",
                            style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                        )
                    }
                }

                else -> {
                    GradeButtonBar(
                        intervals = view.intervals,
                        enabled = !isMutating,
                        onGrade = onGrade,
                    )
                }
            }
        }
    }
}

@Composable
private fun GradeButtonBar(
    intervals: GradeIntervalsModel?,
    enabled: Boolean,
    onGrade: (GradeModel) -> Unit,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("review.gradeBar"),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        GradeActionButton(
            label = "Again",
            interval = intervals?.again,
            contentColor = colors.again,
            containerColor = colors.againBg,
            enabled = enabled,
            onClick = { onGrade(GradeModel.Again) },
            modifier = Modifier
                .weight(1f)
                .testTag("review.grade.Again"),
        )
        GradeActionButton(
            label = "Hard",
            interval = intervals?.hard,
            contentColor = colors.hard,
            containerColor = colors.hardBg,
            enabled = enabled,
            onClick = { onGrade(GradeModel.Hard) },
            modifier = Modifier
                .weight(1f)
                .testTag("review.grade.Hard"),
        )
        GradeActionButton(
            label = "Good",
            interval = intervals?.good,
            contentColor = colors.good,
            containerColor = colors.goodBg,
            enabled = enabled,
            onClick = { onGrade(GradeModel.Good) },
            modifier = Modifier
                .weight(1f)
                .testTag("review.grade.Good"),
        )
        GradeActionButton(
            label = "Easy",
            interval = intervals?.easy,
            contentColor = colors.easy,
            containerColor = colors.easyBg,
            enabled = enabled,
            onClick = { onGrade(GradeModel.Easy) },
            modifier = Modifier
                .weight(1f)
                .testTag("review.grade.Easy"),
        )
    }
}

@Composable
private fun GradeActionButton(
    label: String,
    interval: String?,
    contentColor: Color,
    containerColor: Color,
    enabled: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier
            .height(58.dp)
            .semantics {
                contentDescription = if (interval != null) "$label, next review in $interval" else label
            },
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = containerColor,
        border = BorderStroke(1.dp, contentColor.copy(alpha = 0.30f)),
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 4.dp, vertical = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelLarge,
                color = contentColor,
                maxLines = 1,
            )
            if (!interval.isNullOrBlank()) {
                Spacer(modifier = Modifier.height(2.dp))
                Text(
                    text = interval,
                    style = MaterialTheme.typography.labelSmall,
                    color = contentColor.copy(alpha = 0.85f),
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun ReviewSessionComplete(
    view: StudyViewModelData,
    passedCount: UInt,
    elapsedMs: Long,
    onDone: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val reviewed = view.reviewed
    val passPercent = if (reviewed > 0u) {
        ((passedCount.toDouble() / reviewed.toDouble()) * 100.0).roundToInt().coerceIn(0, 100)
    } else {
        null
    }

    RemReadableContainer(
        maxWidth = 520.dp,
        modifier = Modifier.fillMaxSize(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 24.dp, vertical = 32.dp)
                .testTag("review.sessionComplete"),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Icon(
                imageVector = Icons.Outlined.Celebration,
                contentDescription = null,
                tint = colors.good,
                modifier = Modifier.size(56.dp),
            )
            Spacer(modifier = Modifier.height(16.dp))
            Text(
                text = when {
                    view.preview -> "Preview Complete"
                    reviewed > 0u -> "Session Complete"
                    else -> "All caught up"
                },
                style = MaterialTheme.typography.headlineMedium,
                color = colors.text,
                textAlign = TextAlign.Center,
            )
            Spacer(modifier = Modifier.height(8.dp))
            Text(
                text = when {
                    view.preview -> "You previewed all new cards in this queue without modifying schedules."
                    reviewed > 0u -> "Great work! Your FSRS-7 review schedule has been updated."
                    else -> "There are no due cards remaining in this queue."
                },
                style = MaterialTheme.typography.bodyMedium,
                color = colors.muted,
                textAlign = TextAlign.Center,
            )

            if (reviewed > 0u && !view.preview) {
                Spacer(modifier = Modifier.height(24.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    RemMetricCard(
                        label = "Reviewed",
                        value = reviewed.toString(),
                        modifier = Modifier
                            .weight(1f)
                            .testTag("review.complete.reviewed"),
                    )
                    RemMetricCard(
                        label = "Pass rate",
                        value = passPercent?.let { "$it%" } ?: "—",
                        modifier = Modifier
                            .weight(1f)
                            .testTag("review.complete.passRate"),
                    )
                    RemMetricCard(
                        label = "Time",
                        value = formatSessionDuration(elapsedMs),
                        modifier = Modifier
                            .weight(1f)
                            .testTag("review.complete.elapsed"),
                    )
                }
            }

            Spacer(modifier = Modifier.height(28.dp))
            Button(
                onClick = onDone,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(48.dp)
                    .testTag("review.complete.doneButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.accent,
                    contentColor = colors.onAccent,
                ),
            ) {
                Text(
                    text = "Done",
                    style = MaterialTheme.typography.labelLarge,
                )
            }
        }
    }
}

internal fun formatElapsedTimer(totalSeconds: Int): String {
    val clamped = totalSeconds.coerceAtLeast(0)
    val minutes = clamped / 60
    val seconds = clamped % 60
    return if (minutes > 0) {
        "%d:%02d".format(minutes, seconds)
    } else {
        "${seconds}s"
    }
}

internal fun formatSessionDuration(elapsedMs: Long): String {
    val totalSeconds = (elapsedMs / 1_000L).toInt().coerceAtLeast(0)
    if (totalSeconds < 60) return "${totalSeconds}s"
    val minutes = totalSeconds / 60
    val remainder = totalSeconds % 60
    return if (remainder == 0) "${minutes}m" else "${minutes}m ${remainder}s"
}
