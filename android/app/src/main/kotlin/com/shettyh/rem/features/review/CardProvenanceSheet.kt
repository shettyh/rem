package com.shettyh.rem.features.review

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.features.decks.fsrsStateLabel
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.DraftSourceModel
import com.shettyh.rem.ui.components.RemPillBadge
import com.shettyh.rem.ui.components.RemPillTone
import com.shettyh.rem.ui.components.RemSectionHeader
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

val CardModel.hasProvenance: Boolean
    get() = !rationale.isNullOrBlank() || sources.isNotEmpty() || !proposedBy.isNullOrBlank()

private val CARD_DATE_FORMATTER: DateTimeFormatter =
    DateTimeFormatter.ofPattern("MMM d, yyyy · HH:mm", Locale.getDefault())

internal fun formatCardTimestamp(epochMs: Long): String = runCatching {
    Instant.ofEpochMilli(epochMs)
        .atZone(ZoneId.systemDefault())
        .format(CARD_DATE_FORMATTER)
}.getOrElse { epochMs.toString() }

/**
 * Expandable provenance disclosure rendered on the revealed review card when
 * `rationale`, `sources`, or `proposedBy` are present.
 */
@Composable
fun CardProvenanceDisclosure(
    card: CardModel,
    modifier: Modifier = Modifier,
) {
    if (!card.hasProvenance) return
    val colors = RemThemeTokens.colors
    var expanded by rememberSaveable(card.id) { mutableStateOf(false) }

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("review.provenanceDisclosure"),
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surfaceInset,
        border = BorderStroke(RemLayout.hairline, colors.border),
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(RemLayout.radiusMd))
                    .clickable { expanded = !expanded }
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "Source & rationale",
                    style = MaterialTheme.typography.labelLarge,
                    color = colors.muted,
                )
                Icon(
                    imageVector = if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                    contentDescription = if (expanded) "Collapse source and rationale" else "Expand source and rationale",
                    tint = colors.muted,
                    modifier = Modifier.size(18.dp),
                )
            }

            AnimatedVisibility(visible = expanded) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    HorizontalDivider(thickness = RemLayout.hairline, color = colors.border)
                    card.rationale?.takeIf { it.isNotBlank() }?.let { rationale ->
                        Text(
                            text = rationale,
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.text,
                        )
                    }
                    card.sources.forEach { source ->
                        ProvenanceSourceRow(source = source)
                    }
                    card.proposedBy?.takeIf { it.isNotBlank() }?.let { proposer ->
                        Text(
                            text = "Proposed by $proposer",
                            style = MaterialTheme.typography.labelSmall,
                            color = colors.faint,
                        )
                    }
                }
            }
        }
    }
}

/**
 * Full Card Info & Provenance inspector bottom sheet for [ReviewScreen].
 * Displays `due`, `state`, `reps`, `lapses`, `tags`, `rationale`, `sources`, and `proposedBy`.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun CardProvenanceSheet(
    card: CardModel,
    deckName: String?,
    onDismiss: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.surface,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp)
                .testTag("review.cardInfoSheet"),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Card Info",
                    style = MaterialTheme.typography.titleLarge,
                    color = colors.text,
                )
                TextButton(
                    onClick = onDismiss,
                    modifier = Modifier.testTag("review.cardInfoDoneButton"),
                ) {
                    Text("Done", color = colors.accent)
                }
            }

            RemSectionHeader("Scheduling (FSRS-7)")
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(RemLayout.radiusMd),
                color = colors.surfaceInset,
                border = BorderStroke(RemLayout.hairline, colors.border),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (!deckName.isNullOrBlank()) {
                        InfoKeyValueRow(
                            label = "Deck",
                            value = DeckTreeBuilder.displayPath(deckName),
                        )
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = "State",
                            style = MaterialTheme.typography.bodyMedium,
                            color = colors.muted,
                        )
                        val stateTone = when {
                            card.suspended -> RemPillTone.Neutral
                            card.state.toInt() == 0 -> RemPillTone.Accent
                            card.state.toInt() == 1 || card.state.toInt() == 3 -> RemPillTone.Hard
                            card.state.toInt() == 2 -> RemPillTone.Good
                            else -> RemPillTone.Neutral
                        }
                        RemPillBadge(
                            text = fsrsStateLabel(card.state),
                            tone = stateTone,
                            modifier = Modifier.testTag("review.cardInfo.state"),
                        )
                    }
                    InfoKeyValueRow(
                        label = "Due",
                        value = formatCardTimestamp(card.due),
                        valueTestTag = "review.cardInfo.due",
                    )
                    InfoKeyValueRow(
                        label = "Reviews (reps)",
                        value = card.reps.toString(),
                        valueTestTag = "review.cardInfo.reps",
                    )
                    InfoKeyValueRow(
                        label = "Lapses",
                        value = card.lapses.toString(),
                        valueTestTag = "review.cardInfo.lapses",
                    )
                    if (card.clozeIndex != null) {
                        InfoKeyValueRow(
                            label = "Cloze index",
                            value = "c${card.clozeIndex}",
                        )
                    }
                    if (card.suspended) {
                        InfoKeyValueRow(
                            label = "Status",
                            value = "Suspended",
                        )
                    }
                }
            }

            if (card.tags.isNotEmpty()) {
                RemSectionHeader("Tags")
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    card.tags.forEach { tag ->
                        Surface(
                            shape = CircleShape,
                            color = colors.accentTint,
                        ) {
                            Text(
                                text = "#$tag",
                                style = MaterialTheme.typography.labelMedium,
                                color = colors.accent,
                                modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                            )
                        }
                    }
                }
            }

            if (card.hasProvenance) {
                RemSectionHeader("Provenance")
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("review.cardInfo.provenance"),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    color = colors.surfaceInset,
                    border = BorderStroke(RemLayout.hairline, colors.border),
                ) {
                    Column(
                        modifier = Modifier.padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        card.rationale?.takeIf { it.isNotBlank() }?.let { rationale ->
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(
                                    text = "Rationale",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = colors.muted,
                                )
                                Text(
                                    text = rationale,
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = colors.text,
                                )
                            }
                        }

                        if (card.sources.isNotEmpty()) {
                            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(
                                    text = "Sources",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = colors.muted,
                                )
                                card.sources.forEach { source ->
                                    ProvenanceSourceRow(source = source)
                                }
                            }
                        }

                        card.proposedBy?.takeIf { it.isNotBlank() }?.let { proposer ->
                            InfoKeyValueRow(
                                label = "Proposed by",
                                value = proposer,
                            )
                        }
                    }
                }
            }

            Spacer(modifier = Modifier.height(4.dp))
        }
    }
}

@Composable
private fun InfoKeyValueRow(
    label: String,
    value: String,
    valueTestTag: String? = null,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodyMedium,
            color = colors.muted,
        )
        Text(
            text = value,
            style = MaterialTheme.typography.bodyMedium
                .copy(fontWeight = FontWeight.Medium)
                .tabularNums(),
            color = colors.text,
            modifier = if (valueTestTag != null) Modifier.testTag(valueTestTag) else Modifier,
        )
    }
}

@Composable
private fun ProvenanceSourceRow(source: DraftSourceModel) {
    val colors = RemThemeTokens.colors
    SelectionContainer {
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            source.label?.takeIf { it.isNotBlank() }?.let { label ->
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                )
            }
            Text(
                text = source.locator,
                style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                color = colors.muted,
            )
        }
    }
}
