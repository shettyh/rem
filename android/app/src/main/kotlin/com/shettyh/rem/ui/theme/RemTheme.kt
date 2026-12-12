package com.shettyh.rem.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * True when RemNavHost renders the leading NavigationRail (>= 600.dp) with its own
 * persistent Settings anchor. Top-level screens suppress their duplicate TopAppBar
 * Settings gear icon when this is true.
 */
val LocalShowRailNavigation = staticCompositionLocalOf { false }

object RemLayout {
    /** Unified Quiet Paper readable measure cap across Today, Review, Stats, and Search on tablets/foldables. */
    val contentMeasure: Dp = 760.dp
    val readingMeasure: Dp = contentMeasure
    /** Capped width for single-action CTAs (e.g. Show Answer, Auth buttons, Empty-State CTAs) on wide screens. */
    val compactActionMaxWidth: Dp = 380.dp
    val hairline: Dp = 0.5.dp
    val radiusSm: Dp = 8.dp
    val radiusMd: Dp = 12.dp
    val radiusLg: Dp = 20.dp
}

object RemDocs {
    const val SELF_HOSTING_GUIDE_URL = "https://github.com/shettyh/rem/blob/main/sync-server/README.md"
    const val PRIVACY_POLICY_URL = "https://rem-sync.shettyh.fyi/privacy"
    const val TERMS_OF_USE_URL = "https://rem-sync.shettyh.fyi/terms"
    const val SUPPORT_URL = "https://rem-sync.shettyh.fyi/support"
    const val PLAY_SUBSCRIPTIONS_URL = "https://play.google.com/store/account/subscriptions"
}

val RemShapes = Shapes(
    small = RoundedCornerShape(RemLayout.radiusSm),
    medium = RoundedCornerShape(RemLayout.radiusMd),
    large = RoundedCornerShape(RemLayout.radiusLg),
)

private val QuietPaperLightScheme = lightColorScheme(
    primary = RemLightColors.accent,
    onPrimary = RemLightColors.onAccent,
    primaryContainer = RemLightColors.accentTint,
    onPrimaryContainer = RemLightColors.accentHover,
    secondary = RemLightColors.muted,
    onSecondary = RemLightColors.surface,
    secondaryContainer = RemLightColors.surfaceInset,
    onSecondaryContainer = RemLightColors.text,
    tertiary = RemLightColors.good,
    onTertiary = RemLightColors.onAccent,
    background = RemLightColors.bg,
    onBackground = RemLightColors.text,
    surface = RemLightColors.surface,
    onSurface = RemLightColors.text,
    surfaceVariant = RemLightColors.surfaceInset,
    onSurfaceVariant = RemLightColors.muted,
    surfaceContainerLowest = RemLightColors.surface,
    surfaceContainerLow = RemLightColors.bg,
    surfaceContainer = RemLightColors.groupedBg,
    surfaceContainerHigh = RemLightColors.bgInset,
    surfaceContainerHighest = RemLightColors.surfaceInset,
    outline = RemLightColors.borderStrong,
    outlineVariant = RemLightColors.border,
    error = RemLightColors.danger,
    onError = RemLightColors.onAccent,
    errorContainer = RemLightColors.againBg,
    onErrorContainer = RemLightColors.again,
)

private val QuietPaperDarkScheme = darkColorScheme(
    primary = RemDarkColors.accent,
    onPrimary = RemDarkColors.onAccent,
    primaryContainer = RemDarkColors.accentTint,
    onPrimaryContainer = RemDarkColors.searchHighlightText,
    secondary = RemDarkColors.muted,
    onSecondary = RemDarkColors.bg,
    secondaryContainer = RemDarkColors.surfaceInset,
    onSecondaryContainer = RemDarkColors.text,
    tertiary = RemDarkColors.good,
    onTertiary = RemDarkColors.bg,
    background = RemDarkColors.bg,
    onBackground = RemDarkColors.text,
    surface = RemDarkColors.surface,
    onSurface = RemDarkColors.text,
    surfaceVariant = RemDarkColors.surfaceInset,
    onSurfaceVariant = RemDarkColors.muted,
    surfaceContainerLowest = RemDarkColors.bg,
    surfaceContainerLow = RemDarkColors.chrome,
    surfaceContainer = RemDarkColors.surface,
    surfaceContainerHigh = RemDarkColors.surfaceInset,
    surfaceContainerHighest = RemDarkColors.border,
    outline = RemDarkColors.borderStrong,
    outlineVariant = RemDarkColors.border,
    error = RemDarkColors.danger,
    onError = RemDarkColors.bg,
    errorContainer = RemDarkColors.againBg,
    onErrorContainer = RemDarkColors.again,
)

object RemThemeTokens {
    val colors: RemColors
        @Composable
        @ReadOnlyComposable
        get() = LocalRemColors.current

    val cardTextSize: CardTextSize
        @Composable
        @ReadOnlyComposable
        get() = LocalCardTextSize.current
}

/**
 * Quiet Paper Material 3 theme. Intentionally avoids dynamic wallpaper tinting so brand indigo
 * and semantic FSRS grade colors maintain WCAG AA contrast in both Light and Dark modes.
 */
@Composable
fun RemTheme(
    appearance: AppAppearance = AppAppearance.System,
    cardTextSize: CardTextSize = CardTextSize.Default,
    content: @Composable () -> Unit,
) {
    val darkTheme = when (appearance) {
        AppAppearance.System -> isSystemInDarkTheme()
        AppAppearance.Light -> false
        AppAppearance.Dark -> true
    }
    val remColors = if (darkTheme) RemDarkColors else RemLightColors
    val m3Scheme = if (darkTheme) QuietPaperDarkScheme else QuietPaperLightScheme

    CompositionLocalProvider(
        LocalRemColors provides remColors,
        LocalCardTextSize provides cardTextSize,
    ) {
        MaterialTheme(
            colorScheme = m3Scheme,
            typography = RemTypography,
            shapes = RemShapes,
            content = content,
        )
    }
}

fun Modifier.remReadableMeasure(maxWidth: Dp = RemLayout.contentMeasure): Modifier =
    this
        .fillMaxWidth()
        .widthIn(max = maxWidth)
