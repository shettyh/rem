package com.shettyh.rem.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.remReadableMeasure
import com.shettyh.rem.ui.theme.tabularNums

@Composable
fun RemReadableContainer(
    modifier: Modifier = Modifier,
    maxWidth: Dp = RemLayout.contentMeasure,
    content: @Composable BoxScope.() -> Unit,
) {
    Box(
        modifier = modifier.fillMaxWidth(),
        contentAlignment = Alignment.TopCenter,
    ) {
        Box(
            modifier = Modifier.remReadableMeasure(maxWidth),
            content = content,
        )
    }
}

@Composable
fun RemSectionHeader(
    title: String,
    modifier: Modifier = Modifier,
    trailingText: String? = null,
    uppercase: Boolean = trailingText == null,
) {
    val colors = RemThemeTokens.colors
    val displayTitle = if (uppercase) title.uppercase() else title
    if (trailingText == null) {
        Text(
            text = displayTitle,
            style = if (uppercase) {
                MaterialTheme.typography.labelMedium
            } else {
                MaterialTheme.typography.titleSmall
            },
            color = colors.muted,
            modifier = modifier.padding(horizontal = 4.dp, vertical = 6.dp),
        )
    } else {
        Row(
            modifier = modifier
                .fillMaxWidth()
                .padding(horizontal = 4.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = displayTitle,
                style = MaterialTheme.typography.titleSmall,
                color = colors.muted,
                modifier = Modifier.weight(1f),
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = trailingText,
                style = MaterialTheme.typography.bodySmall.tabularNums(),
                color = colors.muted,
                maxLines = 1,
            )
        }
    }
}

@Composable
fun RemMetricCard(
    label: String,
    value: String,
    modifier: Modifier = Modifier,
    supportingText: String? = null,
) {
    val colors = RemThemeTokens.colors
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surface,
        contentColor = colors.text,
        tonalElevation = 0.dp,
        border = BorderStroke(
            width = RemLayout.hairline,
            color = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f),
        ),
    ) {
        Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp)) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                color = colors.muted,
            )
            Spacer(modifier = Modifier.height(4.dp))
            Text(
                text = value,
                style = MaterialTheme.typography.headlineSmall.tabularNums(),
                color = colors.text,
            )
            if (supportingText != null) {
                Spacer(modifier = Modifier.height(2.dp))
                Text(
                    text = supportingText,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.faint,
                )
            }
        }
    }
}
