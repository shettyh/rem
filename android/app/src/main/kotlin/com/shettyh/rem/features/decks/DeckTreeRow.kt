package com.shettyh.rem.features.decks

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemPillBadge
import com.shettyh.rem.ui.components.RemPillTone
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums

internal fun buildDeckTreeSubtitle(node: DeckTreeNode): String {
    val parts = buildList {
        if (node.subdeckCount > 0) {
            add("${node.subdeckCount} ${if (node.subdeckCount == 1) "subdeck" else "subdecks"}")
        }
        add("${node.totalCards} ${if (node.totalCards == 1u) "card" else "cards"}")
        if (node.newDueCount > 0u) {
            add("${node.newDueCount} new")
        }
    }
    return parts.joinToString(" · ")
}

internal fun deckTreeDividerIndent(
    node: DeckTreeNode,
    showTreeGutter: Boolean,
): Dp {
    val depthOffset = node.depth.coerceAtMost(4) * 16
    val leadingBase = if (showTreeGutter) 44 else 16
    return (leadingBase + depthOffset).dp
}

/**
 * Quiet Paper hierarchical deck row shared across Today and Decks screens.
 * Renders cleanly inside a [com.shettyh.rem.ui.components.RemGroupedSection] without individual
 * row boxes, aligning icons across flat and nested trees.
 */
@Composable
internal fun QuietDeckTreeRow(
    node: DeckTreeNode,
    showTreeGutter: Boolean,
    isCollapsed: Boolean,
    onToggleCollapse: () -> Unit,
    onClick: () -> Unit,
    rowTestTag: String,
    toggleTestTag: String,
    modifier: Modifier = Modifier,
    isSelected: Boolean = false,
    studyTestTag: String? = null,
    onStudyDue: (() -> Unit)? = null,
    showChevron: Boolean = true,
    trailingContent: (@Composable RowScope.() -> Unit)? = null,
) {
    val colors = RemThemeTokens.colors
    val isVirtual = node.deck == null
    // Decks has a separate overflow target; Today keeps its existing in-line layout.
    val hasMenu = trailingContent != null
    val startPad = when {
        !showTreeGutter -> 14.dp
        hasMenu -> 0.dp
        else -> 8.dp
    }
    val gutterSize = if (hasMenu) 48.dp else 32.dp
    val endPad = if (hasMenu) 6.dp else 14.dp
    val verticalPad = if (hasMenu) 8.dp else 11.dp

    val depth = node.depth.coerceAtMost(4)
    val content: @Composable (Modifier, Dp, Boolean) -> Unit = { rowModifier, indent, compact ->
        Row(
            modifier = rowModifier
                .fillMaxWidth()
                .heightIn(min = if (hasMenu && !compact) 72.dp else 0.dp)
                .background(if (isSelected) colors.accentTint else Color.Transparent)
                .clickable(onClick = onClick)
                .padding(start = startPad + indent, end = endPad, top = verticalPad, bottom = verticalPad)
                .testTag(rowTestTag),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (showTreeGutter) {
                if (node.children.isNotEmpty()) {
                    IconButton(
                        onClick = onToggleCollapse,
                        modifier = Modifier
                            .size(gutterSize)
                            .testTag(toggleTestTag),
                    ) {
                        Icon(
                            imageVector = if (isCollapsed) {
                                Icons.Outlined.ChevronRight
                            } else {
                                Icons.Outlined.ExpandMore
                            },
                            contentDescription = if (isCollapsed) {
                                "Expand ${node.label}"
                            } else {
                                "Collapse ${node.label}"
                            },
                            tint = colors.muted,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                } else {
                    Spacer(modifier = Modifier.width(gutterSize))
                }
                Spacer(modifier = Modifier.width(2.dp))
            }

            RemDeckBadge(
                colorHex = node.deck?.color,
                icon = node.deck?.icon,
                size = 26.dp,
                hasSubdecks = node.children.isNotEmpty() || isVirtual,
            )

            Spacer(modifier = Modifier.width(10.dp))

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = node.label,
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                    maxLines = if (compact) 3 else 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = buildDeckTreeSubtitle(node),
                    style = MaterialTheme.typography.bodySmall.tabularNums(),
                    color = colors.muted,
                    maxLines = if (hasMenu) Int.MAX_VALUE else 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (compact) DeckRowStatus(node, studyTestTag, onStudyDue, hasMenu)
            }

            if (!compact) {
                Spacer(modifier = Modifier.width(8.dp))
                DeckRowStatus(node, studyTestTag, onStudyDue, hasMenu)
            }

            if (trailingContent != null) {
                trailingContent()
            }

            if (showChevron && !isVirtual) {
                Spacer(modifier = Modifier.width(4.dp))
                Icon(
                    imageVector = Icons.Outlined.ChevronRight,
                    contentDescription = null,
                    tint = colors.faint,
                    modifier = Modifier.size(18.dp),
                )
            }
        }
    }
    if (!hasMenu) {
        content(modifier, 16.dp * depth, false)
        return
    }

    // Measure the pane, not the screen: a wide device can still have a narrow deck list.
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val scale = LocalDensity.current.fontScale
        val gutter = if (showTreeGutter) gutterSize + 2.dp else 0.dp
        val chevron = if (showChevron && !isVirtual) 22.dp else 0.dp
        val badgeAndGap = 26.dp + 10.dp
        val menu = 48.dp
        val available = maxWidth - startPad - endPad - gutter - badgeAndGap - menu - chevron
        // Reserve space for a readable name and counts before allowing an inline pill.
        val textBudget = 112.dp * scale
        val extraDigits = node.dueCount.toString().length - 1
        val statusBudget = 8.dp + (48.dp + 8.dp * extraDigits) * scale
        // Budget all four levels together so a stacked child stays indented past its parent.
        val indentStep = ((available - textBudget) / 4).coerceIn(4.dp, 16.dp)
        val indent = indentStep * depth
        val compact = available - indent - statusBudget < textBudget
        content(Modifier, indent, compact)
    }
}

@Composable
private fun DeckRowStatus(
    node: DeckTreeNode,
    studyTestTag: String?,
    onStudyDue: (() -> Unit)?,
    hasMenu: Boolean,
) {
    val isVirtual = node.deck == null
    when {
        node.dueCount > 0u -> {
            if (onStudyDue != null && !isVirtual) {
                Box(
                    modifier = Modifier
                        .then(if (hasMenu) Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp) else Modifier)
                        .clip(CircleShape)
                        .clickable(
                            role = Role.Button,
                            onClick = onStudyDue,
                        )
                        .semantics {
                            contentDescription = "Study ${node.dueCount} due in ${node.label}"
                        }
                        .then(
                            if (studyTestTag != null) Modifier.testTag(studyTestTag) else Modifier,
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    RemPillBadge(
                        text = "${node.dueCount} due",
                        tone = RemPillTone.Accent,
                    )
                }
            } else {
                RemPillBadge(
                    text = "${node.dueCount} due",
                    tone = RemPillTone.Accent,
                )
            }
        }

        node.totalCards > 0u -> {
            RemPillBadge(
                text = "Done",
                tone = RemPillTone.Good,
            )
        }

        !isVirtual -> {
            RemPillBadge(
                text = "Empty",
                tone = RemPillTone.Neutral,
            )
        }
    }
}
