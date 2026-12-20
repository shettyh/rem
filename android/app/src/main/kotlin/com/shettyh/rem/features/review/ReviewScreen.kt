package com.shettyh.rem.features.review

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.FormatSize
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PauseCircleOutline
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
import androidx.compose.ui.draw.clip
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
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.CardContentRenderer
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.features.capture.OcclusionCodec
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ffi.GradeIntervalsModel
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.LeechNoticeModel
import com.shettyh.rem.ffi.StudyViewModelData
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemMetricCard
import com.shettyh.rem.ui.components.RemPillBadge
import com.shettyh.rem.ui.components.RemPillTone
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.components.RemToastHost
import com.shettyh.rem.ui.components.rememberRemToastState
import com.shettyh.rem.ui.theme.CardTextSize
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums
import kotlinx.coroutines.launch
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Full-screen focused Quiet Paper FSRS-7 review experience driven by [ReviewViewModel].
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
                                        style = MaterialTheme.typography.titleMedium.copy(
                                            fontWeight = FontWeight.SemiBold,
                                        ),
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
                                            style = MaterialTheme.typography.labelSmall
                                                .copy(fontWeight = FontWeight.SemiBold)
                                                .tabularNums(),
                                            color = colors.muted,
                                            modifier = Modifier.testTag("review.counter"),
                                        )
                                        if (currentView.preview) {
                                            RemPillBadge(
                                                text = "Preview",
                                                tone = RemPillTone.Accent,
                                                modifier = Modifier.testTag("review.previewBadge"),
                                            )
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
                                        containerColor = colors.surface,
                                    ) {
                                        val activeCard = uiState.view?.current
                                        if (activeCard != null) {
                                            DropdownMenuItem(
                                                text = { Text("Edit Card", color = colors.text) },
                                                leadingIcon = {
                                                    Icon(
                                                        imageVector = Icons.Outlined.Edit,
                                                        contentDescription = null,
                                                        tint = colors.muted,
                                                    )
                                                },
                                                onClick = {
                                                    showOverflowMenu = false
                                                    viewModel.setEditingCard(true)
                                                    onEditCard(activeCard.deckId, activeCard.id)
                                                },
                                                modifier = Modifier.testTag("review.menu.editCard"),
                                            )
                                            DropdownMenuItem(
                                                text = { Text("Card Info", color = colors.text) },
                                                leadingIcon = {
                                                    Icon(
                                                        imageVector = Icons.Outlined.Info,
                                                        contentDescription = null,
                                                        tint = colors.muted,
                                                    )
                                                },
                                                onClick = {
                                                    showOverflowMenu = false
                                                    viewModel.setShowCardInfo(true)
                                                },
                                                modifier = Modifier.testTag("review.menu.cardInfo"),
                                            )
                                        }
                                        HorizontalDivider(
                                            thickness = RemLayout.hairline,
                                            color = colors.border,
                                            modifier = Modifier.padding(vertical = 4.dp),
                                        )
                                        CompactTextSizeMenuRow(
                                            selected = preferences.cardTextSize,
                                            onSelect = { size ->
                                                showOverflowMenu = false
                                                scope.launch {
                                                    services.appPreferences.setCardTextSize(size)
                                                }
                                            },
                                        )
                                        if (uiState.view?.preview != true) {
                                            HorizontalDivider(
                                                thickness = RemLayout.hairline,
                                                color = colors.border,
                                                modifier = Modifier.padding(vertical = 4.dp),
                                            )
                                            DropdownMenuItem(
                                                text = { Text("Suspend Card", color = colors.text) },
                                                leadingIcon = {
                                                    Icon(
                                                        imageVector = Icons.Outlined.PauseCircleOutline,
                                                        contentDescription = null,
                                                        tint = colors.muted,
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
                            titleContentColor = colors.text,
                            navigationIconContentColor = colors.text,
                            actionIconContentColor = colors.text,
                        ),
                    )
                    if (uiState.view?.current != null) {
                        LinearProgressIndicator(
                            progress = { uiState.progressFraction.coerceIn(0f, 1f) },
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(2.5.dp)
                                .testTag("review.progressBar"),
                            color = colors.accent,
                            trackColor = colors.border.copy(alpha = 0.65f),
                        )
                    }
                }
            },
            // Scaffold positions feedback above the measured dock, including scaled grade rows.
            snackbarHost = { RemToastHost(state = toastState) },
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
                                cardElapsedSeconds = uiState.cardElapsedSeconds,
                                isTimerPaused = uiState.isTimerPaused,
                                isMutating = uiState.isMutating,
                                leechNotice = uiState.activeLeechNotice,
                                cardRenderer = services.cardRenderer,
                                onReveal = ::triggerReveal,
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

/**
 * Single compact `S / M / L` selector row inside the Review overflow menu
 * (replacing 3 verbose separate text-size menu rows).
 */
@Composable
private fun CompactTextSizeMenuRow(
    selected: CardTextSize,
    onSelect: (CardTextSize) -> Unit,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .testTag("review.menu.textSizeRow"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = Icons.Outlined.FormatSize,
            contentDescription = null,
            tint = colors.muted,
            modifier = Modifier.size(20.dp),
        )
        Text(
            text = "Text",
            style = MaterialTheme.typography.bodyMedium,
            color = colors.text,
            modifier = Modifier.weight(1f),
        )
        Surface(
            shape = RoundedCornerShape(RemLayout.radiusSm),
            color = colors.bgInset,
            border = BorderStroke(RemLayout.hairline, colors.border),
        ) {
            Row(
                modifier = Modifier.padding(2.dp),
                horizontalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                CardTextSize.entries.forEach { size ->
                    val isSelected = size == selected
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .background(if (isSelected) colors.accent else Color.Transparent)
                            .clickable(
                                role = Role.RadioButton,
                                onClick = { onSelect(size) },
                            )
                            .semantics {
                                this.selected = isSelected
                                contentDescription = "Text size ${size.menuLabel}"
                            }
                            .padding(horizontal = 10.dp, vertical = 5.dp)
                            .testTag("review.menu.textSize.${size.key}"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = size.shortLabel,
                            style = MaterialTheme.typography.labelMedium.copy(
                                fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Medium,
                            ),
                            color = if (isSelected) colors.onAccent else colors.muted,
                        )
                    }
                }
            }
        }
    }
}

internal data class ReviewEyebrowSpec(
    val kindLabel: String,
    val indexSuffix: String?,
    val stateSuffix: String?,
    val isLearningState: Boolean,
) {
    val fullText: String
        get() = buildString {
            append(kindLabel)
            if (indexSuffix != null) {
                append(' ')
                append(indexSuffix)
            }
            if (stateSuffix != null) {
                append(' ')
                append(stateSuffix)
            }
        }
}

internal fun buildReviewEyebrowSpec(card: CardModel): ReviewEyebrowSpec {
    val isOcclusion = OcclusionCodec.hasImageOcclusion(card.front)
    val clozeIdx = card.clozeIndex
    val kindLabel = when {
        clozeIdx != null && isOcclusion -> "IMAGE OCCLUSION"
        clozeIdx != null -> "CLOZE"
        isOcclusion -> "IMAGE OCCLUSION"
        else -> "QUESTION"
    }
    val indexSuffix = clozeIdx?.let { idx ->
        if (isOcclusion) "· #$idx" else "· c$idx"
    }
    val (stateSuffix, isLearning) = when (card.state.toInt()) {
        0 -> "· NEW" to false
        1, 3 -> "· LEARNING" to true
        else -> null to false
    }
    return ReviewEyebrowSpec(
        kindLabel = kindLabel,
        indexSuffix = indexSuffix,
        stateSuffix = stateSuffix,
        isLearningState = isLearning,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReviewCardCanvas(
    card: CardModel,
    view: StudyViewModelData,
    cardTextSize: CardTextSize,
    cardElapsedSeconds: Int,
    isTimerPaused: Boolean,
    isMutating: Boolean,
    leechNotice: LeechNoticeModel?,
    cardRenderer: CardContentRenderer,
    onReveal: () -> Unit,
    onDismissLeechNotice: () -> Unit,
    onOpenLightbox: (assetHash: String, occlusionJson: String?, isRevealed: Boolean) -> Unit,
) {
    val colors = RemThemeTokens.colors
    val scrollState = rememberScrollState()
    val isCloze = card.clozeIndex != null
    val hasBack = card.back.isNotBlank()

    LaunchedEffect(card.id) {
        scrollState.scrollTo(0)
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .pointerInput(view.revealed, isMutating) {
                detectTapGestures {
                    if (!view.revealed && !isMutating) {
                        onReveal()
                    }
                }
            }
            .semantics(mergeDescendants = false) {
                if (!view.revealed && !isMutating) {
                    onClick(label = "Show answer") {
                        onReveal()
                        true
                    }
                }
            }
            .testTag("review.cardSurface"),
    ) {
        val viewportHeight = maxHeight

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(scrollState),
        ) {
            RemReadableContainer(
                maxWidth = RemLayout.readingMeasure,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = viewportHeight)
                        .padding(horizontal = 22.dp)
                        .padding(
                            top = if (view.revealed) 20.dp else 28.dp,
                            bottom = if (view.revealed) 28.dp else 44.dp,
                        ),
                    verticalArrangement = if (view.revealed) {
                        Arrangement.spacedBy(14.dp, Alignment.Top)
                    } else {
                        Arrangement.spacedBy(14.dp, Alignment.CenterVertically)
                    },
                ) {
                    AnimatedVisibility(visible = leechNotice != null) {
                        val notice = leechNotice ?: return@AnimatedVisibility
                        LeechNoticeBanner(
                            notice = notice,
                            onDismiss = onDismissLeechNotice,
                        )
                    }

                    ReviewQuestionEyebrow(
                        card = card,
                        isPrimary = !view.revealed || isCloze,
                        showTimer = view.showTimer,
                        elapsedSeconds = cardElapsedSeconds,
                        isTimerPaused = isTimerPaused,
                    )

                    // Front content (borderless directly on Quiet Paper bg)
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
                        if (!isCloze || hasBack) {
                            HorizontalDivider(
                                thickness = RemLayout.hairline,
                                color = colors.border,
                                modifier = Modifier.padding(vertical = 4.dp),
                            )

                            Text(
                                text = if (isCloze) "EXTRA" else "ANSWER",
                                style = MaterialTheme.typography.labelMedium.copy(
                                    fontWeight = FontWeight.Bold,
                                    letterSpacing = 0.9.sp,
                                ),
                                color = if (isCloze) colors.muted else colors.text,
                                modifier = Modifier.testTag("review.answerEyebrow"),
                            )

                            Box(modifier = Modifier.testTag("review.backContent")) {
                                cardRenderer.Render(
                                    markdown = card.back.ifBlank { "_No answer recorded_" },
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
                                modifier = Modifier.padding(top = 4.dp),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                card.tags.forEach { tag ->
                                    Surface(
                                        shape = CircleShape,
                                        color = colors.bgInset,
                                        border = BorderStroke(
                                            RemLayout.hairline,
                                            colors.border.copy(alpha = 0.8f),
                                        ),
                                    ) {
                                        Text(
                                            text = "#$tag",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = colors.muted,
                                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                                        )
                                    }
                                }
                            }
                        }

                        if (card.hasProvenance) {
                            CardProvenanceDisclosure(
                                card = card,
                                modifier = Modifier.padding(top = 4.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ReviewQuestionEyebrow(
    card: CardModel,
    isPrimary: Boolean,
    showTimer: Boolean,
    elapsedSeconds: Int,
    isTimerPaused: Boolean,
) {
    val colors = RemThemeTokens.colors
    val spec = remember(card.id, card.front, card.clozeIndex, card.state) {
        buildReviewEyebrowSpec(card)
    }
    val eyebrowText = remember(spec, colors, isPrimary) {
        buildAnnotatedString {
            withStyle(SpanStyle(color = if (isPrimary) colors.text else colors.muted, letterSpacing = 0.9.sp)) {
                append(spec.kindLabel)
            }
            if (spec.indexSuffix != null) {
                append(' ')
                withStyle(
                    SpanStyle(
                        color = colors.accent,
                        fontFamily = FontFamily.Monospace,
                    ),
                ) {
                    append(spec.indexSuffix)
                }
            }
            if (spec.stateSuffix != null) {
                append(' ')
                withStyle(
                    SpanStyle(
                        color = if (spec.isLearningState) colors.hard else colors.accent,
                        letterSpacing = 0.7.sp,
                    ),
                ) {
                    append(spec.stateSuffix)
                }
            }
        }
    }

    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = eyebrowText,
            style = (if (isPrimary) MaterialTheme.typography.labelMedium else MaterialTheme.typography.labelSmall).copy(
                fontWeight = FontWeight.Bold,
            ),
            modifier = Modifier
                .weight(1f)
                .testTag("review.eyebrow"),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )

        if (showTimer) {
            Text(
                text = formatElapsedTimer(elapsedSeconds),
                style = MaterialTheme.typography.labelSmall
                    .copy(fontWeight = FontWeight.SemiBold)
                    .tabularNums(),
                color = if (isTimerPaused) colors.faint else colors.muted,
                modifier = Modifier
                    .semantics { contentDescription = "Elapsed answer time" }
                    .testTag("review.timer"),
            )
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
        border = BorderStroke(RemLayout.hairline, colors.hard.copy(alpha = 0.35f)),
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
    val isSingleAction = !view.revealed || view.preview

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.bg),
    ) {
        val isWideScreen = maxWidth >= 600.dp
        // Reserve four em per grade plus internal padding. The row loses 28dp to the
        // dock, 14dp to the bar and 18dp to the three gaps between actions.
        val labelSize = MaterialTheme.typography.labelLarge.fontSize
        val gradeWidth = with(LocalDensity.current) { labelSize.toDp() * 4 + 8.dp }
        val stackGrades = maxWidth - 60.dp < gradeWidth * 4
        val dockMaxWidth = if (isSingleAction && isWideScreen) {
            RemLayout.compactActionMaxWidth
        } else {
            RemLayout.readingMeasure
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 14.dp, vertical = 10.dp),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                modifier = Modifier
                    .widthIn(max = dockMaxWidth)
                    .fillMaxWidth(),
                contentAlignment = Alignment.Center,
            ) {
                when {
                    !view.revealed -> {
                        Button(
                            onClick = onReveal,
                            enabled = !isMutating,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 54.dp)
                                .testTag("review.showAnswerButton"),
                            shape = CircleShape,
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.accent,
                                contentColor = colors.onAccent,
                            ),
                        ) {
                            Text(
                                text = "Show Answer",
                                style = MaterialTheme.typography.titleMedium.copy(
                                    fontWeight = FontWeight.SemiBold,
                                ),
                            )
                        }
                    }

                    view.preview -> {
                        Button(
                            onClick = onAdvancePreview,
                            enabled = !isMutating,
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(50.dp)
                                .testTag("review.advancePreviewButton"),
                            shape = CircleShape,
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.accent,
                                contentColor = colors.onAccent,
                            ),
                        ) {
                            Text(
                                text = if (view.remaining <= 1u) "Finish Preview" else "Next Card",
                                style = MaterialTheme.typography.titleMedium.copy(
                                    fontWeight = FontWeight.SemiBold,
                                ),
                            )
                        }
                    }

                    else -> {
                        GradeButtonBar(
                            intervals = view.intervals,
                            stackGrades = stackGrades,
                            enabled = !isMutating,
                            onGrade = onGrade,
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun GradeButtonBar(
    stackGrades: Boolean,
    intervals: GradeIntervalsModel?,
    enabled: Boolean,
    onGrade: (GradeModel) -> Unit,
) {
    val colors = RemThemeTokens.colors
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("review.gradeBar"),
        shape = RoundedCornerShape(22.dp),
        color = colors.surface,
        tonalElevation = 0.dp,
        shadowElevation = if (colors.isDark) 4.dp else 2.dp,
        border = BorderStroke(
            width = RemLayout.hairline,
            color = colors.borderStrong.copy(alpha = if (colors.isDark) 0.55f else 0.75f),
        ),
    ) {
        FlowRow(
            maxItemsInEachRow = if (stackGrades) 2 else 4,
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(7.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            GradeActionButton(
                label = "Again",
                interval = intervals?.again,
                contentColor = colors.again,
                containerColor = colors.againBg,
                emphasized = false,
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
                emphasized = false,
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
                emphasized = true,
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
                emphasized = false,
                enabled = enabled,
                onClick = { onGrade(GradeModel.Easy) },
                modifier = Modifier
                    .weight(1f)
                    .testTag("review.grade.Easy"),
            )
        }
    }
}

@Composable
private fun GradeActionButton(
    label: String,
    interval: String?,
    contentColor: Color,
    containerColor: Color,
    emphasized: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val fillColor = if (emphasized) {
        containerColor
    } else {
        containerColor.copy(alpha = containerColor.alpha * 0.45f)
    }
    val borderStroke = if (emphasized) {
        BorderStroke(1.dp, contentColor.copy(alpha = 0.40f))
    } else {
        BorderStroke(RemLayout.hairline, contentColor.copy(alpha = 0.18f))
    }

    Surface(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier
            .heightIn(min = 56.dp)
            .semantics {
                contentDescription = if (interval != null) "$label, next review in $interval" else label
            },
        shape = RoundedCornerShape(16.dp),
        color = fillColor,
        border = borderStroke,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 4.dp, vertical = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelLarge.copy(
                    fontWeight = if (emphasized) FontWeight.Bold else FontWeight.SemiBold,
                ),
                color = contentColor,
                maxLines = 1,
                softWrap = false,
            )
            if (!interval.isNullOrBlank()) {
                Spacer(modifier = Modifier.height(2.dp))
                Text(
                    text = interval,
                    style = MaterialTheme.typography.labelSmall
                        .copy(fontFamily = FontFamily.Monospace)
                        .tabularNums(),
                    color = contentColor,
                    maxLines = 1,
                    softWrap = false,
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
        maxWidth = 500.dp,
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
            Box(
                modifier = Modifier
                    .size(60.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .background(colors.goodBg),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Outlined.Check,
                    contentDescription = null,
                    tint = colors.good,
                    modifier = Modifier.size(30.dp),
                )
            }
            Spacer(modifier = Modifier.height(18.dp))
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
                    .widthIn(max = 260.dp)
                    .fillMaxWidth()
                    .height(48.dp)
                    .testTag("review.complete.doneButton"),
                shape = CircleShape,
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
    return "%d:%02d".format(minutes, seconds)
}

internal fun formatSessionDuration(elapsedMs: Long): String {
    val totalSeconds = (elapsedMs / 1_000L).toInt().coerceAtLeast(0)
    if (totalSeconds < 60) return "${totalSeconds}s"
    val minutes = totalSeconds / 60
    val remainder = totalSeconds % 60
    return if (remainder == 0) "${minutes}m" else "${minutes}m ${remainder}s"
}
