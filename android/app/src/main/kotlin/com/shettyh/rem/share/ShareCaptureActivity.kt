package com.shettyh.rem.share

import android.app.Activity
import android.graphics.BitmapFactory
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.lifecycleScope
import com.shettyh.rem.contracts.RemAppServicesProvider
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemTheme
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.widget.WidgetSnapshot
import kotlinx.coroutines.launch

/**
 * Interactive system share target (`ACTION_SEND` for plain text or a single image, and
 * `ACTION_SEND_MULTIPLE` for up to 4 image attachments).
 *
 * Presents a Quiet Paper modal capture sheet with deck selector (auto-creating `"Inbox"` if
 * empty), editable front/back fields, in-memory image previews, and explicit Save/Cancel actions.
 */
class ShareCaptureActivity : ComponentActivity() {

    private var viewModel: ShareCaptureViewModel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val services = (application as? RemAppServicesProvider)?.appServices
        if (services == null) {
            finish()
            return
        }

        val vm = ShareCaptureViewModel(
            engine = services.engine,
            appPreferences = services.appPreferences,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
        )
        viewModel = vm

        lifecycleScope.launch {
            vm.initialize(applicationContext, intent)
        }

        setContent {
            val prefs by services.appPreferences.preferences.collectAsState()
            val state by vm.uiState.collectAsState()
            val coroutineScope = rememberCoroutineScope()

            RemTheme(
                appearance = prefs.appearance,
                cardTextSize = prefs.cardTextSize,
            ) {
                ShareCaptureSheet(
                    state = state,
                    onSelectDeck = vm::selectDeck,
                    onFrontChange = vm::updateFront,
                    onBackChange = vm::updateBack,
                    onPlacementChange = vm::updateImagePlacement,
                    onRemoveImage = vm::removeImage,
                    onDismissSourceLink = vm::dismissSourceLink,
                    onCancel = {
                        vm.cancel()
                        setResult(Activity.RESULT_CANCELED)
                        finish()
                    },
                    onSave = {
                        vm.saveAsync(coroutineScope) {
                            setResult(Activity.RESULT_OK)
                            finish()
                        }
                    },
                )
            }
        }
    }
}

@Composable
internal fun ShareCaptureSheet(
    state: ShareCaptureUiState,
    onSelectDeck: (String) -> Unit,
    onFrontChange: (String) -> Unit,
    onBackChange: (String) -> Unit,
    onPlacementChange: (ShareImagePlacement) -> Unit,
    onRemoveImage: (String) -> Unit,
    onDismissSourceLink: () -> Unit,
    onCancel: () -> Unit,
    onSave: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors

    BackHandler(enabled = !state.isSaving) {
        onCancel()
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.42f))
            .statusBarsPadding()
            .navigationBarsPadding()
            .imePadding(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // Non-overlapping dismiss tap area strictly above the sheet.
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f)
                .clickable(
                    enabled = !state.isSaving,
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = onCancel,
                ),
        )

        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .widthIn(max = RemLayout.contentMeasure)
                .testTag("share_capture_sheet"),
            shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
            color = colors.bg,
            tonalElevation = 2.dp,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 16.dp),
            ) {
                // Header bar: Cancel | Deck picker pill | Save
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    TextButton(
                        onClick = onCancel,
                        enabled = !state.isSaving && !state.didSave,
                        modifier = Modifier.testTag("share_cancel_button"),
                    ) {
                        Text(
                            text = "Cancel",
                            color = colors.text,
                        )
                    }

                    Box(
                        modifier = Modifier.weight(1f),
                        contentAlignment = Alignment.Center,
                    ) {
                        DeckSelectorPill(
                            decks = state.decks,
                            selectedDeck = state.selectedDeck,
                            enabled = !state.isSaving && !state.didSave,
                            onSelectDeck = onSelectDeck,
                        )
                    }

                    TextButton(
                        onClick = onSave,
                        enabled = state.canSave,
                        modifier = Modifier.testTag("share_save_button"),
                    ) {
                        Text(
                            text = when {
                                state.didSave -> "Saved"
                                state.isSaving -> "Saving…"
                                else -> "Save"
                            },
                            fontWeight = FontWeight.SemiBold,
                            color = if (state.canSave) colors.accent else colors.faint,
                        )
                    }
                }

                HorizontalDivider(color = colors.border)

                if (state.isLoading) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 36.dp),
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(20.dp),
                            strokeWidth = 2.dp,
                            color = colors.accent,
                        )
                        Spacer(modifier = Modifier.width(10.dp))
                        Text(
                            text = "Preparing capture…",
                            style = MaterialTheme.typography.bodyMedium,
                            color = colors.muted,
                        )
                    }
                } else {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 18.dp, vertical = 14.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        state.errorMessage?.let { error ->
                            Surface(
                                color = colors.againBg,
                                shape = RoundedCornerShape(10.dp),
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Text(
                                    text = error,
                                    color = colors.danger,
                                    style = MaterialTheme.typography.bodySmall,
                                    modifier = Modifier.padding(10.dp),
                                )
                            }
                        }

                        state.warningMessage?.let { warning ->
                            Surface(
                                color = colors.bgInset,
                                shape = RoundedCornerShape(10.dp),
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Row(
                                    modifier = Modifier.padding(10.dp),
                                    verticalAlignment = Alignment.Top,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Info,
                                        contentDescription = null,
                                        tint = colors.muted,
                                        modifier = Modifier.size(16.dp),
                                    )
                                    Text(
                                        text = warning,
                                        color = colors.muted,
                                        style = MaterialTheme.typography.bodySmall,
                                    )
                                }
                            }
                        }

                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                text = "FRONT",
                                style = MaterialTheme.typography.labelSmall,
                                color = colors.faint,
                                fontWeight = FontWeight.Bold,
                            )
                            OutlinedTextField(
                                value = state.front,
                                onValueChange = onFrontChange,
                                placeholder = {
                                    Text(
                                        text = "What do you want to remember?",
                                        color = colors.faint,
                                    )
                                },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 88.dp)
                                    .testTag("share_front_input"),
                                shape = RoundedCornerShape(12.dp),
                                enabled = !state.isSaving && !state.didSave,
                            )
                        }

                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                text = "BACK (OPTIONAL)",
                                style = MaterialTheme.typography.labelSmall,
                                color = colors.faint,
                                fontWeight = FontWeight.Bold,
                            )
                            OutlinedTextField(
                                value = state.back,
                                onValueChange = onBackChange,
                                placeholder = {
                                    Text(
                                        text = "Optional answer or notes…",
                                        color = colors.faint,
                                    )
                                },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 72.dp)
                                    .testTag("share_back_input"),
                                shape = RoundedCornerShape(12.dp),
                                enabled = !state.isSaving && !state.didSave,
                            )
                        }

                        if (state.images.isNotEmpty()) {
                            ShareImagesSection(
                                images = state.images,
                                placement = state.imagePlacement,
                                enabled = !state.isSaving && !state.didSave,
                                onPlacementChange = onPlacementChange,
                                onRemoveImage = onRemoveImage,
                            )
                        }

                        val sourceUrl = state.sourceUrl
                        if (!sourceUrl.isNullOrBlank() && state.includeSourceLink) {
                            Surface(
                                color = colors.bgInset,
                                shape = RoundedCornerShape(10.dp),
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 12.dp, vertical = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.Link,
                                        contentDescription = null,
                                        tint = colors.accent,
                                        modifier = Modifier.size(16.dp),
                                    )
                                    Text(
                                        text = ShareIntentExtractor.formatUrlHost(sourceUrl),
                                        style = MaterialTheme.typography.bodySmall,
                                        color = colors.muted,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f),
                                    )
                                    IconButton(
                                        onClick = onDismissSourceLink,
                                        modifier = Modifier.size(28.dp),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Default.Close,
                                            contentDescription = "Remove source link",
                                            tint = colors.faint,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    }
                                }
                            }
                        }

                        Text(
                            text = "Captured offline into rem · syncs automatically when signed in.",
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.faint,
                            fontSize = 12.sp,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun DeckSelectorPill(
    decks: List<DeckModel>,
    selectedDeck: DeckModel?,
    enabled: Boolean,
    onSelectDeck: (String) -> Unit,
) {
    val colors = RemThemeTokens.colors
    var expanded by remember { mutableStateOf(false) }

    Box {
        Surface(
            shape = CircleShape,
            color = colors.bgInset,
            border = BorderStroke(1.dp, colors.border),
            modifier = Modifier
                .clip(CircleShape)
                .clickable(enabled = enabled && decks.isNotEmpty()) { expanded = true }
                .testTag("share_deck_pill"),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                val emoji = selectedDeck?.icon?.trim()?.takeIf { it.isNotEmpty() }
                if (emoji != null) {
                    Text(text = emoji, fontSize = 13.sp)
                }
                val label = when {
                    decks.isEmpty() -> ShareIntentExtractor.DEFAULT_INBOX_DECK_NAME
                    selectedDeck != null -> WidgetSnapshot.formatDeckDisplayPath(selectedDeck.name)
                    else -> "Select deck"
                }
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (decks.isNotEmpty()) {
                    Icon(
                        imageVector = Icons.Default.KeyboardArrowDown,
                        contentDescription = "Choose deck",
                        tint = colors.muted,
                        modifier = Modifier.size(16.dp),
                    )
                }
            }
        }

        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
        ) {
            decks.forEach { deck ->
                val path = WidgetSnapshot.formatDeckDisplayPath(deck.name)
                val iconPrefix = deck.icon?.trim()?.takeIf { it.isNotEmpty() }?.let { "$it " }.orEmpty()
                DropdownMenuItem(
                    text = {
                        Text(
                            text = "$iconPrefix$path",
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    },
                    trailingIcon = if (deck.id == selectedDeck?.id) {
                        {
                            Icon(
                                imageVector = Icons.Default.Check,
                                contentDescription = null,
                                tint = colors.accent,
                                modifier = Modifier.size(16.dp),
                            )
                        }
                    } else {
                        null
                    },
                    onClick = {
                        onSelectDeck(deck.id)
                        expanded = false
                    },
                )
            }
        }
    }
}

@Composable
private fun ShareImagesSection(
    images: List<ShareDraftImage>,
    placement: ShareImagePlacement,
    enabled: Boolean,
    onPlacementChange: (ShareImagePlacement) -> Unit,
    onRemoveImage: (String) -> Unit,
) {
    val colors = RemThemeTokens.colors
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = if (images.size == 1) "ATTACHED IMAGE" else "ATTACHED IMAGES (${images.size})",
                style = MaterialTheme.typography.labelSmall,
                color = colors.faint,
                fontWeight = FontWeight.Bold,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FilterChip(
                    selected = placement == ShareImagePlacement.Front,
                    onClick = { onPlacementChange(ShareImagePlacement.Front) },
                    enabled = enabled,
                    label = { Text("Front", style = MaterialTheme.typography.labelSmall) },
                )
                FilterChip(
                    selected = placement == ShareImagePlacement.Back,
                    onClick = { onPlacementChange(ShareImagePlacement.Back) },
                    enabled = enabled,
                    label = { Text("Back", style = MaterialTheme.typography.labelSmall) },
                )
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            images.forEach { item ->
                ShareImageThumbnail(
                    image = item,
                    enabled = enabled,
                    onRemove = { onRemoveImage(item.id) },
                )
            }
        }
    }
}

@Composable
private fun ShareImageThumbnail(
    image: ShareDraftImage,
    enabled: Boolean,
    onRemove: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val bitmap = remember(image.id) {
        runCatching {
            BitmapFactory.decodeByteArray(image.processed.bytes, 0, image.processed.bytes.size)
                ?.asImageBitmap()
        }.getOrNull()
    }

    Box(modifier = Modifier.size(80.dp)) {
        Box(
            modifier = Modifier
                .align(Alignment.BottomStart)
                .size(72.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(colors.surfaceInset)
                .border(1.dp, colors.borderStrong, RoundedCornerShape(10.dp)),
            contentAlignment = Alignment.Center,
        ) {
            if (bitmap != null) {
                Image(
                    bitmap = bitmap,
                    contentDescription = image.altText ?: "Shared image preview",
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize(),
                )
            } else {
                Text(
                    text = "${image.processed.width}×${image.processed.height}",
                    style = MaterialTheme.typography.labelSmall,
                    color = colors.muted,
                )
            }
        }

        Surface(
            onClick = onRemove,
            enabled = enabled,
            shape = CircleShape,
            color = Color.Black.copy(alpha = 0.72f),
            modifier = Modifier
                .align(Alignment.TopEnd)
                .size(24.dp),
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = Icons.Default.Close,
                    contentDescription = "Remove image",
                    tint = Color.White,
                    modifier = Modifier.size(14.dp),
                )
            }
        }
    }
}
