package com.shettyh.rem.features.capture

import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import com.shettyh.rem.ui.theme.RemColors

enum class CardFormatAction {
    Bold,
    Italic,
    Code,
    Cloze,
    Math,
    Heading,
    BulletList,
}

/**
 * Pure Markdown / Cloze editing & formatting utilities for Quick Capture and Card Editor.
 */
object MarkdownEditorFormatting {
    private val CLOZE_REGEX = Regex("""\{\{c(\d+)::([\s\S]*?)\}\}""")
    private val ASSET_HASH_REGEX = Regex("""asset:([0-9a-f]{64})""")

    /**
     * Extracts sorted, distinct positive 1-based cloze deletion indices (`{{cN::...}}`).
     */
    fun extractClozeIndices(markdown: String): List<Int> {
        if (!markdown.contains("{{")) return emptyList()
        val indices = sortedSetOf<Int>()
        for (match in CLOZE_REGEX.findAll(markdown)) {
            val idx = match.groupValues[1].toIntOrNull() ?: continue
            if (idx >= 1) indices.add(idx)
        }
        return indices.toList()
    }

    /**
     * Returns the next auto-incrementing cloze index for [markdown] (`highest + 1`, or `1`).
     */
    fun nextClozeIndex(markdown: String): Int {
        val highest = extractClozeIndices(markdown).maxOrNull() ?: 0
        return if (highest < Int.MAX_VALUE) highest + 1 else Int.MAX_VALUE
    }

    /**
     * Replaces `{{cN::answer::hint}}` or `{{cN::answer}}` with plain `answer`.
     */
    fun stripClozeSyntax(markdown: String): String {
        if (!markdown.contains("{{")) return markdown
        return CLOZE_REGEX.replace(markdown) { match ->
            val body = match.groupValues[2]
            val hintSeparator = body.indexOf("::")
            if (hintSeparator >= 0) body.substring(0, hintSeparator) else body
        }
    }

    fun extractAssetHashes(markdown: String): List<String> {
        return ASSET_HASH_REGEX.findAll(markdown)
            .map { it.groupValues[1] }
            .distinct()
            .toList()
    }

    fun removeAssetReference(hash: String, markdown: String): String {
        val escaped = Regex.escape("asset:$hash")
        val imageRegex = Regex("""!\[[^\]]*\]\($escaped(?:#(?:left|center|right))?\)""")
        val linkRegex = Regex("""\[[^\]]*\]\($escaped\)""")
        return markdown
            .replace(imageRegex, "")
            .replace(linkRegex, "")
            .replace(Regex("""\n{3,}"""), "\n\n")
            .trim()
    }

    /**
     * Applies a formatting toolbar action to [value], preserving selection or placing the cursor
     * cleanly inside newly inserted delimiters.
     */
    fun applyAction(
        value: TextFieldValue,
        action: CardFormatAction,
        clozeIndex: Int = nextClozeIndex(value.text),
    ): TextFieldValue {
        val text = value.text
        val start = value.selection.min.coerceIn(0, text.length)
        val end = value.selection.max.coerceIn(start, text.length)
        val selected = text.substring(start, end)

        return when (action) {
            CardFormatAction.Bold -> wrapSelection(text, start, end, "**", "**")
            CardFormatAction.Italic -> wrapSelection(text, start, end, "*", "*")
            CardFormatAction.Code -> {
                if (selected.contains('\n')) {
                    wrapSelection(text, start, end, "```\n", "\n```")
                } else {
                    wrapSelection(text, start, end, "`", "`")
                }
            }
            CardFormatAction.Cloze -> {
                val safeIndex = clozeIndex.coerceAtLeast(1)
                wrapSelection(text, start, end, "{{c$safeIndex::", "}}")
            }
            CardFormatAction.Math -> wrapSelection(text, start, end, "$", "$")
            CardFormatAction.Heading -> prefixLines(text, start, end, "## ")
            CardFormatAction.BulletList -> prefixLines(text, start, end, "- ")
        }
    }

    fun insertAtSelection(value: TextFieldValue, snippet: String): TextFieldValue {
        val text = value.text
        val start = value.selection.min.coerceIn(0, text.length)
        val end = value.selection.max.coerceIn(start, text.length)
        val updated = buildString(text.length + snippet.length) {
            append(text, 0, start)
            append(snippet)
            append(text, end, text.length)
        }
        val cursor = start + snippet.length
        return TextFieldValue(text = updated, selection = TextRange(cursor))
    }

    private fun wrapSelection(
        text: String,
        start: Int,
        end: Int,
        prefix: String,
        suffix: String,
    ): TextFieldValue {
        val selected = text.substring(start, end)
        val updated = buildString(text.length + prefix.length + suffix.length) {
            append(text, 0, start)
            append(prefix)
            append(selected)
            append(suffix)
            append(text, end, text.length)
        }
        val newSelection = if (selected.isEmpty()) {
            TextRange(start + prefix.length)
        } else {
            TextRange(start + prefix.length, start + prefix.length + selected.length)
        }
        return TextFieldValue(text = updated, selection = newSelection)
    }

    private fun prefixLines(
        text: String,
        start: Int,
        end: Int,
        prefix: String,
    ): TextFieldValue {
        val lineStart = text.lastIndexOf('\n', (start - 1).coerceAtLeast(0))
            .let { if (it < 0 || start == 0) 0 else it + 1 }
        val lineEnd = text.indexOf('\n', end).let { if (it < 0) text.length else it }
        val block = text.substring(lineStart, lineEnd)
        val lines = block.split('\n')
        val allPrefixed = lines.all { it.startsWith(prefix) }
        val transformedLines = if (allPrefixed) {
            lines.map { it.removePrefix(prefix) }
        } else {
            lines.map { if (it.startsWith(prefix)) it else "$prefix$it" }
        }
        val replaced = transformedLines.joinToString("\n")
        val updated = buildString(text.length + replaced.length) {
            append(text, 0, lineStart)
            append(replaced)
            append(text, lineEnd, text.length)
        }
        val delta = replaced.length - block.length
        val newCursor = (end + delta).coerceIn(0, updated.length)
        return TextFieldValue(text = updated, selection = TextRange(newCursor))
    }
}

/**
 * Identity-mapped syntax-tinted Markdown [VisualTransformation] for card editors.
 * Highlights Cloze deletions, LaTeX math, inline & fenced code, headings, bold/italic,
 * furigana, and content-addressed asset references without changing character offsets.
 */
class MarkdownSyntaxVisualTransformation(
    private val colors: RemColors,
) : VisualTransformation {

    override fun filter(text: AnnotatedString): TransformedText {
        val raw = text.text
        if (raw.isEmpty()) {
            return TransformedText(text, OffsetMapping.Identity)
        }
        val styled = buildAnnotatedString {
            append(raw)

            val syntaxStyle = SpanStyle(
                color = colors.faint,
                fontFamily = FontFamily.Monospace,
            )
            val clozeStyle = SpanStyle(
                color = colors.searchHighlightText,
                background = colors.accentTint,
                fontWeight = FontWeight.Medium,
            )
            val mathStyle = SpanStyle(
                color = colors.accent,
                background = colors.accentTint,
                fontStyle = FontStyle.Italic,
            )
            val codeStyle = SpanStyle(
                fontFamily = FontFamily.Monospace,
                background = colors.surfaceInset,
                color = colors.text,
            )
            val boldStyle = SpanStyle(fontWeight = FontWeight.Bold)
            val italicStyle = SpanStyle(fontStyle = FontStyle.Italic)
            val headingStyle = SpanStyle(fontWeight = FontWeight.SemiBold, color = colors.text)
            val assetStyle = SpanStyle(
                color = colors.accent,
                fontFamily = FontFamily.Monospace,
            )

            // 1. Track fenced code blocks & line-level headings/lists
            var inFence = false
            var lineStart = 0
            while (lineStart <= raw.length) {
                val nl = raw.indexOf('\n', lineStart)
                val lineEnd = if (nl < 0) raw.length else nl
                val line = raw.substring(lineStart, lineEnd)
                val trimmedStart = line.trimStart()
                if (trimmedStart.startsWith("```") || trimmedStart.startsWith("~~~")) {
                    addStyle(syntaxStyle, lineStart, lineEnd)
                    inFence = !inFence
                } else if (inFence) {
                    addStyle(codeStyle, lineStart, lineEnd)
                } else {
                    val headingMatch = HEADING_LINE_REGEX.find(line)
                    if (headingMatch != null) {
                        val markerEnd = lineStart + headingMatch.groupValues[1].length
                        addStyle(syntaxStyle, lineStart, markerEnd)
                        addStyle(headingStyle, markerEnd, lineEnd)
                    } else {
                        val listMatch = LIST_LINE_REGEX.find(line)
                        if (listMatch != null) {
                            addStyle(syntaxStyle, lineStart, lineStart + listMatch.value.length)
                        }
                    }
                }
                if (nl < 0) break
                lineStart = nl + 1
            }

            // 2. Inline code `...`
            for (match in INLINE_CODE_REGEX.findAll(raw)) {
                addStyle(codeStyle, match.range.first, match.range.last + 1)
                addStyle(syntaxStyle, match.range.first, match.range.first + 1)
                addStyle(syntaxStyle, match.range.last, match.range.last + 1)
            }

            // 3. Cloze {{cN::answer::hint}}
            for (match in CLOZE_REGEX.findAll(raw)) {
                val start = match.range.first
                val end = match.range.last + 1
                addStyle(clozeStyle, start, end)
                val openEnd = start + 3 + match.groupValues[1].length + 2 // "{{c" + N + "::"
                if (openEnd <= end) {
                    addStyle(syntaxStyle, start, openEnd)
                }
                if (end - 2 >= start) {
                    addStyle(syntaxStyle, end - 2, end)
                }
            }

            // 4. Display & inline math ($$...$$ and $...$)
            for (match in DISPLAY_MATH_REGEX.findAll(raw)) {
                addStyle(mathStyle, match.range.first, match.range.last + 1)
            }
            for (match in INLINE_MATH_REGEX.findAll(raw)) {
                addStyle(mathStyle, match.range.first, match.range.last + 1)
            }

            // 5. Bold **...** and italic *...*
            for (match in BOLD_REGEX.findAll(raw)) {
                val start = match.range.first
                val end = match.range.last + 1
                addStyle(boldStyle, start + 2, end - 2)
                addStyle(syntaxStyle, start, start + 2)
                addStyle(syntaxStyle, end - 2, end)
            }
            for (match in ITALIC_REGEX.findAll(raw)) {
                val start = match.range.first
                val end = match.range.last + 1
                addStyle(italicStyle, start + 1, end - 1)
                addStyle(syntaxStyle, start, start + 1)
                addStyle(syntaxStyle, end - 1, end)
            }

            // 6. Asset references ![...](asset:...) and [...](asset:...)
            for (match in ASSET_LINK_REGEX.findAll(raw)) {
                addStyle(assetStyle, match.range.first, match.range.last + 1)
            }
        }
        return TransformedText(styled, OffsetMapping.Identity)
    }

    companion object {
        private val HEADING_LINE_REGEX = Regex("""^(#{1,6}\s+)""")
        private val LIST_LINE_REGEX = Regex("""^(\s*(?:[-*+]|\d+\.)\s+)""")
        private val INLINE_CODE_REGEX = Regex("""`[^`\n]+`""")
        private val CLOZE_REGEX = Regex("""\{\{c(\d+)::[\s\S]*?\}\}""")
        private val DISPLAY_MATH_REGEX = Regex("""\$\$[\s\S]+?\$\$""")
        private val INLINE_MATH_REGEX = Regex("""(?<!\$)\$(?!\$)([^\n$]+?)(?<!\$)\$(?!\$)""")
        private val BOLD_REGEX = Regex("""\*\*[^*\n]+?\*\*""")
        private val ITALIC_REGEX = Regex("""(?<!\*)\*(?!\*)([^*\n]+?)(?<!\*)\*(?!\*)""")
        private val ASSET_LINK_REGEX = Regex("""!?\[[^\]]*\]\(asset:[0-9a-f]{64}(?:#(?:left|center|right))?\)""")
    }
}
