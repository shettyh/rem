package com.shettyh.rem.features.capture

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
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
import androidx.compose.foundation.shape.RoundedCornerShape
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
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.InputChip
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
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.CardContentRenderer
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemToastHost
import com.shettyh.rem.ui.components.rememberRemToastState
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens

/**
 * Quick Capture & Card Editor screen (create & edit cards, cloze notes, media attachments,
 * and in-app Image Occlusion masks).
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
                TopAppBar(
                    colors = TopAppBarDefaults.topAppBarColors(
                        containerColor = colors.chrome,
                        titleContentColor = colors.text,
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
                                style = MaterialTheme.typography.titleMedium,
                            )
                            if (uiState.sessionSavedCount > 0) {
                                Surface(
                                    shape = RoundedCornerShape(999.dp),
                                    color = colors.accentTint,
                                ) {
                                    Text(
                                        text = "${uiState.sessionSavedCount} saved",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = colors.accent,
                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                                    )
                                }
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
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp),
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
                                Text("Save")
                            }
                        }
                    },
                )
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
                            VerticalDivider(color = colors.border)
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
    Column(
        modifier = modifier
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        // Deck selector card
        Surface(
            onClick = onOpenDeckPicker,
            shape = RoundedCornerShape(RemLayout.radiusMd),
            color = colors.surface,
            border = BorderStroke(1.dp, colors.border),
            modifier = Modifier
                .fillMaxWidth()
                .testTag("capture.deckSelector"),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val deck = uiState.selectedDeck
                RemDeckBadge(
                    colorHex = deck?.color,
                    icon = deck?.icon,
                    size = 30.dp,
                )
                Spacer(modifier = Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Deck",
                        style = MaterialTheme.typography.labelSmall,
                        color = colors.muted,
                    )
                    Text(
                        text = deck?.name?.replace("::", " / ") ?: "Choose a deck",
                        style = MaterialTheme.typography.titleSmall,
                        color = colors.text,
                    )
                }
                Icon(
                    imageVector = Icons.Outlined.KeyboardArrowDown,
                    contentDescription = "Select deck",
                    tint = colors.muted,
                )
            }
        }

        // Cloze / Occlusion status strip
        if (uiState.isOcclusionNote) {
            Surface(
                shape = RoundedCornerShape(RemLayout.radiusMd),
                color = colors.accentTint,
                border = BorderStroke(1.dp, colors.accent.copy(alpha = 0.35f)),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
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
                        modifier = Modifier.testTag("capture.editOcclusionButton"),
                    ) {
                        Text("Edit Masks")
                    }
                }
            }
        } else if (uiState.clozeIndices.isNotEmpty()) {
            Surface(
                shape = RoundedCornerShape(RemLayout.radiusSm),
                color = colors.accentTint,
            ) {
                Text(
                    text = "Cloze note · ${uiState.clozeIndices.size} ${if (uiState.clozeIndices.size == 1) "card" else "cards"} (${uiState.clozeIndices.joinToString(", ") { "c$it" }})",
                    style = MaterialTheme.typography.labelMedium,
                    color = colors.accent,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                )
            }
        }

        // Front field
        OutlinedTextField(
            value = frontValue,
            onValueChange = onFrontValueChanged,
            label = { Text("Front (Markdown, Cloze, Math)") },
            placeholder = { Text("Question, prompt, or {{c1::cloze deletion}}…") },
            visualTransformation = visualTransformation,
            minLines = 4,
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 120.dp)
                .onFocusChanged { if (it.isFocused) onActiveFieldChanged(CardEditorField.Front) }
                .testTag("capture.frontInput"),
        )

        // Back field
        OutlinedTextField(
            value = backValue,
            onValueChange = onBackValueChanged,
            label = { Text(if (uiState.isClozeNote || uiState.isOcclusionNote) "Extra / Back (optional)" else "Back") },
            placeholder = { Text("Answer, explanation, mnemonic…") },
            visualTransformation = visualTransformation,
            minLines = 3,
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 100.dp)
                .onFocusChanged { if (it.isFocused) onActiveFieldChanged(CardEditorField.Back) }
                .testTag("capture.backInput"),
        )

        // Wrapping Tag chips & autocomplete
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                text = "Tags",
                style = MaterialTheme.typography.labelMedium,
                color = colors.muted,
            )

            if (uiState.tags.isNotEmpty()) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    for (tag in uiState.tags) {
                        val isSystemLeech = tag.equals("leech", ignoreCase = true)
                        InputChip(
                            selected = false,
                            onClick = { if (!isSystemLeech) onRemoveTag(tag) },
                            label = { Text("#$tag") },
                            trailingIcon = if (!isSystemLeech) {
                                {
                                    Icon(
                                        Icons.Outlined.Close,
                                        contentDescription = "Remove tag $tag",
                                        modifier = Modifier.size(16.dp),
                                    )
                                }
                            } else {
                                null
                            },
                            modifier = Modifier.testTag("capture.tagChip.$tag"),
                        )
                    }
                }
            }

            OutlinedTextField(
                value = uiState.tagInput,
                onValueChange = onTagInputChanged,
                placeholder = { Text("Add tag (comma or enter)…") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { onCommitTag() }),
                trailingIcon = {
                    if (uiState.tagInput.isNotBlank()) {
                        IconButton(onClick = onCommitTag) {
                            Icon(Icons.Outlined.Add, contentDescription = "Add tag")
                        }
                    }
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("capture.tagInput"),
            )

            if (uiState.suggestedTags.isNotEmpty()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    for (suggestion in uiState.suggestedTags) {
                        AssistChip(
                            onClick = { onAddTag(suggestion) },
                            label = { Text("#$suggestion") },
                            modifier = Modifier.testTag("capture.tagSuggestion.$suggestion"),
                        )
                    }
                }
            }
        }

        // Secondary actions (Save & Add Another for create; Suspend / Delete for edit)
        if (!uiState.isEditing) {
            OutlinedButton(
                onClick = onSaveAndAddAnother,
                enabled = uiState.canSave,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("capture.saveAndAddAnotherButton"),
            ) {
                Text("Save & Add Another")
            }
        } else {
            HorizontalDivider(color = colors.border)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedButton(
                    onClick = onToggleSuspended,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("capture.suspendButton"),
                ) {
                    Icon(
                        Icons.Outlined.PauseCircleOutline,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(if (uiState.suspended) "Unsuspend" else "Suspend")
                }
                OutlinedButton(
                    onClick = onRequestDelete,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("capture.deleteButton"),
                ) {
                    Icon(
                        Icons.Outlined.DeleteOutline,
                        contentDescription = null,
                        tint = colors.danger,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Delete", color = colors.danger)
                }
            }
        }

        Spacer(modifier = Modifier.height(12.dp))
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
    Column(
        modifier = modifier
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 14.dp)
            .testTag("capture.previewPane"),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "LIVE PREVIEW",
                style = MaterialTheme.typography.labelMedium,
                color = colors.muted,
            )
            OutlinedButton(
                onClick = onToggleRevealed,
                modifier = Modifier.testTag("capture.previewRevealButton"),
            ) {
                Text(if (uiState.previewRevealed) "Show Front" else "Show Answer")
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
                    FilterChip(
                        selected = uiState.resolvedPreviewClozeIndex == idx,
                        onClick = { onSelectClozeIndex(idx) },
                        label = { Text(if (uiState.isOcclusionNote) "Mask #$idx" else "c$idx") },
                    )
                }
            }
        }

        Surface(
            shape = RoundedCornerShape(RemLayout.radiusLg),
            color = colors.surface,
            border = BorderStroke(1.dp, colors.border),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier.padding(18.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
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
                        clozeIndex = uiState.resolvedPreviewClozeIndex,
                        textScale = textScale,
                        modifier = Modifier.fillMaxWidth(),
                        onOpenImageLightbox = { _, _, _ -> },
                    )
                }

                if (uiState.previewRevealed && uiState.back.isNotBlank()) {
                    HorizontalDivider(color = colors.border)
                    cardRenderer.Render(
                        markdown = uiState.back,
                        isRevealed = true,
                        clozeIndex = uiState.resolvedPreviewClozeIndex,
                        textScale = textScale,
                        modifier = Modifier.fillMaxWidth(),
                        onOpenImageLightbox = { _, _, _ -> },
                    )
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
    Surface(
        color = colors.chrome,
        border = BorderStroke(1.dp, colors.border),
        modifier = Modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .imePadding()
            .testTag("capture.formattingBar"),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 8.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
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
            if (canInsertCloze) {
                Surface(
                    onClick = { onFormatAction(CardFormatAction.Cloze) },
                    shape = RoundedCornerShape(RemLayout.radiusSm),
                    color = colors.accentTint,
                    modifier = Modifier.testTag("capture.format.cloze"),
                ) {
                    Text(
                        text = "{{c$nextClozeIndex}}",
                        style = MaterialTheme.typography.labelMedium.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold,
                        ),
                        color = colors.accent,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                    )
                }
            }
            FormatBarButton(
                icon = Icons.Outlined.Functions,
                label = "Math",
                testTag = "capture.format.math",
                onClick = { onFormatAction(CardFormatAction.Math) },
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
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Select Deck", style = MaterialTheme.typography.titleMedium)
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
                    border = BorderStroke(1.dp, if (selected) colors.accent else colors.border),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RemDeckBadge(colorHex = deck.color, icon = deck.icon, size = 28.dp)
                        Spacer(modifier = Modifier.width(10.dp))
                        Text(
                            text = deck.name.replace("::", " / "),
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
