package com.shettyh.rem.markdown

/**
 * Parsed `{{cN::answer}}` or `{{cN::answer::hint}}` span.
 */
data class ClozeSpan(
    val range: IntRange,
    val index: Int,
    val answer: String,
    val hint: String?,
)

/**
 * Japanese furigana token from `{base|reading}` or plain text (`reading == null`).
 */
data class RubyToken(
    val base: String,
    val reading: String?,
)

object ClozeParser {
    private fun isEscaped(text: String, pos: Int): Boolean {
        var backslashes = 0
        var cursor = pos - 1
        while (cursor >= 0 && text[cursor] == '\\') {
            backslashes++
            cursor--
        }
        return backslashes % 2 == 1
    }

    internal fun findInlineCodeSpanEnd(text: String, start: Int): Int? {
        if (start >= text.length || text[start] != '`') return null
        var endTicks = start
        while (endTicks < text.length && text[endTicks] == '`') {
            endTicks++
        }
        val tickCount = endTicks - start
        val tickStr = "`".repeat(tickCount)
        var search = endTicks
        while (search < text.length) {
            val found = text.indexOf(tickStr, search)
            if (found < 0) return null
            val after = found + tickCount
            val beforeOk = found == endTicks || text[found - 1] != '`'
            val afterOk = after == text.length || text[after] != '`'
            if (beforeOk && afterOk) {
                return after
            }
            search = after
        }
        return null
    }

    /**
     * Parses cloze spans within inline text, skipping inline code spans (`...`).
     * Supports nested braces (e.g., LaTeX `\frac{a}{b}` and furigana `{東京|とうきょう}`).
     */
    fun parseSpans(text: String): List<ClozeSpan> {
        val lastClose = text.lastIndexOf("}}")
        if (lastClose < 0) return emptyList()
        val scanLimit = lastClose + 2
        val spans = mutableListOf<ClozeSpan>()
        var i = 0

        while (i < lastClose) {
            if (text[i] == '`') {
                val codeEnd = findInlineCodeSpanEnd(text, i)
                if (codeEnd != null) {
                    i = codeEnd
                    continue
                }
                while (i < text.length && text[i] == '`') i++
                continue
            }

            if (i + 2 < text.length &&
                text[i] == '{' &&
                text[i + 1] == '{' &&
                (text[i + 2] == 'c' || text[i + 2] == 'C')
            ) {
                var numIdx = i + 3
                val numStart = numIdx
                while (numIdx < text.length && text[numIdx] in '0'..'9') {
                    numIdx++
                }
                if (numIdx > numStart &&
                    numIdx + 1 < text.length &&
                    text[numIdx] == ':' &&
                    text[numIdx + 1] == ':'
                ) {
                    val parsedIndex = text.substring(numStart, numIdx).toIntOrNull()
                    if (parsedIndex != null && parsedIndex >= 1) {
                        val bodyStart = numIdx + 2
                        val match = scanBody(text, bodyStart, scanLimit)
                        if (match != null) {
                            spans.add(
                                ClozeSpan(
                                    range = i until match.closeEnd,
                                    index = parsedIndex,
                                    answer = match.answer,
                                    hint = match.hint,
                                ),
                            )
                            i = match.closeEnd
                            continue
                        }
                    }
                }
            }
            i++
        }
        return spans
    }

    private data class BodyMatch(
        val answer: String,
        val hint: String?,
        val closeEnd: Int,
    )

    private fun scanBody(text: String, bodyStart: Int, limit: Int): BodyMatch? {
        var depth = 0
        var hintSep: Int? = null
        var j = bodyStart

        while (j < limit) {
            val ch = text[j]
            if (ch == '{' && !isEscaped(text, j)) {
                depth++
                j++
                continue
            }
            if (ch == '}' && !isEscaped(text, j)) {
                if (depth == 0) {
                    if (j + 1 < limit && text[j + 1] == '}') {
                        val closeEnd = j + 2
                        return if (hintSep != null) {
                            val answer = text.substring(bodyStart, hintSep)
                            val hintRaw = text.substring(hintSep + 2, j).trim()
                            BodyMatch(answer, hintRaw.ifEmpty { null }, closeEnd)
                        } else {
                            BodyMatch(text.substring(bodyStart, j), null, closeEnd)
                        }
                    }
                }
                depth = (depth - 1).coerceAtLeast(0)
                j++
                continue
            }
            if (depth == 0 && hintSep == null && ch == ':' && j + 1 < limit && text[j + 1] == ':') {
                hintSep = j
                j += 2
                continue
            }
            j++
        }
        return null
    }

    /**
     * Extracts sorted distinct 1-based cloze indices from full Markdown, ignoring fenced
     * code blocks and inline code spans.
     */
    fun extractIndices(markdown: String): List<Int> {
        val outsideCode = stripFencedCodeBlocks(markdown)
        return parseSpans(outsideCode)
            .asSequence()
            .map { it.index }
            .distinct()
            .sorted()
            .toList()
    }

    fun nextIndex(markdown: String): Int = (extractIndices(markdown).lastOrNull() ?: 0) + 1

    fun stripMarkup(text: String): String {
        val spans = parseSpans(text)
        if (spans.isEmpty()) return text
        val out = StringBuilder(text.length)
        var cursor = 0
        for (span in spans) {
            out.append(text, cursor, span.range.first)
            out.append(span.answer)
            cursor = span.range.last + 1
        }
        out.append(text, cursor, text.length)
        return out.toString()
    }

    private fun stripFencedCodeBlocks(markdown: String): String {
        val normalized = markdown.replace("\r\n", "\n").replace('\r', '\n')
        val lines = normalized.split('\n')
        val out = mutableListOf<String>()
        var i = 0
        while (i < lines.size) {
            val opener = OcclusionParser.parseFenceOpener(lines[i])
            if (opener != null) {
                i++
                while (i < lines.size) {
                    if (OcclusionParser.isFenceCloser(lines[i], opener.fenceChar, opener.fenceLen)) {
                        i++
                        break
                    }
                    i++
                }
                continue
            }
            out.add(lines[i])
            i++
        }
        return out.joinToString("\n")
    }
}

object RubyParser {
    /**
     * Splits inline text into `{base|reading}` ruby tokens and plain text tokens.
     * Malformed patterns (`{empty|}`, `{|reading}`, `{a|b|c}`, `{{nested|x}}`) remain literal text.
     */
    fun splitTokens(text: String): List<RubyToken> {
        if (text.isEmpty()) return emptyList()
        if (!text.contains('{') || !text.contains('|')) {
            return listOf(RubyToken(base = text, reading = null))
        }
        val tokens = mutableListOf<RubyToken>()
        val plain = StringBuilder()
        var i = 0

        fun flushPlain() {
            if (plain.isNotEmpty()) {
                tokens.add(RubyToken(base = plain.toString(), reading = null))
                plain.clear()
            }
        }

        while (i < text.length) {
            if (text[i] == '{') {
                // Reject nested opening braces such as `{{nested|x}}`
                val precededByOpen = i > 0 && text[i - 1] == '{'
                val followedByOpen = i + 1 < text.length && text[i + 1] == '{'
                if (!precededByOpen && !followedByOpen) {
                    val closeIdx = text.indexOf('}', i + 1)
                    if (closeIdx > i + 1) {
                        val inner = text.substring(i + 1, closeIdx)
                        val pipeIdx = inner.indexOf('|')
                        val hasValidPipe = pipeIdx >= 0 && inner.indexOf('|', pipeIdx + 1) < 0
                        if (!inner.contains('{') && !inner.contains('\n') && hasValidPipe) {
                            val base = inner.substring(0, pipeIdx).trim()
                            val reading = inner.substring(pipeIdx + 1).trim()
                            if (base.isNotEmpty() && reading.isNotEmpty()) {
                                flushPlain()
                                tokens.add(RubyToken(base = base, reading = reading))
                                i = closeIdx + 1
                                continue
                            }
                        }
                    }
                }
            }
            plain.append(text[i])
            i++
        }
        flushPlain()
        return tokens
    }

    /**
     * Strips `{base|reading}` outside inline code spans into plain `base` text.
     */
    fun stripMarkup(text: String): String {
        if (!text.contains('{') || !text.contains('|')) return text
        val out = StringBuilder(text.length)
        val buf = StringBuilder()
        var i = 0

        fun flushBuf() {
            if (buf.isNotEmpty()) {
                for (token in splitTokens(buf.toString())) {
                    out.append(token.base)
                }
                buf.clear()
            }
        }

        while (i < text.length) {
            if (text[i] == '`') {
                val codeEnd = ClozeParser.findInlineCodeSpanEnd(text, i)
                if (codeEnd != null) {
                    flushBuf()
                    out.append(text, i, codeEnd)
                    i = codeEnd
                    continue
                }
                while (i < text.length && text[i] == '`') {
                    buf.append(text[i])
                    i++
                }
                continue
            }
            buf.append(text[i])
            i++
        }
        flushBuf()
        return out.toString()
    }
}
