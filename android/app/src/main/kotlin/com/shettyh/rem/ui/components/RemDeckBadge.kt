package com.shettyh.rem.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Style
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.shettyh.rem.ui.theme.RemDeckPalette
import com.shettyh.rem.ui.theme.RemThemeTokens

/**
 * Quiet Paper deck icon slot mirroring iOS `DeckIconView`:
 * - Custom emoji rendered cleanly centered in a quiet slot (no noisy tinted square pill).
 * - Fallback neutral icon: Folder when `hasSubdecks = true`, Style/Deck stack otherwise,
 *   with an optional subtle color accent dot when `showColorDot = true`.
 * Existing callers passing `(colorHex, icon, modifier, size)` remain 100% source-compatible.
 */
@Composable
fun RemDeckBadge(
    colorHex: String?,
    icon: String?,
    modifier: Modifier = Modifier,
    size: Dp = 28.dp,
    hasSubdecks: Boolean = false,
    showColorDot: Boolean = false,
) {
    val colors = RemThemeTokens.colors
    val emoji = icon?.trim()?.takeIf { it.isNotEmpty() }
    val accentDotColor = colorHex?.takeIf { it.isNotBlank() }?.let {
        RemDeckPalette.parseHexColor(it, fallback = colors.accent)
    }

    Box(
        modifier = modifier
            .size(size)
            .clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        if (emoji != null) {
            Text(
                text = emoji,
                fontSize = (size.value * 0.64f).sp,
                lineHeight = (size.value * 0.78f).sp,
                maxLines = 1,
                softWrap = false,
            )
        } else {
            Icon(
                imageVector = if (hasSubdecks) Icons.Outlined.Folder else Icons.Outlined.Style,
                contentDescription = null,
                tint = colors.muted,
                modifier = Modifier.size((size * 0.72f).coerceAtLeast(16.dp)),
            )
        }
        if (showColorDot && accentDotColor != null) {
            val dotSize = (size * 0.28f).coerceIn(6.dp, 9.dp)
            Box(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .offset(x = 1.dp, y = 1.dp)
                    .size(dotSize)
                    .clip(CircleShape)
                    .background(accentDotColor)
                    .border(width = 1.dp, color = colors.surface, shape = CircleShape),
            )
        }
    }
}
