package com.shettyh.rem.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens

/**
 * Inset Quiet Paper card surface mirroring iOS `RemCardSurface`:
 * `colors.surface` fill, `0.5.dp` hairline border, subtle shadow elevation when `elevated = true`.
 */
@Composable
fun RemCardSurface(
    modifier: Modifier = Modifier,
    shape: Shape = RoundedCornerShape(RemLayout.radiusLg),
    contentPadding: PaddingValues = PaddingValues(16.dp),
    elevated: Boolean = true,
    onClick: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val colors = RemThemeTokens.colors
    val border = BorderStroke(
        width = RemLayout.hairline,
        color = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f),
    )
    val shadowElevation = if (elevated) {
        if (colors.isDark) 2.dp else 1.dp
    } else {
        0.dp
    }

    if (onClick != null) {
        Surface(
            onClick = onClick,
            modifier = modifier,
            shape = shape,
            color = colors.surface,
            contentColor = colors.text,
            tonalElevation = 0.dp,
            shadowElevation = shadowElevation,
            border = border,
        ) {
            Column(
                modifier = Modifier.padding(contentPadding),
                content = content,
            )
        }
    } else {
        Surface(
            modifier = modifier,
            shape = shape,
            color = colors.surface,
            contentColor = colors.text,
            tonalElevation = 0.dp,
            shadowElevation = shadowElevation,
            border = border,
        ) {
            Column(
                modifier = Modifier.padding(contentPadding),
                content = content,
            )
        }
    }
}
