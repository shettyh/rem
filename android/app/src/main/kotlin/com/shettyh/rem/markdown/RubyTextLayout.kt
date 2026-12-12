package com.shettyh.rem.markdown

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlin.math.max

/**
 * Custom Compose ruby `Layout` placing [reading] centered directly above [base]
 * without clipping or distorting surrounding line flow.
 */
@Composable
fun RubyTokenLayout(
    base: String,
    reading: String,
    baseStyle: TextStyle,
    readingColor: Color,
    modifier: Modifier = Modifier,
) {
    val readingFontSize = (baseStyle.fontSize.value * 0.56f).coerceAtLeast(9f).sp
    val readingStyle = baseStyle.copy(
        fontSize = readingFontSize,
        lineHeight = (readingFontSize.value * 1.15f).sp,
        fontWeight = FontWeight.Normal,
        color = readingColor,
    )

    Layout(
        content = {
            Text(
                text = reading,
                style = readingStyle,
                maxLines = 1,
                softWrap = false,
            )
            Text(
                text = base,
                style = baseStyle,
                maxLines = 1,
                softWrap = false,
            )
        },
        modifier = modifier.semantics(mergeDescendants = true) {
            contentDescription = "$base ($reading)"
        },
    ) { measurables, constraints ->
        val loose = constraints.copy(minWidth = 0, minHeight = 0)
        val readingPlaceable = measurables[0].measure(loose)
        val basePlaceable = measurables[1].measure(loose)
        val gapPx = 1.dp.roundToPx()
        val width = max(readingPlaceable.width, basePlaceable.width)
        val height = readingPlaceable.height + gapPx + basePlaceable.height

        layout(width, height) {
            val readingX = (width - readingPlaceable.width) / 2
            val baseX = (width - basePlaceable.width) / 2
            readingPlaceable.placeRelative(readingX, 0)
            basePlaceable.placeRelative(baseX, readingPlaceable.height + gapPx)
        }
    }
}

/**
 * Renders a list of parsed [InlineSpan]s inside a single flowing Compose [Text] with
 * `InlineTextContent` placeholders for Japanese furigana (`RubyTokenLayout`) and offline
 * inline LaTeX math (`InlineMathContent`), plus styling for bold, italic, strikethrough,
 * inline code, clickable links, and active cloze pills.
 */
@Composable
fun RichInlineText(
    spans: List<InlineSpan>,
    baseStyle: TextStyle,
    modifier: Modifier = Modifier,
    textColor: Color = RemThemeTokens.colors.text,
) {
    val colors = RemThemeTokens.colors
    val density = LocalDensity.current
    val textMeasurer = rememberTextMeasurer()
    val effectiveStyle = baseStyle.copy(color = textColor)
    val baseFontSizeSp = effectiveStyle.fontSize.value.takeIf { it > 0f } ?: 16f

    val (annotated, inlineContentMap) = remember(spans, effectiveStyle, colors, density, textMeasurer) {
        val contentMap = mutableMapOf<String, InlineTextContent>()
        var inlineIdCounter = 0

        fun nextId(prefix: String): String = "${prefix}_${inlineIdCounter++}"

        fun AnnotatedString.Builder.appendSpans(
            items: List<InlineSpan>,
            activeStyle: TextStyle,
            inClozeReveal: Boolean,
        ) {
            for (span in items) {
                when (span) {
                    is InlineSpan.Text -> append(span.text)

                    is InlineSpan.Bold -> {
                        val nextStyle = activeStyle.copy(fontWeight = FontWeight.Bold)
                        withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
                            appendSpans(span.children, nextStyle, inClozeReveal)
                        }
                    }

                    is InlineSpan.Italic -> {
                        val nextStyle = activeStyle.copy(fontStyle = FontStyle.Italic)
                        withStyle(SpanStyle(fontStyle = FontStyle.Italic)) {
                            appendSpans(span.children, nextStyle, inClozeReveal)
                        }
                    }

                    is InlineSpan.BoldItalic -> {
                        val nextStyle = activeStyle.copy(
                            fontWeight = FontWeight.Bold,
                            fontStyle = FontStyle.Italic,
                        )
                        withStyle(
                            SpanStyle(
                                fontWeight = FontWeight.Bold,
                                fontStyle = FontStyle.Italic,
                            ),
                        ) {
                            appendSpans(span.children, nextStyle, inClozeReveal)
                        }
                    }

                    is InlineSpan.Strikethrough -> {
                        val nextStyle = activeStyle.copy(textDecoration = TextDecoration.LineThrough)
                        withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) {
                            appendSpans(span.children, nextStyle, inClozeReveal)
                        }
                    }

                    is InlineSpan.Code -> {
                        withStyle(
                            SpanStyle(
                                fontFamily = FontFamily.Monospace,
                                fontSize = (baseFontSizeSp * 0.85f).coerceAtLeast(11.5f).sp,
                                background = colors.surfaceInset,
                                color = if (inClozeReveal) colors.accent else colors.text,
                            ),
                        ) {
                            append("\u00A0${span.text}\u00A0")
                        }
                    }

                    is InlineSpan.Link -> {
                        val safeUrl = span.url.takeIf {
                            it.startsWith("https://", ignoreCase = true) ||
                                it.startsWith("http://", ignoreCase = true) ||
                                it.startsWith("mailto:", ignoreCase = true)
                        }
                        if (safeUrl != null) {
                            withLink(
                                LinkAnnotation.Url(
                                    url = safeUrl,
                                    styles = TextLinkStyles(
                                        style = SpanStyle(
                                            color = colors.accent,
                                            textDecoration = TextDecoration.Underline,
                                        ),
                                    ),
                                ),
                            ) {
                                append(span.text)
                            }
                        } else {
                            withStyle(SpanStyle(color = colors.accent)) {
                                append(span.text)
                            }
                        }
                    }

                    is InlineSpan.ClozeBlank -> {
                        withStyle(
                            SpanStyle(
                                color = colors.accent,
                                background = colors.accentTint,
                                fontWeight = FontWeight.SemiBold,
                            ),
                        ) {
                            append("\u00A0${span.placeholder}\u00A0")
                        }
                    }

                    is InlineSpan.ClozeReveal -> {
                        val revealStyle = activeStyle.copy(
                            color = colors.accent,
                            fontWeight = FontWeight.SemiBold,
                        )
                        withStyle(
                            SpanStyle(
                                color = colors.accent,
                                background = colors.accentTint,
                                fontWeight = FontWeight.SemiBold,
                            ),
                        ) {
                            append("\u00A0")
                            appendSpans(span.children, revealStyle, inClozeReveal = true)
                            append("\u00A0")
                        }
                    }

                    is InlineSpan.Ruby -> {
                        val id = nextId("ruby")
                        val rubyBaseStyle = activeStyle.copy(
                            color = if (inClozeReveal) colors.accent else activeStyle.color,
                        )
                        val readingSizeSp = (baseFontSizeSp * 0.56f).coerceAtLeast(9f)
                        val readingStyle = rubyBaseStyle.copy(
                            fontSize = readingSizeSp.sp,
                            lineHeight = (readingSizeSp * 1.15f).sp,
                            fontWeight = FontWeight.Normal,
                            color = colors.muted,
                        )
                        val baseMeasure = textMeasurer.measure(
                            text = span.base,
                            style = rubyBaseStyle,
                            maxLines = 1,
                            softWrap = false,
                        )
                        val readingMeasure = textMeasurer.measure(
                            text = span.reading,
                            style = readingStyle,
                            maxLines = 1,
                            softWrap = false,
                        )
                        val gapPx = with(density) { 1.dp.roundToPx() }
                        val padPx = with(density) { 2.dp.roundToPx() }
                        val totalWidthPx = max(baseMeasure.size.width, readingMeasure.size.width) + padPx
                        val totalHeightPx = readingMeasure.size.height + gapPx + baseMeasure.size.height
                        val widthSp = with(density) { totalWidthPx.toSp() }
                        val heightSp = with(density) { totalHeightPx.toSp() }

                        contentMap[id] = InlineTextContent(
                            placeholder = Placeholder(
                                width = widthSp,
                                height = heightSp,
                                placeholderVerticalAlign = PlaceholderVerticalAlign.TextBottom,
                            ),
                        ) {
                            RubyTokenLayout(
                                base = span.base,
                                reading = span.reading,
                                baseStyle = rubyBaseStyle,
                                readingColor = colors.muted,
                            )
                        }
                        appendInlineContent(id = id, alternateText = "${span.base}(${span.reading})")
                    }

                    is InlineSpan.InlineMath -> {
                        val id = nextId("math")
                        val formatted = LatexMathFormatter.formatUnicode(span.latex)
                        val mathColor = if (inClozeReveal) colors.accent else activeStyle.color
                        val mathStyle = TextStyle(
                            fontFamily = FontFamily.Serif,
                            fontStyle = FontStyle.Italic,
                            fontSize = baseFontSizeSp.sp,
                            lineHeight = (baseFontSizeSp * 1.25f).sp,
                            color = mathColor,
                        )
                        val measured = textMeasurer.measure(
                            text = formatted.ifEmpty { " " },
                            style = mathStyle,
                            maxLines = 1,
                            softWrap = false,
                        )
                        val padPx = with(density) { 4.dp.roundToPx() }
                        val widthSp = with(density) { (measured.size.width + padPx).toSp() }
                        val heightSp = with(density) { measured.size.height.toSp() }

                        contentMap[id] = InlineTextContent(
                            placeholder = Placeholder(
                                width = widthSp,
                                height = heightSp,
                                placeholderVerticalAlign = PlaceholderVerticalAlign.TextCenter,
                            ),
                        ) {
                            Box {
                                InlineMathContent(
                                    latex = span.latex,
                                    fontSizeSp = baseFontSizeSp,
                                    textColor = mathColor,
                                )
                            }
                        }
                        appendInlineContent(id = id, alternateText = formatted)
                    }
                }
            }
        }

        val built = buildAnnotatedString {
            appendSpans(spans, effectiveStyle, inClozeReveal = false)
        }
        built to contentMap.toMap()
    }

    Text(
        text = annotated,
        style = effectiveStyle,
        inlineContent = inlineContentMap,
        modifier = modifier,
    )
}
