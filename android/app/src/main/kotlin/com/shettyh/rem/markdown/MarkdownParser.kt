package com.shettyh.rem.markdown

/**
 * Complete Markdown block & inline parser with cross-platform parity against
 * `docs/fixtures/markdown_parity.json`, `ios/RemApp/Markdown/MarkdownBlockParser.swift`,
 * and `rem-core/src/occlusion.rs`.
 */
object MarkdownParser {
    private val inlineMediaRegex = Regex("""(!?)\[([^\]]*)]\(([^)\s]+)\)""")
    private val plainImgRegex = Regex("""!\[([^\]]*)]\([^)]+\)""")
    private val plainLinkRegex = Regex("""\[([^\]]+)]\([^)]+\)""")

    fun parseBlocks(markdown: String): List<MarkdownBlock> {
        val normalized = LatexMathFormatter.normalizeDelimiters(markdown)
            .replace("\r\n", "\n")
            .replace('\r', '\n')
        val lines = normalized.split('\n')
        val blocks = mutableListOf<MarkdownBlock>()
        var i = 0

        while (i < lines.size) {
            val line = lines[i]
            val trimmed = line.trim()

            if (trimmed.isEmpty()) {
                i++
                continue
            }

            // Fenced code or rem-occlusion block
            val fence = OcclusionParser.parseFenceOpener(line)
            if (fence != null) {
                val language = fence.info.ifEmpty { null }
                i++
                val codeLines = mutableListOf<String>()
                while (i < lines.size) {
                    if (OcclusionParser.isFenceCloser(lines[i], fence.fenceChar, fence.fenceLen)) {
                        i++
                        break
                    }
                    codeLines.add(lines[i])
                    i++
                }
                val body = codeLines.joinToString("\n")
                if (language.equals(OcclusionParser.OCCLUSION_FENCE_LANG, ignoreCase = true)) {
                    val parsed = OcclusionParser.parseJson(body)
                    if (parsed != null) {
                        blocks.add(MarkdownBlock.ImageOcclusion(block = parsed, rawJson = body))
                    } else {
                        blocks.add(MarkdownBlock.CodeBlock(language = language, code = body))
                    }
                } else {
                    blocks.add(MarkdownBlock.CodeBlock(language = language, code = body))
                }
                continue
            }

            // Display math block $$...$$ (single-line or multi-line)
            val mathMatch = parseMathBlock(lines, i)
            if (mathMatch != null) {
                blocks.add(mathMatch.first)
                i = mathMatch.second
                continue
            }

            // Horizontal rule
            if (isDividerLine(trimmed)) {
                blocks.add(MarkdownBlock.Divider)
                i++
                continue
            }

            // Standalone image ![alt](src)
            val standaloneImage = parseStandaloneImage(trimmed)
            if (standaloneImage != null) {
                blocks.add(standaloneImage)
                i++
                continue
            }

            // Standalone audio link [label](asset:<64-hex>)
            val standaloneAudio = parseStandaloneAudio(trimmed)
            if (standaloneAudio != null) {
                blocks.add(standaloneAudio)
                i++
                continue
            }

            // ATX Heading #..######
            val heading = parseHeading(trimmed)
            if (heading != null) {
                blocks.add(heading)
                i++
                continue
            }

            // Blockquote > ...
            if (trimmed.startsWith(">")) {
                val quoteLines = mutableListOf<String>()
                while (i < lines.size) {
                    val qt = lines[i].trim()
                    if (!qt.startsWith(">")) break
                    var content = qt.substring(1)
                    if (content.startsWith(" ")) content = content.substring(1)
                    quoteLines.add(content)
                    i++
                }
                blocks.add(MarkdownBlock.Blockquote(quoteLines.joinToString("\n")))
                continue
            }

            // GFM pipe table
            if (i + 1 < lines.size) {
                val headers = parseTableRow(trimmed)
                val alignments = headers?.let { parseTableSeparator(lines[i + 1].trim(), it.size) }
                if (headers != null && alignments != null) {
                    i += 2
                    val rows = mutableListOf<List<String>>()
                    while (i < lines.size) {
                        val rt = lines[i].trim()
                        if (rt.isEmpty() || !rt.contains('|')) break
                        val cells = parseTableRow(rt) ?: break
                        val normalizedRow = MutableList(headers.size) { idx ->
                            cells.getOrElse(idx) { "" }
                        }
                        rows.add(normalizedRow)
                        i++
                    }
                    blocks.add(MarkdownBlock.Table(headers = headers, alignments = alignments, rows = rows))
                    continue
                }
            }

            // Bullet list (-, *, +)
            if (isBulletLine(trimmed)) {
                val items = mutableListOf<String>()
                while (i < lines.size) {
                    val lt = lines[i].trim()
                    if (!isBulletLine(lt)) break
                    items.add(lt.substring(2).trim())
                    i++
                }
                blocks.add(MarkdownBlock.BulletList(items))
                continue
            }

            // Ordered list (1. ...)
            if (orderedListContent(trimmed) != null) {
                val items = mutableListOf<String>()
                while (i < lines.size) {
                    val lt = lines[i].trim()
                    val content = orderedListContent(lt) ?: break
                    items.add(content)
                    i++
                }
                blocks.add(MarkdownBlock.OrderedList(items))
                continue
            }

            // Paragraph (also splits out embedded asset images / asset audio links)
            val paraLines = mutableListOf<String>()
            while (i < lines.size) {
                val current = lines[i]
                val ct = current.trim()
                if (paraLines.isNotEmpty() && (
                        ct.isEmpty() ||
                            OcclusionParser.parseFenceOpener(current) != null ||
                            parseMathBlock(lines, i) != null ||
                            ct.startsWith(">") ||
                            isDividerLine(ct) ||
                            parseHeading(ct) != null ||
                            parseStandaloneImage(ct) != null ||
                            parseStandaloneAudio(ct) != null ||
                            isBulletLine(ct) ||
                            orderedListContent(ct) != null ||
                            isTableStart(lines, i)
                        )
                ) {
                    break
                }
                paraLines.add(current)
                i++
            }
            if (paraLines.isNotEmpty()) {
                appendParagraphOrInlineMedia(paraLines.joinToString("\n"), blocks)
            }
        }

        return blocks
    }

    /**
     * Parses inline Markdown, Cloze, Furigana, inline LaTeX math, inline code, and links
     * into a normalized list of [InlineSpan]s.
     */
    fun parseInline(
        raw: String,
        clozeIndex: Int? = null,
        isRevealed: Boolean = false,
    ): List<InlineSpan> {
        val normalized = LatexMathFormatter.normalizeDelimiters(raw)
        val rawSpans = if (clozeIndex != null && clozeIndex >= 1) {
            parseInlineWithCloze(normalized, clozeIndex, isRevealed)
        } else {
            parseInlineSegment(normalized)
        }
        return coalesceTextSpans(rawSpans)
    }

    /**
     * Extracts all Ruby tokens from a Markdown string (respecting code protection and cloze state),
     * matching `docs/fixtures/markdown_parity.json` expectations.
     */
    fun extractRubyTokens(
        markdown: String,
        clozeIndex: Int? = null,
        isRevealed: Boolean = false,
    ): List<RubyToken> {
        val blocks = parseBlocks(markdown)
        val tokens = mutableListOf<RubyToken>()
        for (block in blocks) {
            val inlineText = when (block) {
                is MarkdownBlock.Paragraph -> block.text
                is MarkdownBlock.Heading -> block.text
                is MarkdownBlock.Blockquote -> block.text
                else -> continue
            }
            val spans = parseInline(inlineText, clozeIndex, isRevealed)
            collectRubyTokens(spans, tokens)
        }
        return tokens
    }

    private fun collectRubyTokens(spans: List<InlineSpan>, out: MutableList<RubyToken>) {
        for (span in spans) {
            when (span) {
                is InlineSpan.Ruby -> out.add(RubyToken(base = span.base, reading = span.reading))
                is InlineSpan.Text -> out.add(RubyToken(base = span.text, reading = null))
                is InlineSpan.Bold -> collectRubyTokens(span.children, out)
                is InlineSpan.Italic -> collectRubyTokens(span.children, out)
                is InlineSpan.BoldItalic -> collectRubyTokens(span.children, out)
                is InlineSpan.Strikethrough -> collectRubyTokens(span.children, out)
                is InlineSpan.ClozeReveal -> collectRubyTokens(span.children, out)
                is InlineSpan.Code,
                is InlineSpan.Link,
                is InlineSpan.InlineMath,
                is InlineSpan.ClozeBlank,
                -> Unit
            }
        }
    }

    /**
     * Produces a clean plain-text preview for list rows and parity checks.
     */
    fun plainTextPreview(markdown: String): String {
        val strippedOcclusion = OcclusionParser.stripMarkup(markdown)
        val strippedCloze = ClozeParser.stripMarkup(strippedOcclusion)
        val strippedRuby = RubyParser.stripMarkup(strippedCloze)
        val normalized = LatexMathFormatter.normalizeDelimiters(strippedRuby)
            .replace("\r\n", "\n")
            .replace('\r', '\n')

        val cleanedLines = mutableListOf<String>()
        for (rawLine in normalized.split('\n')) {
            var line = rawLine.trim()
            if (line.isEmpty() || line.startsWith("```") || line == "$$" || isDividerLine(line)) {
                continue
            }
            if (line.startsWith("$$") && line.endsWith("$$") && line.length > 4) {
                line = LatexMathFormatter.formatUnicode(line.substring(2, line.length - 2))
            }
            while (line.startsWith("#")) {
                line = line.substring(1)
            }
            line = line.trim()
            if (line.startsWith("> ")) {
                line = line.substring(2)
            } else if (isBulletLine(line)) {
                line = line.substring(2)
            }
            line = plainImgRegex.replace(line) { m ->
                val alt = m.groupValues[1].trim()
                alt.ifEmpty { "[Image]" }
            }
            line = plainLinkRegex.replace(line, "$1")
            line = line
                .replace("**", "")
                .replace("__", "")
                .replace("~~", "")
                .replace("`", "")
                .trim()
            if (line.isNotEmpty()) {
                cleanedLines.add(line)
            }
        }
        return cleanedLines.joinToString(" ")
    }

    private fun parseInlineWithCloze(
        text: String,
        clozeIndex: Int,
        isRevealed: Boolean,
    ): List<InlineSpan> {
        val clozeSpans = ClozeParser.parseSpans(text)
        if (clozeSpans.isEmpty()) return parseInlineSegment(text)

        val out = mutableListOf<InlineSpan>()
        var cursor = 0
        for (span in clozeSpans) {
            if (span.range.first > cursor) {
                out.addAll(parseInlineSegment(text.substring(cursor, span.range.first)))
            }
            if (span.index == clozeIndex) {
                if (isRevealed) {
                    val trimmed = span.answer.trim()
                    if (trimmed.isNotEmpty()) {
                        out.add(
                            InlineSpan.ClozeReveal(
                                index = span.index,
                                rawText = span.answer,
                                children = coalesceTextSpans(parseInlineSegment(span.answer)),
                            ),
                        )
                    }
                } else {
                    val placeholder = span.hint?.let { "[$it]" } ?: "[…]"
                    out.add(
                        InlineSpan.ClozeBlank(
                            index = span.index,
                            hint = span.hint,
                            placeholder = placeholder,
                        ),
                    )
                }
            } else {
                out.addAll(parseInlineSegment(span.answer))
            }
            cursor = span.range.last + 1
        }
        if (cursor < text.length) {
            out.addAll(parseInlineSegment(text.substring(cursor)))
        }
        return out
    }

    private fun parseInlineSegment(text: String): List<InlineSpan> {
        if (text.isEmpty()) return emptyList()
        val out = mutableListOf<InlineSpan>()
        val buf = StringBuilder()
        var i = 0
        val n = text.length

        fun flushBuf() {
            if (buf.isNotEmpty()) {
                out.add(InlineSpan.Text(buf.toString()))
                buf.clear()
            }
        }

        while (i < n) {
            val ch = text[i]

            // 1. Escaped character
            if (ch == '\\' && i + 1 < n && text[i + 1] in "\\`*_~[](){}$|") {
                buf.append(text[i + 1])
                i += 2
                continue
            }

            // 2. Inline code `...`
            if (ch == '`') {
                val codeEnd = ClozeParser.findInlineCodeSpanEnd(text, i)
                if (codeEnd != null) {
                    var tickCount = 0
                    while (i + tickCount < n && text[i + tickCount] == '`') tickCount++
                    var codeBody = text.substring(i + tickCount, codeEnd - tickCount)
                    if (codeBody.length >= 2 && codeBody.startsWith(' ') && codeBody.endsWith(' ') &&
                        codeBody.any { it != ' ' }
                    ) {
                        codeBody = codeBody.substring(1, codeBody.length - 1)
                    }
                    flushBuf()
                    out.add(InlineSpan.Code(codeBody))
                    i = codeEnd
                    continue
                }
            }

            // 3. Inline math ($...$ or $$...$$)
            if (ch == '$' && !isEscaped(text, i)) {
                val mathMatch = tryParseInlineMath(text, i)
                if (mathMatch != null) {
                    flushBuf()
                    out.add(InlineSpan.InlineMath(mathMatch.first))
                    i = mathMatch.second
                    continue
                }
            }

            // 4. Japanese furigana {base|reading}
            if (ch == '{') {
                val rubyMatch = tryParseRuby(text, i)
                if (rubyMatch != null) {
                    flushBuf()
                    out.add(rubyMatch.first)
                    i = rubyMatch.second
                    continue
                }
            }

            // 5. Link [label](url)
            if (ch == '[') {
                val linkMatch = tryParseLink(text, i)
                if (linkMatch != null) {
                    flushBuf()
                    out.add(linkMatch.first)
                    i = linkMatch.second
                    continue
                }
            }

            // 6. Bold + Italic (***...*** or ___...___)
            if ((ch == '*' || ch == '_') && i + 2 < n && text[i + 1] == ch && text[i + 2] == ch) {
                val delim = "$ch$ch$ch"
                val close = findClosingDelimiter(text, i + 3, delim)
                if (close != null && close > i + 3) {
                    flushBuf()
                    val inner = coalesceTextSpans(parseInlineSegment(text.substring(i + 3, close)))
                    out.add(InlineSpan.BoldItalic(inner))
                    i = close + 3
                    continue
                }
            }

            // 7. Bold (**...** or __...__)
            if ((ch == '*' || ch == '_') && i + 1 < n && text[i + 1] == ch) {
                val delim = "$ch$ch"
                val close = findClosingDelimiter(text, i + 2, delim)
                if (close != null && close > i + 2) {
                    flushBuf()
                    val inner = coalesceTextSpans(parseInlineSegment(text.substring(i + 2, close)))
                    out.add(InlineSpan.Bold(inner))
                    i = close + 2
                    continue
                }
            }

            // 8. Strikethrough (~~...~~)
            if (ch == '~' && i + 1 < n && text[i + 1] == '~') {
                val close = findClosingDelimiter(text, i + 2, "~~")
                if (close != null && close > i + 2) {
                    flushBuf()
                    val inner = coalesceTextSpans(parseInlineSegment(text.substring(i + 2, close)))
                    out.add(InlineSpan.Strikethrough(inner))
                    i = close + 2
                    continue
                }
            }

            // 9. Italic (*...* or _..._)
            if (ch == '*' || ch == '_') {
                val prevOk = ch == '*' || i == 0 || !text[i - 1].isLetterOrDigit()
                val nextOk = i + 1 < n && !text[i + 1].isWhitespace() && text[i + 1] != ch
                if (prevOk && nextOk) {
                    val close = findSingleItalicClose(text, i + 1, ch)
                    if (close != null && close > i + 1) {
                        flushBuf()
                        val inner = coalesceTextSpans(parseInlineSegment(text.substring(i + 1, close)))
                        out.add(InlineSpan.Italic(inner))
                        i = close + 1
                        continue
                    }
                }
            }

            buf.append(ch)
            i++
        }

        flushBuf()
        return out
    }

    private fun tryParseInlineMath(text: String, start: Int): Pair<String, Int>? {
        val n = text.length
        val isDouble = start + 1 < n && text[start + 1] == '$'
        val delim = if (isDouble) "$$" else "$"
        val bodyStart = if (isDouble) start + 2 else start + 1
        if (bodyStart >= n) return null

        var search = bodyStart
        while (search < n) {
            val found = text.indexOf(delim, search)
            if (found < 0) return null
            if (!isEscaped(text, found)) {
                val afterClose = found + delim.length
                if (!isDouble) {
                    val followedByDigit = afterClose < n && text[afterClose] in '0'..'9'
                    if (followedByDigit) {
                        search = afterClose
                        continue
                    }
                }
                val body = text.substring(bodyStart, found)
                val looksLikeCurrency = !isDouble && (body.isEmpty() || body.startsWith(' ') || body.endsWith(' '))
                if (!looksLikeCurrency && body.trim().isNotEmpty()) {
                    return body.trim() to afterClose
                }
                return null
            }
            search = found + 1
        }
        return null
    }

    private fun tryParseRuby(text: String, start: Int): Pair<InlineSpan.Ruby, Int>? {
        val precededByOpen = start > 0 && text[start - 1] == '{'
        val followedByOpen = start + 1 < text.length && text[start + 1] == '{'
        if (precededByOpen || followedByOpen) return null
        val closeIdx = text.indexOf('}', start + 1)
        if (closeIdx <= start + 1) return null
        val inner = text.substring(start + 1, closeIdx)
        val pipeIdx = inner.indexOf('|')
        if (pipeIdx < 0 || inner.indexOf('|', pipeIdx + 1) >= 0) return null
        if (inner.contains('{') || inner.contains('\n')) return null
        val base = inner.substring(0, pipeIdx).trim()
        val reading = inner.substring(pipeIdx + 1).trim()
        if (base.isEmpty() || reading.isEmpty()) return null
        return InlineSpan.Ruby(base = base, reading = reading) to (closeIdx + 1)
    }

    private fun tryParseLink(text: String, start: Int): Pair<InlineSpan.Link, Int>? {
        val closeBracket = text.indexOf(']', start + 1)
        if (closeBracket <= start + 1) return null
        if (closeBracket + 1 >= text.length || text[closeBracket + 1] != '(') return null
        val closeParen = text.indexOf(')', closeBracket + 2)
        if (closeParen <= closeBracket + 2) return null
        val label = text.substring(start + 1, closeBracket)
        val url = text.substring(closeBracket + 2, closeParen).trim()
        if (url.isEmpty() || url.any { it.isWhitespace() }) return null
        return InlineSpan.Link(text = label, url = url) to (closeParen + 1)
    }

    private fun findClosingDelimiter(text: String, start: Int, delim: String): Int? {
        var i = start
        val n = text.length
        while (i < n) {
            if (text[i] == '`') {
                val codeEnd = ClozeParser.findInlineCodeSpanEnd(text, i)
                if (codeEnd != null) {
                    i = codeEnd
                    continue
                }
            }
            if (text.startsWith(delim, i) && !isEscaped(text, i)) {
                return i
            }
            i++
        }
        return null
    }

    private fun findSingleItalicClose(text: String, start: Int, marker: Char): Int? {
        var i = start
        val n = text.length
        while (i < n) {
            if (text[i] == '`') {
                val codeEnd = ClozeParser.findInlineCodeSpanEnd(text, i)
                if (codeEnd != null) {
                    i = codeEnd
                    continue
                }
            }
            if (text[i] == marker && !isEscaped(text, i)) {
                val isDouble = i + 1 < n && text[i + 1] == marker
                if (isDouble) {
                    i += 2
                    continue
                }
                val prevNotSpace = i > start && !text[i - 1].isWhitespace()
                val afterOk = marker == '*' || i + 1 == n || !text[i + 1].isLetterOrDigit()
                if (prevNotSpace && afterOk) {
                    return i
                }
            }
            i++
        }
        return null
    }

    private fun coalesceTextSpans(spans: List<InlineSpan>): List<InlineSpan> {
        if (spans.size <= 1) return spans
        val result = mutableListOf<InlineSpan>()
        for (span in spans) {
            val prev = result.lastOrNull()
            if (span is InlineSpan.Text && prev is InlineSpan.Text) {
                result[result.lastIndex] = InlineSpan.Text(prev.text + span.text)
            } else {
                result.add(span)
            }
        }
        return result
    }

    private fun isEscaped(text: String, pos: Int): Boolean {
        var backslashes = 0
        var cursor = pos - 1
        while (cursor >= 0 && text[cursor] == '\\') {
            backslashes++
            cursor--
        }
        return backslashes % 2 == 1
    }

    private fun parseMathBlock(lines: List<String>, startIdx: Int): Pair<MarkdownBlock.MathBlock, Int>? {
        val trimmed = lines[startIdx].trim()
        if (!trimmed.startsWith("$$")) return null

        if (trimmed.length > 4 && trimmed.endsWith("$$")) {
            val innerSingle = trimmed.substring(2, trimmed.length - 2)
            if (!innerSingle.contains("$$")) {
                val latex = innerSingle.trim()
                if (latex.isNotEmpty()) {
                    return MarkdownBlock.MathBlock(latex) to (startIdx + 1)
                }
                return null
            }
        }

        // Reject lines like `$$E=mc^2$$ inline text` where closing $$ is inline on the same line
        if (trimmed != "$$" && trimmed.substring(2).contains("$$")) {
            return null
        }

        var closingIdx = -1
        var scan = startIdx + 1
        while (scan < lines.size) {
            if (lines[scan].trim().endsWith("$$")) {
                closingIdx = scan
                break
            }
            scan++
        }
        if (closingIdx < 0) return null

        val mathLines = mutableListOf<String>()
        val restFirst = trimmed.substring(2).trim()
        if (restFirst.isNotEmpty()) mathLines.add(restFirst)
        if (startIdx + 1 < closingIdx) {
            mathLines.addAll(lines.subList(startIdx + 1, closingIdx))
        }
        val closingLine = lines[closingIdx].trim()
        val beforeClose = closingLine.substring(0, closingLine.length - 2).trim()
        if (beforeClose.isNotEmpty()) mathLines.add(beforeClose)

        return MarkdownBlock.MathBlock(mathLines.joinToString("\n")) to (closingIdx + 1)
    }

    private fun isDividerLine(trimmed: String): Boolean {
        if (trimmed.length < 3) return false
        val stripped = trimmed.filter { !it.isWhitespace() }
        if (stripped.length < 3) return false
        val ch = stripped[0]
        return (ch == '-' || ch == '*' || ch == '_') && stripped.all { it == ch }
    }

    private fun parseHeading(trimmed: String): MarkdownBlock.Heading? {
        var hashes = 0
        while (hashes < trimmed.length && trimmed[hashes] == '#') hashes++
        if (hashes !in 1..6) return null
        if (hashes >= trimmed.length || trimmed[hashes] != ' ') return null
        val text = trimmed.substring(hashes + 1).trim()
        return if (text.isEmpty()) null else MarkdownBlock.Heading(level = hashes, text = text)
    }

    private fun isBulletLine(trimmed: String): Boolean =
        trimmed.startsWith("- ") || trimmed.startsWith("* ") || trimmed.startsWith("+ ")

    private fun orderedListContent(trimmed: String): String? {
        val dotIdx = trimmed.indexOf('.')
        if (dotIdx <= 0) return null
        for (k in 0 until dotIdx) {
            if (trimmed[k] !in '0'..'9') return null
        }
        if (dotIdx + 1 >= trimmed.length || trimmed[dotIdx + 1] != ' ') return null
        return trimmed.substring(dotIdx + 2).trim()
    }

    private fun isTableStart(lines: List<String>, index: Int): Boolean {
        if (index + 1 >= lines.size) return false
        val headers = parseTableRow(lines[index].trim()) ?: return false
        return parseTableSeparator(lines[index + 1].trim(), headers.size) != null
    }

    private fun parseTableRow(line: String): List<String>? {
        if (!line.contains('|')) return null
        var trimmed = line.trim()
        if (trimmed.startsWith("|")) trimmed = trimmed.substring(1)
        if (trimmed.endsWith("|") && !trimmed.endsWith("\\|")) {
            trimmed = trimmed.substring(0, trimmed.length - 1)
        }
        val cells = mutableListOf<String>()
        val current = StringBuilder()
        var escaped = false
        for (ch in trimmed) {
            if (escaped) {
                if (ch == '|') {
                    current.append('|')
                } else {
                    current.append('\\').append(ch)
                }
                escaped = false
            } else if (ch == '\\') {
                escaped = true
            } else if (ch == '|') {
                cells.add(current.toString().trim())
                current.clear()
            } else {
                current.append(ch)
            }
        }
        if (escaped) current.append('\\')
        cells.add(current.toString().trim())
        return if (cells.size >= 2) cells else null
    }

    private fun parseTableSeparator(line: String, expectedColumns: Int): List<TableColumnAlignment>? {
        if (expectedColumns < 2) return null
        val cells = parseTableRow(line) ?: return null
        if (cells.size != expectedColumns) return null
        val alignments = mutableListOf<TableColumnAlignment>()
        for (cell in cells) {
            val leftColon = cell.startsWith(":")
            val rightColon = cell.endsWith(":")
            val core = cell.trim(':')
            if (core.length < 3 || !core.all { it == '-' }) return null
            val alignment = when {
                leftColon && rightColon -> TableColumnAlignment.Center
                leftColon -> TableColumnAlignment.Left
                rightColon -> TableColumnAlignment.Right
                else -> TableColumnAlignment.None
            }
            alignments.add(alignment)
        }
        return alignments
    }

    private fun parseStandaloneImage(trimmed: String): MarkdownBlock.Image? {
        if (!trimmed.startsWith("![") || !trimmed.endsWith(")")) return null
        val mid = trimmed.indexOf("](")
        if (mid < 2) return null
        val alt = trimmed.substring(2, mid)
        val rawSrc = trimmed.substring(mid + 2, trimmed.length - 1).trim()
        if (rawSrc.contains(')')) return null
        val source = parseImageSource(rawSrc) ?: return null
        return MarkdownBlock.Image(alt = alt, source = source)
    }

    internal fun cleanAudioLabel(raw: String): String {
        val trimmed = raw.trim()
        return if (trimmed.startsWith("audio:", ignoreCase = true)) {
            trimmed.substring("audio:".length).trim()
        } else {
            trimmed
        }
    }

    private fun parseStandaloneAudio(trimmed: String): MarkdownBlock.Audio? {
        if (!trimmed.startsWith("[") || trimmed.startsWith("![") || !trimmed.endsWith(")")) return null
        val mid = trimmed.indexOf("](")
        if (mid < 1) return null
        val label = cleanAudioLabel(trimmed.substring(1, mid))
        val rawSrc = trimmed.substring(mid + 2, trimmed.length - 1).trim()
        if (rawSrc.contains(')')) return null
        val source = parseImageSource(rawSrc) as? MarkdownImageSource.Asset ?: return null
        return MarkdownBlock.Audio(label = label, assetHash = source.hash)
    }

    internal fun parseImageSource(raw: String): MarkdownImageSource? {
        val trimmed = raw.trim()
        if (trimmed.startsWith("asset:")) {
            val afterScheme = trimmed.removePrefix("asset:")
            val hashIdx = afterScheme.indexOf('#')
            val hashPart: String
            val alignment: ImageAlignment
            if (hashIdx >= 0) {
                hashPart = afterScheme.substring(0, hashIdx)
                val fragment = afterScheme.substring(hashIdx + 1)
                alignment = ImageAlignment.fromFragment(fragment) ?: return null
            } else {
                hashPart = afterScheme
                alignment = ImageAlignment.Center
            }
            if (!OcclusionParser.isValidAssetHash(hashPart)) return null
            return MarkdownImageSource.Asset(hash = hashPart, alignment = alignment)
        }
        if (trimmed.startsWith("https://", ignoreCase = true) ||
            trimmed.startsWith("http://", ignoreCase = true)
        ) {
            return MarkdownImageSource.Remote(url = trimmed, alignment = ImageAlignment.Center)
        }
        return null
    }

    private fun findInlineCodeRanges(text: String): List<IntRange> {
        val ranges = mutableListOf<IntRange>()
        var i = 0
        val n = text.length
        while (i < n) {
            if (text[i] == '\\' && i + 1 < n) {
                i += 2
                continue
            }
            if (text[i] == '`') {
                val end = ClozeParser.findInlineCodeSpanEnd(text, i)
                if (end != null) {
                    ranges.add(i until end)
                    i = end
                    continue
                }
            }
            i++
        }
        return ranges
    }

    private fun appendParagraphOrInlineMedia(text: String, blocks: MutableList<MarkdownBlock>) {
        val codeRanges = findInlineCodeRanges(text)
        val mediaMatches = inlineMediaRegex.findAll(text).filter { match ->
            if (codeRanges.any { match.range.first in it || match.range.last in it }) {
                return@filter false
            }
            val isImage = match.groupValues[1] == "!"
            val srcRaw = match.groupValues[3]
            val parsed = parseImageSource(srcRaw)
            if (isImage) {
                parsed != null
            } else {
                parsed is MarkdownImageSource.Asset
            }
        }.toList()

        if (mediaMatches.isEmpty()) {
            blocks.add(MarkdownBlock.Paragraph(text))
            return
        }

        var cursor = 0
        for (match in mediaMatches) {
            if (match.range.first > cursor) {
                val before = text.substring(cursor, match.range.first).trim()
                if (before.isNotEmpty()) {
                    blocks.add(MarkdownBlock.Paragraph(before))
                }
            }
            val isImage = match.groupValues[1] == "!"
            val label = match.groupValues[2]
            val srcRaw = match.groupValues[3]
            val parsed = parseImageSource(srcRaw)
            if (isImage && parsed != null) {
                blocks.add(MarkdownBlock.Image(alt = label, source = parsed))
            } else if (!isImage && parsed is MarkdownImageSource.Asset) {
                blocks.add(MarkdownBlock.Audio(label = cleanAudioLabel(label), assetHash = parsed.hash))
            } else {
                blocks.add(MarkdownBlock.Paragraph(match.value))
            }
            cursor = match.range.last + 1
        }
        if (cursor < text.length) {
            val tail = text.substring(cursor).trim()
            if (tail.isNotEmpty()) {
                blocks.add(MarkdownBlock.Paragraph(tail))
            }
        }
    }
}
