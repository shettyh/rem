package com.shettyh.rem.features.capture

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.FormatListBulleted
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Audiotrack
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Code
import androidx.compose.material.icons.outlined.Crop
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FormatBold
import androidx.compose.material.icons.outlined.FormatItalic
import androidx.compose.material.icons.outlined.Functions
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.PauseCircleOutline
import androidx.compose.material.icons.outlined.Title
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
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
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.CardContentRenderer
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ui.components.RemCardSurface
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemPillBadge
import com.shettyh.rem.ui.components.RemPillTone
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.components.RemToastHost
import com.shettyh.rem.ui.components.rememberRemToastState
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums

/**
 * Quiet Paper Quick Capture & Card Editor screen (create & edit cards, cloze notes,
 * media attachments, and in-app Image Occlusion masks).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuickCaptureScreen(
    initialDeckId: String? = null,
    editingCardId: String? = null,
    onDismiss: () -> Unit,
    onCardSaved: () -> Unit = {},
    modifier: Modifier = Modifier,
    viewModel: CardEditorViewModel? = null,
    cardRenderer: CardContentRenderer? = null,
) {
    val services = LocalRemAppServices.current
    val resolvedRenderer = cardRenderer ?: services.cardRenderer
    val resolvedViewModel = viewModel ?: viewModel(
        key = "capture_${editingCardId ?: "new"}_${initialDeckId ?: "default"}",
        factory = CardEditorViewModel.factory(
            engine = services.engine,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            appPreferences = services.appPreferences,
            initialDeckId = initialDeckId,
            editingCardId = editingCardId,
        ),
    )

    val uiState by resolvedViewModel.uiState.collectAsState()
    val colors = RemThemeTokens.colors
    val cardTextSize = RemThemeTokens.cardTextSize
    val context = LocalContext.current
    val toastState = rememberRemToastState()

    var showDeckPicker by remember { mutableStateOf(false) }
    var showCreateDeckDialog by remember { mutableStateOf(false) }
    var newDeckName by remember { mutableStateOf("") }

    // Keep cursor/selection state synchronized with ViewModel string fields
    var frontValue by remember { mutableStateOf(TextFieldValue(uiState.front)) }
    var backValue by remember { mutableStateOf(TextFieldValue(uiState.back)) }

    LaunchedEffect(uiState.front) {
        if (frontValue.text != uiState.front) {
            frontValue = TextFieldValue(
                text = uiState.front,
                selection = TextRange(uiState.front.length),
            )
        }
    }
    LaunchedEffect(uiState.back) {
        if (backValue.text != uiState.back) {
            backValue = TextFieldValue(
                text = uiState.back,
                selection = TextRange(uiState.back.length),
            )
        }
    }

    LaunchedEffect(uiState.toastMessage) {
        val message = uiState.toastMessage ?: return@LaunchedEffect
        toastState.show(message, isError = uiState.toastIsError)
        resolvedViewModel.clearToast()
    }

    val photoPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri != null) {
            resolvedViewModel.attachPickedImageUri(context, uri, uiState.activeField)
        }
    }

    val occlusionPhotoLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri != null) {
            resolvedViewModel.startOcclusionFromPickedImageUri(context, uri)
        }
    }

    val audioPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            resolvedViewModel.attachPickedAudioUri(context, uri, uiState.activeField)
        }
    }

    BackHandler {
        if (uiState.isOcclusionEditorOpen) {
            resolvedViewModel.cancelOcclusionEditor()
        } else {
            resolvedViewModel.requestDismiss(onDismiss)
        }
    }

    // Full-screen in-app Image Occlusion Mask Editor overlay
    val occlusionSnapshot = uiState.occlusionEditorSnapshot
    if (occlusionSnapshot != null) {
        OcclusionEditorScreen(
            snapshot = occlusionSnapshot,
            engine = services.engine,
            onUpdateSnapshot = resolvedViewModel::updateOcclusionEditorSnapshot,
            onCommit = resolvedViewModel::commitOcclusionEditor,
            onCancel = resolvedViewModel::cancelOcclusionEditor,
            modifier = modifier,
        )
        return
    }

    val visualTransformation = remember(colors) { MarkdownSyntaxVisualTransformation(colors) }

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        val isExpandedWidth = maxWidth >= 840.dp
        LaunchedEffect(isExpandedWidth) {
            resolvedViewModel.adaptPreviewModeForWidth(isExpandedWidth)
        }

        Scaffold(
            modifier = Modifier
                .fillMaxSize()
                .testTag("capture.screen"),
            containerColor = colors.bg,
            topBar = {
                Column {
                    TopAppBar(
                        colors = TopAppBarDefaults.topAppBarColors(
                            containerColor = colors.bg,
                            titleContentColor = colors.text,
                            navigationIconContentColor = colors.text,
                            actionIconContentColor = colors.text,
                        ),
                        navigationIcon = {
                            IconButton(
                                onClick = { resolvedViewModel.requestDismiss(onDismiss) },
                                modifier = Modifier.testTag("capture.closeButton"),
                            ) {
                                Icon(Icons.Outlined.Close, contentDescription = "Close editor")
                            }
                        },
                        title = {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(
                                    text = if (uiState.isEditing) "Edit Card" else "New Card",
                                    style = MaterialTheme.typography.titleMedium.copy(
                                        fontWeight = FontWeight.SemiBold,
                                    ),
                                    color = colors.text,
                                )
                                if (uiState.sessionSavedCount > 0) {
                                    RemPillBadge(
                                        text = "${uiState.sessionSavedCount} saved",
                                        tone = RemPillTone.Accent,
                                    )
                                }
                            }
                        },
                        actions = {
                            val inPreview = uiState.previewMode != CardEditorPreviewMode.Write
                            TextButton(
                                onClick = { resolvedViewModel.togglePreview(isExpandedWidth) },
                                modifier = Modifier.testTag("capture.previewToggle"),
                            ) {
                                Icon(
                                    imageVector = if (inPreview) Icons.Outlined.Edit else Icons.Outlined.Visibility,
                                    contentDescription = null,
                                    tint = if (inPreview) colors.accent else colors.text,
                                    modifier = Modifier.size(18.dp),
                                )
                                Spacer(modifier = Modifier.width(4.dp))
                                Text(
                                    text = when {
                                        isExpandedWidth && uiState.previewMode == CardEditorPreviewMode.Split -> "Hide Preview"
                                        isExpandedWidth -> "Live Preview"
                                        uiState.previewMode == CardEditorPreviewMode.Preview -> "Write"
                                        else -> "Preview"
                                    },
                                    color = if (inPreview) colors.accent else colors.text,
                                )
                            }
                            Button(
                                onClick = {
                                    resolvedViewModel.save(addAnother = false) { outcome ->
                                        if (outcome == CardEditorSaveOutcome.Dismiss) {
                                            onCardSaved()
                                            onDismiss()
                                        }
                                    }
                                },
                                enabled = uiState.canSave,
                                shape = CircleShape,
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = colors.accent,
                                    contentColor = colors.onAccent,
                                ),
                                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
                                modifier = Modifier
                                    .padding(end = 8.dp)
                                    .testTag("capture.saveButton"),
                            ) {
                                if (uiState.isSaving) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(16.dp),
                                        strokeWidth = 2.dp,
                                        color = colors.onAccent,
                                    )
                                } else {
                                    Text("Save", fontWeight = FontWeight.SemiBold)
                                }
                            }
                        },
                    )
                    HorizontalDivider(
                        thickness = RemLayout.hairline,
                        color = colors.border.copy(alpha = 0.7f),
                    )
                }
            },
            bottomBar = {
                if (uiState.previewMode != CardEditorPreviewMode.Preview) {
                    CaptureFormattingBar(
                        nextClozeIndex = uiState.nextClozeIndex,
                        canInsertCloze = uiState.canInsertCloze,
                        isOcclusionNote = uiState.isOcclusionNote,
                        isProcessingMedia = uiState.isProcessingMedia,
                        onFormatAction = { action ->
                            val targetBack = uiState.activeField == CardEditorField.Back || uiState.isOcclusionNote
                            if (targetBack) {
                                val next = MarkdownEditorFormatting.applyAction(
                                    value = backValue,
                                    action = action,
                                    clozeIndex = uiState.nextClozeIndex,
                                )
                                backValue = next
                                resolvedViewModel.onBackChanged(next.text)
                            } else {
                                val next = MarkdownEditorFormatting.applyAction(
                                    value = frontValue,
                                    action = action,
                                    clozeIndex = uiState.nextClozeIndex,
                                )
                                frontValue = next
                                resolvedViewModel.onFrontChanged(next.text)
                            }
                        },
                        onPickPhoto = {
                            photoPickerLauncher.launch(
                                PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                            )
                        },
                        onPickAudio = {
                            audioPickerLauncher.launch(arrayOf("audio/*"))
                        },
                        onImageOcclusion = {
                            if (uiState.isOcclusionNote) {
                                resolvedViewModel.openExistingOcclusionEditor()
                            } else {
                                occlusionPhotoLauncher.launch(
                                    PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                                )
                            }
                        },
                    )
                }
            },
        ) { innerPadding ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding),
            ) {
                when (uiState.previewMode) {
                    CardEditorPreviewMode.Write -> {
                        EditorWritePane(
                            uiState = uiState,
                            frontValue = frontValue,
                            backValue = backValue,
                            visualTransformation = visualTransformation,
                            onFrontValueChanged = { next ->
                                frontValue = next
                                resolvedViewModel.onFrontChanged(next.text)
                            },
                            onBackValueChanged = { next ->
                                backValue = next
                                resolvedViewModel.onBackChanged(next.text)
                            },
                            onActiveFieldChanged = resolvedViewModel::onActiveFieldChanged,
                            onOpenDeckPicker = { showDeckPicker = true },
                            onEditOcclusionMasks = resolvedViewModel::openExistingOcclusionEditor,
                            onTagInputChanged = resolvedViewModel::onTagInputChanged,
                            onCommitTag = resolvedViewModel::commitTagInput,
                            onAddTag = resolvedViewModel::addTag,
                            onRemoveTag = resolvedViewModel::removeTag,
                            onSaveAndAddAnother = {
                                resolvedViewModel.save(addAnother = true) { outcome ->
                                    if (outcome == CardEditorSaveOutcome.SavedAndReset) {
                                        onCardSaved()
                                    }
                                }
                            },
                            onToggleSuspended = resolvedViewModel::toggleSuspended,
                            onRequestDelete = resolvedViewModel::requestDeleteCard,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                    CardEditorPreviewMode.Preview -> {
                        EditorPreviewPane(
                            uiState = uiState,
                            cardRenderer = resolvedRenderer,
                            textScale = cardTextSize.textScale,
                            onSelectClozeIndex = resolvedViewModel::selectPreviewClozeIndex,
                            onToggleRevealed = { resolvedViewModel.setPreviewRevealed(!uiState.previewRevealed) },
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                    CardEditorPreviewMode.Split -> {
                        Row(
                            modifier = Modifier
                                .fillMaxSize()
                                .testTag("capture.splitContainer"),
                        ) {
                            EditorWritePane(
                                uiState = uiState,
                                frontValue = frontValue,
                                backValue = backValue,
                                visualTransformation = visualTransformation,
                                onFrontValueChanged = { next ->
                                    frontValue = next
                                    resolvedViewModel.onFrontChanged(next.text)
                                },
                                onBackValueChanged = { next ->
                                    backValue = next
                                    resolvedViewModel.onBackChanged(next.text)
                                },
                                onActiveFieldChanged = resolvedViewModel::onActiveFieldChanged,
                                onOpenDeckPicker = { showDeckPicker = true },
                                onEditOcclusionMasks = resolvedViewModel::openExistingOcclusionEditor,
                                onTagInputChanged = resolvedViewModel::onTagInputChanged,
                                onCommitTag = resolvedViewModel::commitTagInput,
                                onAddTag = resolvedViewModel::addTag,
                                onRemoveTag = resolvedViewModel::removeTag,
                                onSaveAndAddAnother = {
                                    resolvedViewModel.save(addAnother = true) { outcome ->
                                        if (outcome == CardEditorSaveOutcome.SavedAndReset) {
                                            onCardSaved()
                                        }
                                    }
                                },
                                onToggleSuspended = resolvedViewModel::toggleSuspended,
                                onRequestDelete = resolvedViewModel::requestDeleteCard,
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(),
                            )
                            VerticalDivider(
                                thickness = RemLayout.hairline,
                                color = colors.border,
                            )
                            EditorPreviewPane(
                                uiState = uiState,
                                cardRenderer = resolvedRenderer,
                                textScale = cardTextSize.textScale,
                                onSelectClozeIndex = resolvedViewModel::selectPreviewClozeIndex,
                                onToggleRevealed = { resolvedViewModel.setPreviewRevealed(!uiState.previewRevealed) },
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(),
                            )
                        }
                    }
                }

                RemToastHost(
                    state = toastState,
                    modifier = Modifier.align(Alignment.BottomCenter),
                )
            }
        }
    }

    if (showDeckPicker) {
        DeckPickerSheet(
            decks = uiState.decks,
            selectedDeckId = uiState.selectedDeckId,
            onSelectDeck = { deckId ->
                resolvedViewModel.onSelectDeck(deckId)
                showDeckPicker = false
            },
            onCreateDeck = {
                showDeckPicker = false
                newDeckName = ""
                showCreateDeckDialog = true
            },
            onDismiss = { showDeckPicker = false },
        )
    }

    if (showCreateDeckDialog) {
        AlertDialog(
            onDismissRequest = { showCreateDeckDialog = false },
            title = { Text("New Deck") },
            text = {
                OutlinedTextField(
                    value = newDeckName,
                    onValueChange = { newDeckName = it },
                    label = { Text("Deck name (use :: for subdecks)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        resolvedViewModel.createQuickDeck(newDeckName)
                        showCreateDeckDialog = false
                    },
                    enabled = newDeckName.trim().isNotEmpty(),
                ) {
                    Text("Create")
                }
            },
            dismissButton = {
                TextButton(onClick = { showCreateDeckDialog = false }) {
                    Text("Cancel")
                }
            },
        )
    }

    if (uiState.showDiscardConfirm) {
        RemConfirmDialog(
            title = "Discard unsaved changes?",
            message = "Your current edits and any newly uploaded draft attachments will be discarded.",
            confirmLabel = "Discard",
            destructive = true,
            onConfirm = { resolvedViewModel.confirmDiscard(onDismiss) },
            onDismiss = resolvedViewModel::dismissDiscardConfirm,
        )
    }

    if (uiState.showDeleteConfirm) {
        RemConfirmDialog(
            title = "Delete card?",
            message = "This card and its review schedule will be permanently deleted.",
            confirmLabel = "Delete",
            destructive = true,
            onConfirm = {
                resolvedViewModel.confirmDeleteCard {
                    onCardSaved()
                    onDismiss()
                }
            },
            onDismiss = resolvedViewModel::dismissDeleteConfirm,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EditorWritePane(
    uiState: CardEditorUiState,
    frontValue: TextFieldValue,
    backValue: TextFieldValue,
    visualTransformation: MarkdownSyntaxVisualTransformation,
    onFrontValueChanged: (TextFieldValue) -> Unit,
    onBackValueChanged: (TextFieldValue) -> Unit,
    onActiveFieldChanged: (CardEditorField) -> Unit,
    onOpenDeckPicker: () -> Unit,
    onEditOcclusionMasks: () -> Unit,
    onTagInputChanged: (String) -> Unit,
    onCommitTag: () -> Unit,
    onAddTag: (String) -> Unit,
    onRemoveTag: (String) -> Unit,
    onSaveAndAddAnother: () -> Unit,
    onToggleSuspended: () -> Unit,
    onRequestDelete: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val elevateFields = uiState.isEditing || uiState.isOcclusionNote
    var frontFocused by remember { mutableStateOf(false) }
    var backFocused by remember { mutableStateOf(false) }
    var tagFocused by remember { mutableStateOf(false) }

    Column(
        modifier = modifier.verticalScroll(rememberScrollState()),
    ) {
        RemReadableContainer(
            maxWidth = RemLayout.readingMeasure,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 14.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                // Quiet Paper deck selector row
                RemCardSurface(
                    onClick = onOpenDeckPicker,
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp),
                    elevated = false,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("capture.deckSelector"),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        val deck = uiState.selectedDeck
                        RemDeckBadge(
                            colorHex = deck?.color,
                            icon = deck?.icon,
                            size = 28.dp,
                        )
                        Spacer(modifier = Modifier.width(10.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = "DECK",
                                style = MaterialTheme.typography.labelSmall.copy(
                                    fontWeight = FontWeight.Bold,
                                    letterSpacing = 0.85.sp,
                                ),
                                color = colors.muted,
                            )
                            Text(
                                text = deck?.name?.let(DeckTreeBuilder::displayPath) ?: "Choose a deck",
                                style = MaterialTheme.typography.titleSmall.copy(
                                    fontWeight = FontWeight.SemiBold,
                                ),
                                color = colors.text,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Icon(
                            imageVector = Icons.Outlined.KeyboardArrowDown,
                            contentDescription = "Select deck",
                            tint = colors.muted,
                        )
                    }
                }

                // Image Occlusion status strip when active
                if (uiState.isOcclusionNote) {
                    Surface(
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        color = colors.accentTint,
                        border = BorderStroke(RemLayout.hairline, colors.accent.copy(alpha = 0.35f)),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            val count = uiState.occlusionIndices.size
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = "Image Occlusion · $count ${if (count == 1) "card" else "cards"}",
                                    style = MaterialTheme.typography.labelLarge,
                                    color = colors.accent,
                                )
                                Text(
                                    text = if (uiState.occlusionDocument?.block?.mode == OcclusionMode.HideOne) {
                                        "Mode: Hide One, Guess One"
                                    } else {
                                        "Mode: Hide All, Guess One"
                                    },
                                    style = MaterialTheme.typography.bodySmall,
                                    color = colors.muted,
                                )
                            }
                            OutlinedButton(
                                onClick = onEditOcclusionMasks,
                                shape = CircleShape,
                                modifier = Modifier.testTag("capture.editOcclusionButton"),
                            ) {
                                Text("Edit Masks")
                            }
                        }
                    }
                }

                // Quiet Paper FRONT card surface with uppercase eyebrow
                PaperEditorFieldCard(
                    elevated = elevateFields,
                    eyebrow = "FRONT",
                    eyebrowTag = "capture.frontEyebrow",
                    trailingBadgeText = when {
                        uiState.isOcclusionNote -> "${uiState.occlusionIndices.size} ${if (uiState.occlusionIndices.size == 1) "mask" else "masks"}"
                        uiState.clozeIndices.isNotEmpty() -> "Cloze · ${uiState.clozeIndices.joinToString(", ") { "c$it" }}"
                        else -> null
                    },
                    isFocused = frontFocused,
                    value = frontValue,
                    onValueChange = onFrontValueChanged,
                    placeholder = "Question, prompt, or {{c1::cloze deletion}}…",
                    visualTransformation = visualTransformation,
                    textFontWeight = FontWeight.Medium,
                    minHeightDp = 108,
                    inputTestTag = "capture.frontInput",
                    onFocusChanged = { focused ->
                        frontFocused = focused
                        if (focused) onActiveFieldChanged(CardEditorField.Front)
                    },
                )

                // Quiet Paper BACK card surface with uppercase eyebrow
                PaperEditorFieldCard(
                    elevated = elevateFields,
                    eyebrow = "BACK",
                    eyebrowTag = "capture.backEyebrow",
                    trailingMutedLabel = if (uiState.isClozeNote || uiState.isOcclusionNote) "OPTIONAL" else null,
                    isFocused = backFocused,
                    value = backValue,
                    onValueChange = onBackValueChanged,
                    placeholder = if (uiState.isClozeNote || uiState.isOcclusionNote) {
                        "Optional extra context shown after reveal…"
                    } else {
                        "Answer, explanation, mnemonic…"
                    },
                    visualTransformation = visualTransformation,
                    textFontWeight = FontWeight.Normal,
                    minHeightDp = 92,
                    inputTestTag = "capture.backInput",
                    onFocusChanged = { focused ->
                        backFocused = focused
                        if (focused) onActiveFieldChanged(CardEditorField.Back)
                    },
                )

                // Calm Quiet Paper TAGS card surface & autocomplete
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 4.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = "TAGS",
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontWeight = FontWeight.Bold,
                                letterSpacing = 0.85.sp,
                            ),
                            color = if (tagFocused) colors.accent else colors.muted,
                        )
                        if (uiState.tags.isNotEmpty()) {
                            Text(
                                text = uiState.tags.size.toString(),
                                style = MaterialTheme.typography.labelSmall.tabularNums(),
                                color = colors.faint,
                            )
                        }
                    }

                    Surface(
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        color = colors.surface,
                        border = BorderStroke(
                            width = if (tagFocused) 1.dp else RemLayout.hairline,
                            color = if (tagFocused) {
                                colors.accent.copy(alpha = 0.36f)
                            } else {
                                colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f)
                            },
                        ),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            if (uiState.tags.isNotEmpty()) {
                                FlowRow(
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    for (tag in uiState.tags) {
                                        val isSystemLeech = tag.equals("leech", ignoreCase = true)
                                        Surface(
                                            shape = CircleShape,
                                            color = colors.bgInset,
                                            border = BorderStroke(RemLayout.hairline, colors.border),
                                            modifier = Modifier
                                                .clip(CircleShape)
                                                .then(
                                                    if (!isSystemLeech) {
                                                        Modifier.clickable { onRemoveTag(tag) }
                                                    } else {
                                                        Modifier
                                                    },
                                                )
                                                .testTag("capture.tagChip.$tag"),
                                        ) {
                                            Row(
                                                modifier = Modifier.padding(
                                                    start = 10.dp,
                                                    end = if (isSystemLeech) 10.dp else 6.dp,
                                                    top = 4.dp,
                                                    bottom = 4.dp,
                                                ),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                            ) {
                                                Text(
                                                    text = "#$tag",
                                                    style = MaterialTheme.typography.labelMedium,
                                                    color = colors.text,
                                                )
                                                if (!isSystemLeech) {
                                                    Icon(
                                                        Icons.Outlined.Close,
                                                        contentDescription = "Remove tag $tag",
                                                        tint = colors.muted,
                                                        modifier = Modifier.size(14.dp),
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text(
                                    text = if (uiState.tagInput.isEmpty()) "+" else "#",
                                    style = MaterialTheme.typography.bodyMedium.copy(
                                        fontWeight = FontWeight.SemiBold,
                                    ),
                                    color = colors.faint,
                                )
                                BasicTextField(
                                    value = uiState.tagInput,
                                    onValueChange = onTagInputChanged,
                                    singleLine = true,
                                    textStyle = MaterialTheme.typography.bodyMedium.copy(color = colors.text),
                                    cursorBrush = SolidColor(colors.accent),
                                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                                    keyboardActions = KeyboardActions(onDone = { onCommitTag() }),
                                    decorationBox = { innerTextField ->
                                        Box(modifier = Modifier.fillMaxWidth()) {
                                            if (uiState.tagInput.isEmpty()) {
                                                Text(
                                                    text = "Add tag (comma or enter)…",
                                                    style = MaterialTheme.typography.bodyMedium,
                                                    color = colors.faint,
                                                )
                                            }
                                            innerTextField()
                                        }
                                    },
                                    modifier = Modifier
                                        .weight(1f)
                                        .onFocusChanged { tagFocused = it.isFocused }
                                        .testTag("capture.tagInput"),
                                )
                                if (uiState.tagInput.isNotBlank()) {
                                    IconButton(
                                        onClick = onCommitTag,
                                        modifier = Modifier.size(28.dp),
                                    ) {
                                        Icon(
                                            Icons.Outlined.Add,
                                            contentDescription = "Add tag",
                                            tint = colors.accent,
                                            modifier = Modifier.size(18.dp),
                                        )
                                    }
                                }
                            }
                        }
                    }

                    if (uiState.suggestedTags.isNotEmpty()) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .horizontalScroll(rememberScrollState())
                                .padding(horizontal = 2.dp),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = "Deck:",
                                style = MaterialTheme.typography.labelSmall,
                                color = colors.faint,
                            )
                            for (suggestion in uiState.suggestedTags) {
                                Surface(
                                    onClick = { onAddTag(suggestion) },
                                    shape = CircleShape,
                                    color = colors.bgInset,
                                    border = BorderStroke(RemLayout.hairline, colors.border),
                                    modifier = Modifier.testTag("capture.tagSuggestion.$suggestion"),
                                ) {
                                    Text(
                                        text = "+ #$suggestion",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = colors.muted,
                                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 5.dp),
                                    )
                                }
                            }
                        }
                    }
                }

                // Secondary actions (Save & Add Another for create; Suspend / Delete for edit)
                if (!uiState.isEditing) {
                    Surface(
                        onClick = onSaveAndAddAnother,
                        enabled = uiState.canSave,
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        color = if (uiState.canSave) colors.accentTint else colors.bgInset,
                        border = BorderStroke(
                            width = RemLayout.hairline,
                            color = if (uiState.canSave) colors.accent.copy(alpha = 0.28f) else colors.border,
                        ),
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("capture.saveAndAddAnotherButton"),
                    ) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 13.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = "Save & Add Another",
                                style = MaterialTheme.typography.labelLarge,
                                color = if (uiState.canSave) colors.accent else colors.faint,
                            )
                        }
                    }
                } else {
                    RemCardSurface(
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        contentPadding = PaddingValues(0.dp),
                        elevated = false,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .clickable(onClick = onToggleSuspended)
                                    .padding(vertical = 13.dp)
                                    .testTag("capture.suspendButton"),
                                horizontalArrangement = Arrangement.Center,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(
                                    Icons.Outlined.PauseCircleOutline,
                                    contentDescription = null,
                                    tint = if (uiState.suspended) colors.accent else colors.text,
                                    modifier = Modifier.size(18.dp),
                                )
                                Spacer(modifier = Modifier.width(6.dp))
                                Text(
                                    text = if (uiState.suspended) "Unsuspend" else "Suspend",
                                    style = MaterialTheme.typography.labelLarge,
                                    color = if (uiState.suspended) colors.accent else colors.text,
                                )
                            }
                            VerticalDivider(
                                modifier = Modifier.height(22.dp),
                                thickness = RemLayout.hairline,
                                color = colors.border,
                            )
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .clickable(onClick = onRequestDelete)
                                    .padding(vertical = 13.dp)
                                    .testTag("capture.deleteButton"),
                                horizontalArrangement = Arrangement.Center,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(
                                    Icons.Outlined.DeleteOutline,
                                    contentDescription = null,
                                    tint = colors.danger,
                                    modifier = Modifier.size(18.dp),
                                )
                                Spacer(modifier = Modifier.width(6.dp))
                                Text(
                                    text = "Delete",
                                    style = MaterialTheme.typography.labelLarge,
                                    color = colors.danger,
                                )
                            }
                        }
                    }
                }

                Spacer(modifier = Modifier.height(12.dp))
            }
        }
    }
}

@Composable
private fun PaperEditorFieldCard(
    elevated: Boolean,
    eyebrow: String,
    eyebrowTag: String,
    isFocused: Boolean,
    value: TextFieldValue,
    onValueChange: (TextFieldValue) -> Unit,
    placeholder: String,
    visualTransformation: MarkdownSyntaxVisualTransformation,
    textFontWeight: FontWeight,
    minHeightDp: Int,
    inputTestTag: String,
    onFocusChanged: (Boolean) -> Unit,
    trailingBadgeText: String? = null,
    trailingMutedLabel: String? = null,
) {
    val colors = RemThemeTokens.colors
    Surface(
        shape = RoundedCornerShape(RemLayout.radiusLg),
        color = colors.surface,
        tonalElevation = 0.dp,
        shadowElevation = when {
            !elevated -> 0.dp
            colors.isDark -> 2.dp
            else -> 1.dp
        },
        border = BorderStroke(
            width = if (isFocused) 1.dp else RemLayout.hairline,
            color = if (isFocused) {
                colors.accent.copy(alpha = if (colors.isDark) 0.42f else 0.34f)
            } else {
                colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f)
            },
        ),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(if (isFocused) colors.accent else colors.faint.copy(alpha = 0.45f)),
                )
                Text(
                    text = eyebrow,
                    style = MaterialTheme.typography.labelSmall.copy(
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 0.9.sp,
                    ),
                    color = if (isFocused) colors.accent else colors.muted,
                    modifier = Modifier.testTag(eyebrowTag),
                )
                Spacer(modifier = Modifier.weight(1f))
                if (trailingBadgeText != null) {
                    RemPillBadge(
                        text = trailingBadgeText,
                        tone = RemPillTone.Accent,
                    )
                } else if (trailingMutedLabel != null) {
                    Text(
                        text = trailingMutedLabel,
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontWeight = FontWeight.SemiBold,
                            letterSpacing = 0.7.sp,
                        ),
                        color = colors.faint,
                    )
                }
            }

            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                visualTransformation = visualTransformation,
                textStyle = MaterialTheme.typography.bodyLarge.copy(
                    color = colors.text,
                    fontWeight = textFontWeight,
                ),
                cursorBrush = SolidColor(colors.accent),
                decorationBox = { innerTextField ->
                    Box(modifier = Modifier.fillMaxWidth()) {
                        if (value.text.isEmpty()) {
                            Text(
                                text = placeholder,
                                style = MaterialTheme.typography.bodyLarge,
                                color = colors.faint,
                            )
                        }
                        innerTextField()
                    }
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = minHeightDp.dp)
                    .onFocusChanged { onFocusChanged(it.isFocused) }
                    .testTag(inputTestTag),
            )
        }
    }
}

@Composable
private fun EditorPreviewPane(
    uiState: CardEditorUiState,
    cardRenderer: CardContentRenderer,
    textScale: Float,
    onSelectClozeIndex: (Int) -> Unit,
    onToggleRevealed: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val activeIdx = uiState.resolvedPreviewClozeIndex
    val eyebrowLabel = when {
        activeIdx != null && uiState.isOcclusionNote -> "IMAGE OCCLUSION · #$activeIdx"
        activeIdx != null -> "CLOZE · c$activeIdx"
        else -> "QUESTION"
    }

    Column(
        modifier = modifier
            .verticalScroll(rememberScrollState())
            .testTag("capture.previewPane"),
    ) {
        RemReadableContainer(
            maxWidth = RemLayout.readingMeasure,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 14.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "LIVE PREVIEW",
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontWeight = FontWeight.Bold,
                            letterSpacing = 0.9.sp,
                        ),
                        color = colors.muted,
                    )
                    Surface(
                        onClick = onToggleRevealed,
                        shape = CircleShape,
                        color = colors.accentTint,
                        modifier = Modifier.testTag("capture.previewRevealButton"),
                    ) {
                        Text(
                            text = if (uiState.previewRevealed) "Show Front" else "Show Answer",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.accent,
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                        )
                    }
                }

                val indices = uiState.previewAvailableIndices
                if (indices.size > 1) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        for (idx in indices) {
                            val selected = activeIdx == idx
                            Surface(
                                onClick = { onSelectClozeIndex(idx) },
                                shape = CircleShape,
                                color = if (selected) colors.accent else colors.bgInset,
                                border = if (selected) null else BorderStroke(RemLayout.hairline, colors.border),
                            ) {
                                Text(
                                    text = if (uiState.isOcclusionNote) "Mask #$idx" else "c$idx",
                                    style = MaterialTheme.typography.labelSmall.copy(
                                        fontFamily = FontFamily.Monospace,
                                        fontWeight = FontWeight.Bold,
                                    ),
                                    color = if (selected) colors.onAccent else colors.muted,
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                                )
                            }
                        }
                    }
                }

                RemCardSurface(
                    shape = RoundedCornerShape(RemLayout.radiusLg),
                    contentPadding = PaddingValues(20.dp),
                    elevated = true,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier.fillMaxWidth(),
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        Text(
                            text = eyebrowLabel,
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontWeight = FontWeight.Bold,
                                letterSpacing = 0.9.sp,
                            ),
                            color = colors.faint,
                        )

                        if (uiState.front.isBlank()) {
                            Text(
                                text = "Start typing on the front side to preview your card.",
                                style = MaterialTheme.typography.bodyMedium,
                                color = colors.faint,
                            )
                        } else {
                            cardRenderer.Render(
                                markdown = uiState.front,
                                isRevealed = uiState.previewRevealed,
                                clozeIndex = activeIdx,
                                textScale = textScale,
                                modifier = Modifier.fillMaxWidth(),
                                onOpenImageLightbox = { _, _, _ -> },
                            )
                        }

                        if (uiState.previewRevealed && uiState.back.isNotBlank()) {
                            HorizontalDivider(
                                thickness = RemLayout.hairline,
                                color = colors.border,
                            )
                            Text(
                                text = if (activeIdx != null) "EXTRA" else "ANSWER",
                                style = MaterialTheme.typography.labelSmall.copy(
                                    fontWeight = FontWeight.Bold,
                                    letterSpacing = 0.9.sp,
                                ),
                                color = colors.faint,
                            )
                            cardRenderer.Render(
                                markdown = uiState.back,
                                isRevealed = true,
                                clozeIndex = activeIdx,
                                textScale = textScale,
                                modifier = Modifier.fillMaxWidth(),
                                onOpenImageLightbox = { _, _, _ -> },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CaptureFormattingBar(
    nextClozeIndex: Int,
    canInsertCloze: Boolean,
    isOcclusionNote: Boolean,
    isProcessingMedia: Boolean,
    onFormatAction: (CardFormatAction) -> Unit,
    onPickPhoto: () -> Unit,
    onPickAudio: () -> Unit,
    onImageOcclusion: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.bg)
            .navigationBarsPadding()
            .imePadding()
            .padding(horizontal = 12.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        RemReadableContainer(maxWidth = RemLayout.readingMeasure) {
            Surface(
                shape = RoundedCornerShape(RemLayout.radiusLg),
                color = colors.surface,
                tonalElevation = 0.dp,
                shadowElevation = if (colors.isDark) 3.dp else 2.dp,
                border = BorderStroke(
                    width = RemLayout.hairline,
                    color = colors.borderStrong.copy(alpha = if (colors.isDark) 0.55f else 0.72f),
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("capture.formattingBar"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 8.dp, vertical = 5.dp),
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    FormatBarButton(
                        icon = Icons.Outlined.FormatBold,
                        label = "Bold",
                        testTag = "capture.format.bold",
                        onClick = { onFormatAction(CardFormatAction.Bold) },
                    )
                    FormatBarButton(
                        icon = Icons.Outlined.FormatItalic,
                        label = "Italic",
                        testTag = "capture.format.italic",
                        onClick = { onFormatAction(CardFormatAction.Italic) },
                    )
                    FormatBarButton(
                        icon = Icons.Outlined.Code,
                        label = "Code",
                        testTag = "capture.format.code",
                        onClick = { onFormatAction(CardFormatAction.Code) },
                    )
                    FormatBarButton(
                        icon = Icons.Outlined.Title,
                        label = "Heading",
                        testTag = "capture.format.heading",
                        onClick = { onFormatAction(CardFormatAction.Heading) },
                    )
                    FormatBarButton(
                        icon = Icons.AutoMirrored.Outlined.FormatListBulleted,
                        label = "List",
                        testTag = "capture.format.list",
                        onClick = { onFormatAction(CardFormatAction.BulletList) },
                    )

                    FormattingDockDivider()

                    if (canInsertCloze) {
                        Surface(
                            onClick = { onFormatAction(CardFormatAction.Cloze) },
                            shape = CircleShape,
                            color = colors.accentTint,
                            border = BorderStroke(RemLayout.hairline, colors.accent.copy(alpha = 0.28f)),
                            modifier = Modifier
                                .padding(horizontal = 2.dp)
                                .testTag("capture.format.cloze"),
                        ) {
                            Text(
                                text = "{{c$nextClozeIndex}}",
                                style = MaterialTheme.typography.labelMedium.copy(
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.SemiBold,
                                ),
                                color = colors.accent,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                            )
                        }
                    }
                    FormatBarButton(
                        icon = Icons.Outlined.Functions,
                        label = "Math",
                        testTag = "capture.format.math",
                        onClick = { onFormatAction(CardFormatAction.Math) },
                    )

                    FormattingDockDivider()

                    FormatBarButton(
                        icon = Icons.Outlined.Image,
                        label = "Photo",
                        enabled = !isProcessingMedia,
                        testTag = "capture.format.photo",
                        onClick = onPickPhoto,
                    )
                    FormatBarButton(
                        icon = Icons.Outlined.Audiotrack,
                        label = "Audio",
                        enabled = !isProcessingMedia,
                        testTag = "capture.format.audio",
                        onClick = onPickAudio,
                    )
                    FormatBarButton(
                        icon = Icons.Outlined.Crop,
                        label = if (isOcclusionNote) "Edit Masks" else "Occlude",
                        enabled = !isProcessingMedia,
                        testTag = "capture.format.occlusion",
                        onClick = onImageOcclusion,
                    )
                }
            }
        }
    }
}

@Composable
private fun FormattingDockDivider() {
    val colors = RemThemeTokens.colors
    VerticalDivider(
        modifier = Modifier
            .padding(horizontal = 4.dp)
            .height(20.dp),
        thickness = RemLayout.hairline,
        color = colors.border,
    )
}

@Composable
private fun FormatBarButton(
    icon: ImageVector,
    label: String,
    testTag: String,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    IconButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier
            .size(38.dp)
            .testTag(testTag),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = if (enabled) colors.text else colors.faint,
            modifier = Modifier.size(20.dp),
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DeckPickerSheet(
    decks: List<DeckModel>,
    selectedDeckId: String,
    onSelectDeck: (String) -> Unit,
    onCreateDeck: () -> Unit,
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
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Select Deck",
                    style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                )
                TextButton(onClick = onCreateDeck) {
                    Icon(Icons.Outlined.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(4.dp))
                    Text("New Deck")
                }
            }
            for (deck in decks) {
                val selected = deck.id == selectedDeckId
                Surface(
                    onClick = { onSelectDeck(deck.id) },
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    color = if (selected) colors.accentTint else colors.bg,
                    border = BorderStroke(
                        width = if (selected) 1.dp else RemLayout.hairline,
                        color = if (selected) colors.accent else colors.border,
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("capture.deckPickerItem.${deck.id}"),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RemDeckBadge(colorHex = deck.color, icon = deck.icon, size = 28.dp)
                        Spacer(modifier = Modifier.width(10.dp))
                        Text(
                            text = DeckTreeBuilder.displayPath(deck.name),
                            style = MaterialTheme.typography.bodyMedium,
                            color = colors.text,
                            modifier = Modifier.weight(1f),
                        )
                        if (selected) {
                            Icon(
                                Icons.Outlined.Check,
                                contentDescription = "Selected",
                                tint = colors.accent,
                            )
                        }
                    }
                }
            }
        }
    }
}
