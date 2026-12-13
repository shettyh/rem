package com.shettyh.rem.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums

enum class RemPillTone { Accent, Good, Hard, Again, Neutral }

/** Semantic capsule pill badge matching iOS `RemPillBadge`. */
@Composable
fun RemPillBadge(
    text: String,
    tone: RemPillTone = RemPillTone.Neutral,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val fg = when (tone) {
        RemPillTone.Accent -> if (colors.isDark) colors.easy else colors.accent
        RemPillTone.Good -> colors.good
        RemPillTone.Hard -> colors.hard
        RemPillTone.Again -> colors.again
        RemPillTone.Neutral -> colors.muted
    }
    val bg = when (tone) {
        RemPillTone.Accent -> colors.accentTint
        RemPillTone.Good -> colors.goodBg
        RemPillTone.Hard -> colors.hardBg
        RemPillTone.Again -> colors.againBg
        RemPillTone.Neutral -> colors.bgInset
    }

    Box(
        modifier = modifier
            .clip(CircleShape)
            .background(bg)
            .padding(horizontal = 8.dp, vertical = 3.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall
                .copy(fontWeight = FontWeight.SemiBold)
                .tabularNums(),
            color = fg,
            maxLines = 1,
            softWrap = false,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
