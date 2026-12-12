package com.shettyh.rem.ui.theme

import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color

/**
 * Quiet Paper color tokens paired with rem's brand indigo accent and WCAG AA (>= 4.5:1)
 * FSRS grade palette across Light and Dark modes, mirroring `ios/RemApp/Theme/RemTokens.swift`.
 */
@Immutable
data class RemColors(
    val isDark: Boolean,
    val bg: Color,
    val bgInset: Color,
    val groupedBg: Color,
    val chrome: Color,
    val surface: Color,
    val surfaceInset: Color,
    val border: Color,
    val borderStrong: Color,
    val text: Color,
    val muted: Color,
    val faint: Color,
    val accent: Color,
    val accentHover: Color,
    val onAccent: Color,
    val accentTint: Color,
    val searchHighlightText: Color,
    val codeBg: Color,
    val codeFg: Color,
    val again: Color,
    val againBg: Color,
    val hard: Color,
    val hardBg: Color,
    val good: Color,
    val goodBg: Color,
    val easy: Color,
    val easyBg: Color,
    val danger: Color,
)

val RemLightColors = RemColors(
    isDark = false,
    bg = Color(0xFFFAF9F7),
    bgInset = Color(0xFFF2F0EC),
    groupedBg = Color(0xFFF4F3EF),
    chrome = Color(0xFFF2F0EC),
    surface = Color(0xFFFFFFFF),
    surfaceInset = Color(0xFFF5F4F0),
    border = Color(0xFFE5E2DC),
    borderStrong = Color(0xFFCFCBC3),
    text = Color(0xFF18181B),
    muted = Color(0xFF5A5854),
    faint = Color(0xFF7D7A74),
    accent = Color(0xFF5A47E8),
    accentHover = Color(0xFF4A39D6),
    onAccent = Color.White,
    accentTint = Color(0xFF5A47E8).copy(alpha = 0.11f),
    searchHighlightText = Color(0xFF4A39D6),
    codeBg = Color(0xFF1E1E22),
    codeFg = Color(0xFFECEAF6),
    again = Color(0xFFC8232C),
    againBg = Color(0xFFC8232C).copy(alpha = 0.11f),
    hard = Color(0xFFA35200),
    hardBg = Color(0xFFA35200).copy(alpha = 0.11f),
    good = Color(0xFF137A47),
    goodBg = Color(0xFF137A47).copy(alpha = 0.11f),
    easy = Color(0xFF5A47E8),
    easyBg = Color(0xFF5A47E8).copy(alpha = 0.11f),
    danger = Color(0xFFC8232C),
)

val RemDarkColors = RemColors(
    isDark = true,
    bg = Color(0xFF111113),
    bgInset = Color(0xFF18181C),
    groupedBg = Color(0xFF111113),
    chrome = Color(0xFF18181C),
    surface = Color(0xFF1C1C21),
    surfaceInset = Color(0xFF25252B),
    border = Color(0xFF2D2D35),
    borderStrong = Color(0xFF42424D),
    text = Color(0xFFF4F3F1),
    muted = Color(0xFFA6A4AE),
    faint = Color(0xFF7B7985),
    accent = Color(0xFF6F5DF4),
    accentHover = Color(0xFF8273FA),
    onAccent = Color.White,
    accentTint = Color(0xFF6F5DF4).copy(alpha = 0.20f),
    searchHighlightText = Color(0xFFC4BCFF),
    codeBg = Color(0xFF141416),
    codeFg = Color(0xFFECEAF6),
    again = Color(0xFFFF5C61),
    againBg = Color(0xFFFF5C61).copy(alpha = 0.18f),
    hard = Color(0xFFF59F3D),
    hardBg = Color(0xFFF59F3D).copy(alpha = 0.18f),
    good = Color(0xFF34C77B),
    goodBg = Color(0xFF34C77B).copy(alpha = 0.18f),
    easy = Color(0xFF6F5DF4),
    easyBg = Color(0xFF6F5DF4).copy(alpha = 0.20f),
    danger = Color(0xFFFF5C61),
)

object RemDeckPalette {
    val hexColors: List<String> = listOf(
        "#5a47e8",
        "#1e9b5e",
        "#d97914",
        "#dc2a2f",
        "#3ba0e8",
        "#6f6965",
    )

    fun parseHexColor(hexString: String?, fallback: Color = RemLightColors.accent): Color {
        val cleaned = hexString?.trim()?.removePrefix("#") ?: return fallback
        if (cleaned.length != 6) return fallback
        val rgb = cleaned.toLongOrNull(16) ?: return fallback
        return Color(0xFF000000L or rgb)
    }
}

val LocalRemColors = staticCompositionLocalOf { RemLightColors }
