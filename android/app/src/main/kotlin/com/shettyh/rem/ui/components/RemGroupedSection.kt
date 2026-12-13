package com.shettyh.rem.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums

/**
 * Inset-grouped list section container (optional header row with trailing count/action +
 * hairline-bordered rounded card holding list rows separated by inset `0.5.dp` dividers).
 */
@Composable
fun RemGroupedSection(
    modifier: Modifier = Modifier,
    title: String? = null,
    trailingHeaderText: String? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val colors = RemThemeTokens.colors
    Column(modifier = modifier.fillMaxWidth()) {
        if (title != null || trailingHeaderText != null) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 6.dp, end = 6.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (title != null) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.titleSmall,
                        color = colors.muted,
                        modifier = Modifier.weight(1f),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                } else {
                    Spacer(modifier = Modifier.weight(1f))
                }
                if (trailingHeaderText != null) {
                    Text(
                        text = trailingHeaderText,
                        style = MaterialTheme.typography.bodySmall.tabularNums(),
                        color = colors.muted,
                        maxLines = 1,
                    )
                }
            }
        }
        RemCardSurface(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(RemLayout.radiusLg),
            contentPadding = PaddingValues(0.dp),
            elevated = false,
            content = content,
        )
    }
}

/** Quiet Paper inset hairline divider for separating rows inside [RemGroupedSection]. */
@Composable
fun RemGroupedDivider(
    modifier: Modifier = Modifier,
    startIndent: Dp = 16.dp,
) {
    val colors = RemThemeTokens.colors
    HorizontalDivider(
        modifier = modifier.padding(start = startIndent),
        thickness = RemLayout.hairline,
        color = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f),
    )
}
