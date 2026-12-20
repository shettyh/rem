package com.shettyh.rem.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp

enum class AppAppearance(val key: String, val label: String) {
    System("system", "System"),
    Light("light", "Light"),
    Dark("dark", "Dark");

    companion object {
        fun fromKey(key: String?): AppAppearance =
            entries.firstOrNull { it.key == key } ?: System
    }
}

enum class CardTextSize(
    val key: String,
    val shortLabel: String,
    val menuLabel: String,
    val textScale: Float,
    val questionSizeSp: TextUnit,
    val revealedQuestionSizeSp: TextUnit,
    val answerSizeSp: TextUnit,
    val codeSizeSp: TextUnit,
) {
    Compact(
        key = "compact",
        shortLabel = "S",
        menuLabel = "Small",
        textScale = 0.88f,
        questionSizeSp = 19.sp,
        revealedQuestionSizeSp = 15.sp,
        answerSizeSp = 15.sp,
        codeSizeSp = 12.sp,
    ),
    Default(
        key = "default",
        shortLabel = "M",
        menuLabel = "Medium",
        textScale = 1.0f,
        questionSizeSp = 22.sp,
        revealedQuestionSizeSp = 17.sp,
        answerSizeSp = 17.sp,
        codeSizeSp = 13.sp,
    ),
    Large(
        key = "large",
        shortLabel = "L",
        menuLabel = "Large",
        textScale = 1.18f,
        questionSizeSp = 26.sp,
        revealedQuestionSizeSp = 19.sp,
        answerSizeSp = 19.sp,
        codeSizeSp = 14.5.sp,
    );

    companion object {
        fun fromKey(key: String?): CardTextSize =
            entries.firstOrNull { it.key == key } ?: Default
    }
}

val LocalCardTextSize = staticCompositionLocalOf { CardTextSize.Default }

/** Applies tabular numerals ("tnum") so counters, timers, and KPIs never jitter. */
fun TextStyle.tabularNums(): TextStyle = copy(fontFeatureSettings = "tnum")

val RemTypography = Typography(
    displaySmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 32.sp,
        lineHeight = 38.sp,
        letterSpacing = (-0.5).sp,
    ),
    headlineMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 24.sp,
        lineHeight = 30.sp,
        letterSpacing = (-0.3).sp,
    ),
    headlineSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 20.sp,
        lineHeight = 26.sp,
        letterSpacing = (-0.2).sp,
    ),
    titleLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 18.sp,
        lineHeight = 24.sp,
    ),
    titleMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 16.sp,
        lineHeight = 22.sp,
    ),
    titleSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 14.sp,
        lineHeight = 20.sp,
    ),
    bodyLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 16.sp,
        lineHeight = 24.sp,
    ),
    bodyMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp,
    ),
    bodySmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 12.sp,
        lineHeight = 16.sp,
    ),
    labelLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 14.sp,
        lineHeight = 20.sp,
    ),
    labelMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
    ),
    labelSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 11.sp,
        lineHeight = 14.sp,
    ),
)
