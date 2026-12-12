package com.shettyh.rem.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.shettyh.rem.ui.theme.RemDeckPalette
import com.shettyh.rem.ui.theme.RemThemeTokens

@Composable
fun RemDeckBadge(
    colorHex: String?,
    icon: String?,
    modifier: Modifier = Modifier,
    size: Dp = 36.dp,
) {
    val colors = RemThemeTokens.colors
    val tint = RemDeckPalette.parseHexColor(colorHex, fallback = colors.accent)
    val emoji = icon?.trim()?.takeIf { it.isNotEmpty() }

    Box(
        modifier = modifier
            .size(size)
            .clip(RoundedCornerShape(10.dp))
            .background(tint.copy(alpha = if (colors.isDark) 0.22f else 0.14f)),
        contentAlignment = Alignment.Center,
    ) {
        if (emoji != null) {
            Text(
                text = emoji,
                fontSize = (size.value * 0.48f).sp,
            )
        } else {
            Box(
                modifier = Modifier
                    .size(size * 0.34f)
                    .clip(CircleShape)
                    .background(tint),
            )
        }
    }
}
