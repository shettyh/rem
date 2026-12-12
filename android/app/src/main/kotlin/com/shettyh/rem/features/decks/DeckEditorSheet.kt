package com.shettyh.rem.features.decks

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.shettyh.rem.ffi.DeckIconPatch
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.theme.RemDeckPalette
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.launch

internal val CuratedDeckEmojis = listOf(
    "📚", "🧠", "🇯🇵", "🇪🇸", "🇫🇷", "🧬",
    "🧪", "📐", "💻", "🩺", "🏛️", "🎵",
    "🌍", "📖", "✍️", "⚡",
)

/**
 * Create or edit a deck's name, parent path (`Parent::Child`), emoji icon (`DeckIconPatch`),
 * and color from the 6-color [RemDeckPalette].
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun DeckEditorSheet(
    existingDeck: DeckModel?,
    initialParentPath: String?,
    availableParentPaths: List<String>,
    onDismiss: () -> Unit,
    onCreate: suspend (name: String, parentPath: String?, color: String, icon: String?) -> Result<DeckModel>,
    onUpdate: suspend (deckId: String, name: String, color: String, iconPatch: DeckIconPatch) -> Result<DeckModel>,
) {
    val isEditing = existingDeck != null
    val colors = RemThemeTokens.colors
    val scope = rememberCoroutineScope()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    var name by rememberSaveable(existingDeck?.id) { mutableStateOf(existingDeck?.name ?: "") }
    var parentPath by rememberSaveable(existingDeck?.id, initialParentPath) {
        mutableStateOf(if (isEditing) null else initialParentPath)
    }
    var selectedColor by rememberSaveable(existingDeck?.id) {
        mutableStateOf(existingDeck?.color ?: RemDeckPalette.hexColors.first())
    }
    var selectedIcon by rememberSaveable(existingDeck?.id) {
        mutableStateOf(existingDeck?.icon ?: "")
    }
    var showParentMenu by remember { mutableStateOf(false) }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var isSaving by remember { mutableStateOf(false) }

    ModalBottomSheet(
        onDismissRequest = { if (!isSaving) onDismiss() },
        sheetState = sheetState,
        containerColor = colors.surface,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    RemDeckBadge(
                        colorHex = selectedColor,
                        icon = selectedIcon.takeIf { it.isNotBlank() },
                        size = 40.dp,
                    )
                    Text(
                        text = if (isEditing) "Edit Deck" else "New Deck",
                        style = MaterialTheme.typography.titleLarge,
                        color = colors.text,
                    )
                }
                TextButton(
                    enabled = !isSaving,
                    onClick = onDismiss,
                ) {
                    Text("Cancel", color = colors.muted)
                }
            }

            OutlinedTextField(
                value = name,
                onValueChange = {
                    name = it
                    errorMessage = null
                },
                label = { Text(if (isEditing) "Full deck name" else "Deck name") },
                placeholder = { Text("e.g., Anatomy or Languages::Japanese") },
                singleLine = true,
                isError = errorMessage != null,
                supportingText = {
                    val err = errorMessage
                    if (err != null) {
                        Text(err)
                    } else {
                        Text("Use :: to nest subdecks (e.g., Medicine::Cardiology).")
                    }
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("deckEditor.nameField"),
            )

            if (!isEditing && availableParentPaths.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        text = "Parent deck (optional)",
                        style = MaterialTheme.typography.labelMedium,
                        color = colors.muted,
                    )
                    Box {
                        OutlinedButton(
                            onClick = { showParentMenu = true },
                            modifier = Modifier
                                .fillMaxWidth()
                                .testTag("deckEditor.parentSelector"),
                            shape = RoundedCornerShape(RemLayout.radiusMd),
                        ) {
                            Text(
                                text = parentPath?.let { DeckTreeBuilder.displayPath(it) } ?: "None (top-level deck)",
                                color = colors.text,
                                modifier = Modifier.weight(1f),
                            )
                        }
                        DropdownMenu(
                            expanded = showParentMenu,
                            onDismissRequest = { showParentMenu = false },
                        ) {
                            DropdownMenuItem(
                                text = { Text("None (top-level deck)") },
                                onClick = {
                                    parentPath = null
                                    showParentMenu = false
                                },
                            )
                            availableParentPaths.forEach { path ->
                                DropdownMenuItem(
                                    text = { Text(DeckTreeBuilder.displayPath(path)) },
                                    onClick = {
                                        parentPath = path
                                        showParentMenu = false
                                    },
                                )
                            }
                        }
                    }
                }
            }

            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Color",
                        style = MaterialTheme.typography.labelMedium,
                        color = colors.muted,
                    )
                    Text(
                        text = selectedColor.uppercase(),
                        style = MaterialTheme.typography.labelSmall,
                        color = colors.faint,
                    )
                }
                DeckColorSwatchRow(
                    selectedHex = selectedColor,
                    onSelect = { selectedColor = it },
                )
            }

            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Emoji icon (optional)",
                        style = MaterialTheme.typography.labelMedium,
                        color = colors.muted,
                    )
                    if (selectedIcon.isNotBlank()) {
                        TextButton(
                            onClick = { selectedIcon = "" },
                            modifier = Modifier.testTag("deckEditor.clearIconButton"),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Close,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp),
                            )
                            Spacer(modifier = Modifier.width(4.dp))
                            Text("Clear icon")
                        }
                    }
                }

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    CuratedDeckEmojis.forEach { emoji ->
                        val isSelected = selectedIcon == emoji
                        Surface(
                            modifier = Modifier
                                .size(40.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .clickable { selectedIcon = if (isSelected) "" else emoji }
                                .testTag("deckEditor.emoji.$emoji"),
                            shape = RoundedCornerShape(10.dp),
                            color = if (isSelected) colors.accentTint else colors.surfaceInset,
                            border = BorderStroke(
                                width = if (isSelected) 1.5.dp else 1.dp,
                                color = if (isSelected) colors.accent else colors.border,
                            ),
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Text(text = emoji, fontSize = 18.sp)
                            }
                        }
                    }
                }

                OutlinedTextField(
                    value = selectedIcon,
                    onValueChange = { input ->
                        selectedIcon = input.trim().take(8)
                    },
                    label = { Text("Custom emoji") },
                    placeholder = { Text("Paste any emoji") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("deckEditor.customIconField"),
                )
            }

            Button(
                onClick = {
                    val trimmedName = name.trim()
                    if (trimmedName.isEmpty()) {
                        errorMessage = "Deck name cannot be empty."
                        return@Button
                    }
                    isSaving = true
                    scope.launch {
                        val result = if (existingDeck != null) {
                            val trimmedIcon = selectedIcon.trim()
                            val iconPatch = if (trimmedIcon.isEmpty()) {
                                DeckIconPatch.Clear
                            } else {
                                DeckIconPatch.Set(trimmedIcon)
                            }
                            onUpdate(existingDeck.id, trimmedName, selectedColor, iconPatch)
                        } else {
                            onCreate(
                                trimmedName,
                                parentPath,
                                selectedColor,
                                selectedIcon.trim().takeIf { it.isNotEmpty() },
                            )
                        }
                        result.onSuccess {
                            isSaving = false
                            onDismiss()
                        }.onFailure { err ->
                            isSaving = false
                            errorMessage = err.message ?: "Failed to save deck."
                        }
                    }
                },
                enabled = !isSaving && name.trim().isNotEmpty(),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(48.dp)
                    .testTag("deckEditor.saveButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.accent,
                    contentColor = colors.onAccent,
                ),
            ) {
                Text(
                    text = when {
                        isSaving -> "Saving…"
                        isEditing -> "Save Changes"
                        else -> "Create Deck"
                    },
                    style = MaterialTheme.typography.labelLarge,
                )
            }
        }
    }
}

@Composable
internal fun DeckColorSwatchRow(
    selectedHex: String,
    onSelect: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RemDeckPalette.hexColors.forEach { hex ->
            val swatch = RemDeckPalette.parseHexColor(hex, fallback = colors.accent)
            val isSelected = selectedHex.equals(hex, ignoreCase = true)
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .clip(CircleShape)
                    .background(swatch)
                    .then(
                        if (isSelected) {
                            Modifier.border(2.5.dp, colors.text, CircleShape)
                        } else {
                            Modifier.border(1.dp, colors.border, CircleShape)
                        },
                    )
                    .clickable { onSelect(hex) }
                    .semantics { contentDescription = "Deck color $hex" }
                    .testTag("deckColor.$hex"),
                contentAlignment = Alignment.Center,
            ) {
                if (isSelected) {
                    Icon(
                        imageVector = Icons.Outlined.Check,
                        contentDescription = null,
                        tint = Color.White,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }
}
