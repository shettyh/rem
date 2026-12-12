package com.shettyh.rem.features.decks

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Remove
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens

internal fun CustomStudyModeModel.defaultAmount(): Int = when (this) {
    CustomStudyModeModel.StudyAhead -> 2
    CustomStudyModeModel.IncreaseNew -> 10
    CustomStudyModeModel.ReviewForgotten -> 2
    CustomStudyModeModel.PreviewNew -> 1
}

internal fun CustomStudyModeModel.displayTitle(): String = when (this) {
    CustomStudyModeModel.StudyAhead -> "Study ahead"
    CustomStudyModeModel.IncreaseNew -> "Increase new limit"
    CustomStudyModeModel.ReviewForgotten -> "Review forgotten"
    CustomStudyModeModel.PreviewNew -> "Preview new cards"
}

internal fun CustomStudyModeModel.amountUnit(amount: Int): String = when (this) {
    CustomStudyModeModel.StudyAhead,
    CustomStudyModeModel.ReviewForgotten,
    CustomStudyModeModel.PreviewNew,
    -> if (amount == 1) "day" else "days"

    CustomStudyModeModel.IncreaseNew -> if (amount == 1) "card" else "cards"
}

internal fun CustomStudyModeModel.descriptionFor(amount: Int): String {
    val unit = amountUnit(amount)
    return when (this) {
        CustomStudyModeModel.StudyAhead ->
            "Review cards scheduled in the next $amount $unit."

        CustomStudyModeModel.IncreaseNew ->
            "Introduce up to $amount extra new $unit beyond today's daily limit."

        CustomStudyModeModel.ReviewForgotten ->
            "Review cards graded Again within the last $amount $unit."

        CustomStudyModeModel.PreviewNew ->
            "Preview new cards added in the last $amount $unit without recording reviews or changing schedules."
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CustomStudySheet(
    deckName: String,
    onDismiss: () -> Unit,
    onStart: (mode: CustomStudyModeModel, amount: UInt) -> Unit,
) {
    val colors = RemThemeTokens.colors
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.surface,
    ) {
        CustomStudySheetContent(
            deckName = deckName,
            onDismiss = onDismiss,
            onStart = onStart,
        )
    }
}

@Composable
internal fun CustomStudySheetContent(
    deckName: String,
    onDismiss: () -> Unit,
    onStart: (mode: CustomStudyModeModel, amount: UInt) -> Unit,
) {
    val colors = RemThemeTokens.colors
    var selectedModeName by rememberSaveable { mutableStateOf(CustomStudyModeModel.StudyAhead.name) }
    val selectedMode = CustomStudyModeModel.entries.firstOrNull { it.name == selectedModeName }
        ?: CustomStudyModeModel.StudyAhead
    var amount by rememberSaveable { mutableIntStateOf(selectedMode.defaultAmount()) }
    var amountText by rememberSaveable { mutableStateOf(amount.toString()) }

    fun updateAmount(value: Int) {
        val clamped = value.coerceIn(1, 999)
        amount = clamped
        amountText = clamped.toString()
    }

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
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Custom Study",
                        style = MaterialTheme.typography.titleLarge,
                        color = colors.text,
                    )
                    Text(
                        text = DeckTreeBuilder.displayPath(deckName),
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.muted,
                    )
                }
                TextButton(onClick = onDismiss) {
                    Text("Cancel", color = colors.muted)
                }
            }

            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                CustomStudyModeModel.entries.forEach { mode ->
                    val selected = mode == selectedMode
                    Surface(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(RemLayout.radiusMd))
                            .clickable {
                                selectedModeName = mode.name
                                updateAmount(mode.defaultAmount())
                            }
                            .testTag("customStudy.mode.${mode.name}"),
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        color = if (selected) colors.accentTint else colors.surfaceInset,
                        border = BorderStroke(
                            width = if (selected) 1.5.dp else 1.dp,
                            color = if (selected) colors.accent else colors.border,
                        ),
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(
                                selected = selected,
                                onClick = {
                                    selectedModeName = mode.name
                                    updateAmount(mode.defaultAmount())
                                },
                            )
                            Spacer(modifier = Modifier.width(6.dp))
                            Text(
                                text = mode.displayTitle(),
                                style = MaterialTheme.typography.titleSmall.copy(
                                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                                ),
                                color = colors.text,
                            )
                        }
                    }
                }
            }

            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(RemLayout.radiusMd),
                color = colors.surfaceInset,
                border = BorderStroke(1.dp, colors.border),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = "Amount",
                            style = MaterialTheme.typography.titleSmall,
                            color = colors.text,
                        )
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            IconButton(
                                onClick = { updateAmount(amount - 1) },
                                enabled = amount > 1,
                                modifier = Modifier
                                    .size(36.dp)
                                    .testTag("customStudy.decrement"),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.Remove,
                                    contentDescription = "Decrease amount",
                                )
                            }
                            OutlinedTextField(
                                value = amountText,
                                onValueChange = { text ->
                                    val digits = text.filter { it.isDigit() }.take(3)
                                    amountText = digits
                                    digits.toIntOrNull()?.let { parsed ->
                                        amount = parsed.coerceIn(1, 999)
                                    }
                                },
                                singleLine = true,
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                                modifier = Modifier
                                    .width(74.dp)
                                    .onFocusChanged { focusState ->
                                        if (!focusState.isFocused) {
                                            updateAmount(amountText.toIntOrNull() ?: amount)
                                        }
                                    }
                                    .testTag("customStudy.amountField"),
                            )
                            IconButton(
                                onClick = { updateAmount(amount + 1) },
                                enabled = amount < 999,
                                modifier = Modifier
                                    .size(36.dp)
                                    .testTag("customStudy.increment"),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.Add,
                                    contentDescription = "Increase amount",
                                )
                            }
                        }
                    }
                    Text(
                        text = selectedMode.descriptionFor(amount),
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.muted,
                        modifier = Modifier.testTag("customStudy.description"),
                    )
                }
            }

            Button(
                onClick = {
                    val effectiveAmount = (amountText.toIntOrNull() ?: amount).coerceIn(1, 999)
                    onStart(selectedMode, effectiveAmount.toUInt())
                    onDismiss()
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(48.dp)
                    .testTag("customStudy.startButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.accent,
                    contentColor = colors.onAccent,
                ),
            ) {
                Text(
                    text = "Start Custom Study",
                    style = MaterialTheme.typography.labelLarge,
                )
            }
        }
}
