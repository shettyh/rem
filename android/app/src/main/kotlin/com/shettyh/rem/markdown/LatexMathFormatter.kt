package com.shettyh.rem.markdown

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.shettyh.rem.ui.theme.RemThemeTokens

/**
 * Structural AST for offline Apache-2.0 LaTeX math rendering.
 */
sealed interface MathNode {
    data class Row(val children: List<MathNode>) : MathNode
    data class Text(
        val text: String,
        val italic: Boolean = true,
        val bold: Boolean = false,
    ) : MathNode

    data class Fraction(val numerator: MathNode, val denominator: MathNode) : MathNode
    data class Sqrt(val radicand: MathNode, val index: MathNode? = null) : MathNode
    data class Script(
        val base: MathNode,
        val superscript: MathNode? = null,
        val subscript: MathNode? = null,
    ) : MathNode

    data class BigOp(
        val symbol: String,
        val lower: MathNode? = null,
        val upper: MathNode? = null,
    ) : MathNode

    data class Matrix(
        val rows: List<List<MathNode>>,
        val leftDelim: String,
        val rightDelim: String,
    ) : MathNode

    data class Overbar(val inner: MathNode) : MathNode
}

/**
 * Offline Apache-2.0 LaTeX math delimiter normalizer, Unicode formatter, and structural AST parser.
 * Ported from `ios/RemApp/Markdown/ClozeAndMathRenderer.swift` and extended with structural
 * Compose rendering for fractions, roots, scripts, limits, and matrices.
 */
object LatexMathFormatter {
    private const val MAX_PARSE_DEPTH = 12

    private val commandMap: Map<String, String> = mapOf(
        "\\Rightarrow" to "⇒", "\\Leftarrow" to "⇐", "\\Leftrightarrow" to "⇔",
        "\\rightarrow" to "→", "\\leftarrow" to "←", "\\leftrightarrow" to "↔",
        "\\mapsto" to "↦", "\\to" to "→",
        "\\leq" to "≤", "\\le" to "≤", "\\geq" to "≥", "\\ge" to "≥",
        "\\neq" to "≠", "\\ne" to "≠", "\\approx" to "≈", "\\equiv" to "≡",
        "\\sim" to "∼", "\\simeq" to "≃", "\\propto" to "∝", "\\pm" to "±", "\\mp" to "∓",
        "\\times" to "×", "\\cdot" to "·", "\\div" to "÷", "\\circ" to "∘",
        "\\infty" to "∞", "\\partial" to "∂", "\\nabla" to "∇",
        "\\sum" to "∑", "\\prod" to "∏", "\\int" to "∫", "\\oint" to "∮",
        "\\forall" to "∀", "\\exists" to "∃", "\\neg" to "¬", "\\land" to "∧", "\\lor" to "∨",
        "\\notin" to "∉", "\\in" to "∈", "\\subseteq" to "⊆", "\\subset" to "⊂",
        "\\supseteq" to "⊇", "\\supset" to "⊃", "\\cup" to "∪", "\\cap" to "∩",
        "\\emptyset" to "∅", "\\varnothing" to "∅", "\\therefore" to "∴", "\\because" to "∵",
        "\\degree" to "°", "\\angle" to "∠", "\\perp" to "⊥", "\\parallel" to "∥",
        "\\cdots" to "⋯", "\\ldots" to "…", "\\dots" to "…", "\\top" to "⊤", "\\bot" to "⊥",
        "\\alpha" to "α", "\\beta" to "β", "\\gamma" to "γ", "\\delta" to "δ",
        "\\epsilon" to "ε", "\\varepsilon" to "ε", "\\zeta" to "ζ", "\\eta" to "η",
        "\\theta" to "θ", "\\iota" to "ι", "\\kappa" to "κ", "\\lambda" to "λ",
        "\\mu" to "μ", "\\nu" to "ν", "\\xi" to "ξ", "\\pi" to "π",
        "\\rho" to "ρ", "\\sigma" to "σ", "\\tau" to "τ", "\\upsilon" to "υ",
        "\\phi" to "φ", "\\varphi" to "φ", "\\chi" to "χ", "\\psi" to "ψ", "\\omega" to "ω",
        "\\Gamma" to "Γ", "\\Delta" to "Δ", "\\Theta" to "Θ", "\\Lambda" to "Λ",
        "\\Xi" to "Ξ", "\\Pi" to "Π", "\\Sigma" to "Σ", "\\Phi" to "Φ",
        "\\Psi" to "Ψ", "\\Omega" to "Ω",
        "\\quad" to "  ", "\\qquad" to "    ",
        "\\implies" to "⇒", "\\iff" to "⇔",
        "\\sin" to "sin", "\\cos" to "cos", "\\tan" to "tan", "\\cot" to "cot",
        "\\sec" to "sec", "\\csc" to "csc", "\\log" to "log", "\\ln" to "ln",
        "\\exp" to "exp", "\\lim" to "lim", "\\max" to "max", "\\min" to "min",
        "\\det" to "det", "\\arg" to "arg", "\\deg" to "deg",
    )

    private val bigOpCommands: Map<String, String> = mapOf(
        "\\sum" to "∑",
        "\\prod" to "∏",
        "\\int" to "∫",
        "\\oint" to "∮",
        "\\bigcup" to "⋃",
        "\\bigcap" to "⋂",
        "\\lim" to "lim",
    )

    private val uprightWordCommands: Set<String> = setOf(
        "\\sin", "\\cos", "\\tan", "\\cot", "\\sec", "\\csc",
        "\\log", "\\ln", "\\exp", "\\lim", "\\max", "\\min",
        "\\det", "\\arg", "\\deg",
    )

    private val blackboardMap: Map<String, String> = mapOf(
        "R" to "ℝ", "N" to "ℕ", "Z" to "ℤ", "Q" to "ℚ", "C" to "ℂ",
        "P" to "ℙ", "E" to "𝔼", "F" to "𝔽",
    )

    private val punctCommandMap: Map<Char, String> = mapOf(
        ',' to " ", ';' to " ", ':' to " ", '!' to "", '{' to "{", '}' to "}", '|' to "‖", ' ' to " ",
    )

    private val superscripts: Map<Char, Char> = mapOf(
        '0' to '⁰', '1' to '¹', '2' to '²', '3' to '³', '4' to '⁴',
        '5' to '⁵', '6' to '⁶', '7' to '⁷', '8' to '⁸', '9' to '⁹',
        '+' to '⁺', '-' to '⁻', '=' to '⁼', '(' to '⁽', ')' to '⁾',
        'n' to 'ⁿ', 'i' to 'ⁱ', 'x' to 'ˣ', 'y' to 'ʸ', 'k' to 'ᵏ',
    )

    private val subscripts: Map<Char, Char> = mapOf(
        '0' to '₀', '1' to '₁', '2' to '₂', '3' to '₃', '4' to '₄',
        '5' to '₅', '6' to '₆', '7' to '₇', '8' to '₈', '9' to '₉',
        '+' to '₊', '-' to '₋', '=' to '₌', '(' to '₍', ')' to '₎',
        'a' to 'ₐ', 'e' to 'ₑ', 'i' to 'ᵢ', 'j' to 'ⱼ', 'k' to 'ₖ',
        'm' to 'ₘ', 'n' to 'ₙ', 'o' to 'ₒ', 'p' to 'ₚ', 'r' to 'ᵣ',
        's' to 'ₛ', 't' to 'ₜ', 'u' to 'ᵤ', 'v' to 'ᵥ', 'x' to 'ₓ',
    )

    private val matrixDelimiters: Map<String, Pair<String, String>> = mapOf(
        "pmatrix" to ("(" to ")"),
        "bmatrix" to ("[" to "]"),
        "Bmatrix" to ("{" to "}"),
        "vmatrix" to ("|" to "|"),
        "Vmatrix" to ("‖" to "‖"),
        "matrix" to ("" to ""),
        "smallmatrix" to ("(" to ")"),
        "cases" to ("{" to ""),
    )

    private fun isEscaped(text: String, pos: Int): Boolean {
        var backslashes = 0
        var cursor = pos - 1
        while (cursor >= 0 && text[cursor] == '\\') {
            backslashes++
            cursor--
        }
        return backslashes % 2 == 1
    }

    /**
     * Normalize Anki `\(...\)` and `\[...\]` delimiters to `$...$` and `$$...$$`
     * outside fenced code blocks and inline code spans.
     */
    fun normalizeDelimiters(markdown: String): String {
        if (!markdown.contains("\\(") && !markdown.contains("\\[")) return markdown
        val normalized = markdown.replace("\r\n", "\n").replace('\r', '\n')
        val outChunks = mutableListOf<String>()
        val textLines = mutableListOf<String>()
        var inFence = false
        var fenceChar = '`'
        var fenceLen = 0

        fun flushText() {
            if (textLines.isEmpty()) return
            val joined = textLines.joinToString("\n")
            var converted = replaceDelimitedOutsideCode(
                joined,
                open = "\\[",
                close = "\\]",
                newOpen = "$$",
                newClose = "$$",
                multilineBlock = true,
            )
            converted = replaceDelimitedOutsideCode(
                converted,
                open = "\\(",
                close = "\\)",
                newOpen = "$",
                newClose = "$",
                multilineBlock = false,
            )
            outChunks.add(converted)
            textLines.clear()
        }

        for (line in normalized.split('\n')) {
            val trimmed = line.trim()
            if (trimmed.isNotEmpty() && (trimmed[0] == '`' || trimmed[0] == '~')) {
                val first = trimmed[0]
                var runLen = 0
                while (runLen < trimmed.length && trimmed[runLen] == first) runLen++
                if (runLen >= 3) {
                    val rest = trimmed.substring(runLen).trim()
                    if (!inFence) {
                        flushText()
                        inFence = true
                        fenceChar = first
                        fenceLen = runLen
                        outChunks.add(line)
                        continue
                    } else if (first == fenceChar && runLen >= fenceLen && rest.isEmpty()) {
                        inFence = false
                        outChunks.add(line)
                        continue
                    }
                }
            }
            if (inFence) {
                outChunks.add(line)
            } else {
                textLines.add(line)
            }
        }
        flushText()
        return outChunks.joinToString("\n")
    }

    private fun replaceDelimitedOutsideCode(
        text: String,
        open: String,
        close: String,
        newOpen: String,
        newClose: String,
        multilineBlock: Boolean,
    ): String {
        if (!text.contains(open)) return text
        val out = StringBuilder(text.length)
        var idx = 0
        while (idx < text.length) {
            if (text[idx] == '`') {
                val codeEnd = ClozeParser.findInlineCodeSpanEnd(text, idx)
                if (codeEnd != null) {
                    out.append(text, idx, codeEnd)
                    idx = codeEnd
                    continue
                }
                while (idx < text.length && text[idx] == '`') {
                    out.append(text[idx])
                    idx++
                }
                continue
            }

            if (text.startsWith(open, idx) && !isEscaped(text, idx)) {
                val bodyStart = idx + open.length
                var search = bodyStart
                var closeIdx = -1
                while (search < text.length) {
                    val found = text.indexOf(close, search)
                    if (found < 0) break
                    if (!isEscaped(text, found)) {
                        closeIdx = found
                        break
                    }
                    search = found + 1
                }
                if (closeIdx >= 0) {
                    val rawBody = text.substring(bodyStart, closeIdx)
                    val body = rawBody.trim()
                    if (multilineBlock && rawBody.contains('\n')) {
                        out.append("\n").append(newOpen).append("\n")
                            .append(body).append("\n").append(newClose).append("\n")
                    } else {
                        out.append(newOpen).append(body).append(newClose)
                    }
                    idx = closeIdx + close.length
                    continue
                }
            }
            out.append(text[idx])
            idx++
        }
        return out.toString()
    }

    /**
     * Format a LaTeX expression into clean Unicode math text.
     */
    fun formatUnicode(raw: String): String {
        var s = raw.trim()
        for (cmd in listOf("\\text", "\\mathrm", "\\mathbf", "\\mathit", "\\mathsf", "\\operatorname")) {
            s = unwrapSingleArgCommand(s, cmd)
        }
        s = replaceBlackboardCommands(s)
        s = replaceSqrt(s)
        s = replaceInlineFractions(s)
        s = replaceLatexCommands(s)
        s = replaceScripts(s, '^', superscripts)
        s = replaceScripts(s, '_', subscripts)
        while (s.contains("  ")) {
            s = s.replace("  ", " ")
        }
        return s.trim()
    }

    /**
     * Parses a LaTeX expression into a structured [MathNode] tree for native Compose rendering.
     * Falls back safely to [MathNode.Text] on any malformed or unsupported syntax.
     */
    fun parseAst(raw: String): MathNode {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return MathNode.Text("")
        return runCatching {
            parseExpression(trimmed, 0)
        }.getOrElse {
            MathNode.Text(formatUnicode(trimmed))
        }
    }

    private fun parseExpression(src: String, depth: Int): MathNode {
        if (depth > MAX_PARSE_DEPTH) {
            return MathNode.Text(formatUnicode(src))
        }
        val nodes = mutableListOf<MathNode>()
        var i = 0
        val n = src.length
        val textBuf = StringBuilder()

        fun flushText() {
            if (textBuf.isNotEmpty()) {
                val chunk = textBuf.toString()
                nodes.add(MathNode.Text(chunk, italic = shouldItalicize(chunk)))
                textBuf.clear()
            }
        }

        fun consumeScripts(base: MathNode): MathNode {
            var sup: MathNode? = null
            var sub: MathNode? = null
            while (i < n) {
                while (i < n && src[i].isWhitespace()) i++
                if (i >= n) break
                val trigger = src[i]
                if (trigger == '^' && sup == null) {
                    i++
                    val arg = readScriptArgument(src, i)
                    if (arg != null) {
                        sup = parseExpression(arg.first, depth + 1)
                        i = arg.second
                    }
                } else if (trigger == '_' && sub == null) {
                    i++
                    val arg = readScriptArgument(src, i)
                    if (arg != null) {
                        sub = parseExpression(arg.first, depth + 1)
                        i = arg.second
                    }
                } else {
                    break
                }
            }
            if (sup == null && sub == null) return base
            return if (base is MathNode.BigOp && base.lower == null && base.upper == null) {
                MathNode.BigOp(symbol = base.symbol, lower = sub, upper = sup)
            } else {
                MathNode.Script(base = base, superscript = sup, subscript = sub)
            }
        }

        while (i < n) {
            val ch = src[i]
            if (ch == '\n' || ch == '\r') {
                textBuf.append(' ')
                i++
                continue
            }
            if (ch == '{') {
                val braced = readBracedGroup(src, i)
                if (braced != null) {
                    flushText()
                    i = braced.second
                    val inner = parseExpression(braced.first, depth + 1)
                    nodes.add(consumeScripts(inner))
                    continue
                }
            }
            if (ch == '\\' && i + 1 < n) {
                val nextCh = src[i + 1]
                if (nextCh.isLetter()) {
                    var end = i + 1
                    while (end < n && src[end].isLetter()) end++
                    val cmd = src.substring(i, end)

                    // \begin{...}...\end{...}
                    if (cmd == "\\begin") {
                        val env = readBracedGroup(src, end)
                        if (env != null && env.first.trim() in matrixDelimiters) {
                            val envName = env.first.trim()
                            val endTag = "\\end{$envName}"
                            val closeIdx = src.indexOf(endTag, env.second)
                            if (closeIdx >= 0) {
                                flushText()
                                val body = src.substring(env.second, closeIdx)
                                val (leftD, rightD) = matrixDelimiters.getValue(envName)
                                val matrixRows = body.split("\\\\")
                                    .map { it.trim() }
                                    .filter { it.isNotEmpty() }
                                    .map { row ->
                                        row.split('&').map { cell ->
                                            parseExpression(cell.trim(), depth + 1)
                                        }
                                    }
                                nodes.add(MathNode.Matrix(matrixRows, leftD, rightD))
                                i = closeIdx + endTag.length
                                continue
                            }
                        }
                    }

                    // \frac, \dfrac, \tfrac
                    if (cmd == "\\frac" || cmd == "\\dfrac" || cmd == "\\tfrac") {
                        val num = readBracedGroup(src, end)
                        val den = num?.let { readBracedGroup(src, it.second) }
                        if (num != null && den != null) {
                            flushText()
                            i = den.second
                            val frac = MathNode.Fraction(
                                numerator = parseExpression(num.first, depth + 1),
                                denominator = parseExpression(den.first, depth + 1),
                            )
                            nodes.add(consumeScripts(frac))
                            continue
                        }
                    }

                    // \sqrt[n]{x} or \sqrt{x}
                    if (cmd == "\\sqrt") {
                        var cursor = end
                        while (cursor < n && src[cursor].isWhitespace()) cursor++
                        var rootIndex: MathNode? = null
                        if (cursor < n && src[cursor] == '[') {
                            val closeBracket = src.indexOf(']', cursor + 1)
                            if (closeBracket > cursor + 1) {
                                rootIndex = parseExpression(src.substring(cursor + 1, closeBracket), depth + 1)
                                cursor = closeBracket + 1
                            }
                        }
                        val rad = readBracedGroup(src, cursor)
                        if (rad != null) {
                            flushText()
                            i = rad.second
                            val sqrtNode = MathNode.Sqrt(
                                radicand = parseExpression(rad.first, depth + 1),
                                index = rootIndex,
                            )
                            nodes.add(consumeScripts(sqrtNode))
                            continue
                        }
                    }

                    // \overline{...} or \bar{...}
                    if (cmd == "\\overline" || cmd == "\\bar") {
                        val inner = readBracedGroup(src, end)
                        if (inner != null) {
                            flushText()
                            i = inner.second
                            nodes.add(consumeScripts(MathNode.Overbar(parseExpression(inner.first, depth + 1))))
                            continue
                        }
                    }

                    // \hat{x}, \vec{x}, \tilde{x}, \dot{x}
                    if (cmd == "\\hat" || cmd == "\\vec" || cmd == "\\tilde" || cmd == "\\dot") {
                        val inner = readBracedGroup(src, end)
                        if (inner != null) {
                            flushText()
                            i = inner.second
                            val combining = when (cmd) {
                                "\\hat" -> "\u0302"
                                "\\vec" -> "\u20D7"
                                "\\tilde" -> "\u0303"
                                else -> "\u0307"
                            }
                            val formatted = formatUnicode(inner.first) + combining
                            nodes.add(consumeScripts(MathNode.Text(formatted, italic = true)))
                            continue
                        }
                    }

                    // \mathbb{R}
                    if (cmd == "\\mathbb") {
                        val inner = readBracedGroup(src, end)
                        if (inner != null) {
                            flushText()
                            i = inner.second
                            val mapped = blackboardMap[inner.first.trim()] ?: inner.first
                            nodes.add(consumeScripts(MathNode.Text(mapped, italic = false)))
                            continue
                        }
                    }

                    // \text, \mathrm, \mathbf, \mathit, \mathsf, \operatorname
                    if (cmd in setOf("\\text", "\\mathrm", "\\mathbf", "\\mathit", "\\mathsf", "\\operatorname")) {
                        val inner = readBracedGroup(src, end)
                        if (inner != null) {
                            flushText()
                            i = inner.second
                            val node = MathNode.Text(
                                text = inner.first,
                                italic = cmd == "\\mathit",
                                bold = cmd == "\\mathbf",
                            )
                            nodes.add(consumeScripts(node))
                            continue
                        }
                    }

                    // \left / \right delimiter sizing
                    if (cmd == "\\left" || cmd == "\\right") {
                        var delimIdx = end
                        while (delimIdx < n && src[delimIdx] == ' ') delimIdx++
                        if (delimIdx < n) {
                            val d = src[delimIdx]
                            when {
                                d == '.' -> {
                                    i = delimIdx + 1
                                    continue
                                }
                                d == '\\' && delimIdx + 1 < n && (src[delimIdx + 1] == '{' || src[delimIdx + 1] == '}') -> {
                                    textBuf.append(src[delimIdx + 1])
                                    i = delimIdx + 2
                                    continue
                                }
                                d in "()[]|" -> {
                                    textBuf.append(d)
                                    i = delimIdx + 1
                                    continue
                                }
                            }
                        }
                        i = end
                        continue
                    }

                    // Big operators with stacked limits
                    val bigSym = bigOpCommands[cmd]
                    if (bigSym != null) {
                        flushText()
                        i = end
                        nodes.add(consumeScripts(MathNode.BigOp(symbol = bigSym)))
                        continue
                    }

                    // Known symbol / function command
                    val glyph = commandMap[cmd]
                    if (glyph != null) {
                        flushText()
                        i = end
                        val isUpright = cmd in uprightWordCommands || glyph.all { !it.isLetter() }
                        val symNode = MathNode.Text(glyph, italic = !isUpright)
                        nodes.add(consumeScripts(symNode))
                        continue
                    }

                    // Unknown command fallback
                    textBuf.append(cmd)
                    i = end
                    continue
                } else {
                    val mapped = punctCommandMap[nextCh]
                    if (mapped != null) {
                        textBuf.append(mapped)
                        i += 2
                        continue
                    }
                }
            }

            // Superscript / subscript attached to preceding character
            if (ch == '^' || ch == '_') {
                val baseNode = if (textBuf.isNotEmpty()) {
                    val lastChar = textBuf[textBuf.length - 1]
                    textBuf.deleteCharAt(textBuf.length - 1)
                    flushText()
                    MathNode.Text(lastChar.toString(), italic = lastChar.isLetter())
                } else if (nodes.isNotEmpty()) {
                    nodes.removeAt(nodes.lastIndex)
                } else {
                    MathNode.Text("")
                }
                nodes.add(consumeScripts(baseNode))
                continue
            }

            textBuf.append(ch)
            i++
        }

        flushText()
        return when (nodes.size) {
            0 -> MathNode.Text("")
            1 -> nodes[0]
            else -> MathNode.Row(nodes)
        }
    }

    private fun shouldItalicize(text: String): Boolean = text.any { it.isLetter() }

    private fun readScriptArgument(src: String, start: Int): Pair<String, Int>? {
        var i = start
        while (i < src.length && src[i].isWhitespace()) i++
        if (i >= src.length) return null
        if (src[i] == '{') {
            return readBracedGroup(src, i)
        }
        if (src[i] == '\\' && i + 1 < src.length && src[i + 1].isLetter()) {
            var end = i + 1
            while (end < src.length && src[end].isLetter()) end++
            return src.substring(i, end) to end
        }
        return src[i].toString() to (i + 1)
    }

    internal fun readBracedGroup(text: String, start: Int): Pair<String, Int>? {
        var i = start
        while (i < text.length && text[i].isWhitespace()) i++
        if (i >= text.length || text[i] != '{') return null
        val bodyStart = i + 1
        var depth = 1
        var j = bodyStart
        while (j < text.length) {
            if (text[j] == '{' && !isEscaped(text, j)) {
                depth++
            } else if (text[j] == '}' && !isEscaped(text, j)) {
                depth--
                if (depth == 0) {
                    return text.substring(bodyStart, j) to (j + 1)
                }
            }
            j++
        }
        return null
    }

    private fun unwrapSingleArgCommand(input: String, command: String): String {
        var s = input
        var searchStart = 0
        while (searchStart < s.length) {
            val idx = s.indexOf(command, searchStart)
            if (idx < 0) break
            val afterCmd = idx + command.length
            if (afterCmd < s.length && s[afterCmd].isLetter()) {
                searchStart = afterCmd
                continue
            }
            val group = readBracedGroup(s, afterCmd)
            if (group != null) {
                s = s.substring(0, idx) + group.first + s.substring(group.second)
                searchStart = idx + group.first.length
            } else {
                searchStart = afterCmd
            }
        }
        return s
    }

    private fun replaceBlackboardCommands(input: String): String {
        var s = input
        var searchStart = 0
        while (searchStart < s.length) {
            val idx = s.indexOf("\\mathbb", searchStart)
            if (idx < 0) break
            val afterCmd = idx + "\\mathbb".length
            if (afterCmd < s.length && s[afterCmd].isLetter()) {
                searchStart = afterCmd
                continue
            }
            val group = readBracedGroup(s, afterCmd)
            if (group != null) {
                val replacement = blackboardMap[group.first.trim()] ?: group.first
                s = s.substring(0, idx) + replacement + s.substring(group.second)
                searchStart = idx + replacement.length
            } else {
                searchStart = afterCmd
            }
        }
        return s
    }

    private fun replaceSqrt(input: String): String {
        var s = input
        var searchStart = 0
        while (searchStart < s.length) {
            val idx = s.indexOf("\\sqrt", searchStart)
            if (idx < 0) break
            val afterCmd = idx + "\\sqrt".length
            if (afterCmd < s.length && s[afterCmd].isLetter()) {
                searchStart = afterCmd
                continue
            }
            val group = readBracedGroup(s, afterCmd)
            if (group != null) {
                val inner = group.first
                val replacement = if (inner.length <= 2) "√$inner" else "√($inner)"
                s = s.substring(0, idx) + replacement + s.substring(group.second)
                searchStart = idx + replacement.length
            } else {
                s = s.substring(0, idx) + "√" + s.substring(afterCmd)
                searchStart = idx + 1
            }
        }
        return s
    }

    private fun needsFractionParens(part: String): Boolean =
        part.contains(' ') || part.contains('+') || part.contains('-') || part.contains('/')

    private fun replaceInlineFractions(input: String): String {
        var s = input
        var searchStart = 0
        while (searchStart < s.length) {
            val idx = s.indexOf("\\frac", searchStart)
            if (idx < 0) break
            val afterCmd = idx + "\\frac".length
            if (afterCmd < s.length && s[afterCmd].isLetter()) {
                searchStart = afterCmd
                continue
            }
            val num = readBracedGroup(s, afterCmd)
            val den = num?.let { readBracedGroup(s, it.second) }
            if (num != null && den != null) {
                val formattedNum = replaceInlineFractions(num.first)
                val formattedDen = replaceInlineFractions(den.first)
                val numPart = if (needsFractionParens(formattedNum)) "($formattedNum)" else formattedNum
                val denPart = if (needsFractionParens(formattedDen)) "($formattedDen)" else formattedDen
                val replacement = "$numPart/$denPart"
                s = s.substring(0, idx) + replacement + s.substring(den.second)
                searchStart = idx + replacement.length
            } else {
                searchStart = afterCmd
            }
        }
        return s
    }

    private fun replaceLatexCommands(input: String): String {
        val out = StringBuilder(input.length)
        var i = 0
        val n = input.length
        while (i < n) {
            if (input[i] == '\\' && i + 1 < n) {
                val nextCh = input[i + 1]
                if (nextCh.isLetter()) {
                    var end = i + 1
                    while (end < n && input[end].isLetter()) end++
                    val cmd = input.substring(i, end)
                    if (cmd == "\\left" || cmd == "\\right") {
                        var delimIdx = end
                        while (delimIdx < n && input[delimIdx] == ' ') delimIdx++
                        if (delimIdx < n) {
                            val d = input[delimIdx]
                            when {
                                d == '.' -> {
                                    i = delimIdx + 1
                                    continue
                                }
                                d == '\\' && delimIdx + 1 < n && (input[delimIdx + 1] == '{' || input[delimIdx + 1] == '}') -> {
                                    out.append(input[delimIdx + 1])
                                    i = delimIdx + 2
                                    continue
                                }
                                d in "()[]|" -> {
                                    out.append(d)
                                    i = delimIdx + 1
                                    continue
                                }
                            }
                        }
                        i = end
                        continue
                    }
                    val glyph = commandMap[cmd]
                    if (glyph != null) {
                        out.append(glyph)
                        i = end
                        continue
                    }
                    out.append(cmd)
                    i = end
                    continue
                } else {
                    val mapped = punctCommandMap[nextCh]
                    if (mapped != null) {
                        out.append(mapped)
                        i += 2
                        continue
                    }
                }
            }
            out.append(input[i])
            i++
        }
        return out.toString()
    }

    private fun replaceScripts(input: String, trigger: Char, map: Map<Char, Char>): String {
        val out = StringBuilder(input.length)
        var i = 0
        val n = input.length
        while (i < n) {
            if (input[i] == trigger && i + 1 < n) {
                val next = input[i + 1]
                if (next == '{') {
                    val group = readBracedGroup(input, i + 1)
                    if (group != null) {
                        val inner = replaceScripts(group.first, trigger, map)
                        if (inner.isNotEmpty()) {
                            if (inner.all { it in map }) {
                                for (c in inner) out.append(map.getValue(c))
                            } else {
                                out.append(trigger).append('(').append(inner).append(')')
                            }
                        }
                        i = group.second
                        continue
                    }
                } else {
                    val mapped = map[next]
                    if (mapped != null) {
                        out.append(mapped)
                        i += 2
                        continue
                    }
                }
            }
            out.append(input[i])
            i++
        }
        return out.toString()
    }
}

/**
 * Centered structured offline LaTeX display math block.
 */
@Composable
fun DisplayMathBlock(
    latex: String,
    fontSizeSp: Float,
    modifier: Modifier = Modifier,
    textColor: Color = RemThemeTokens.colors.text,
) {
    val colors = RemThemeTokens.colors
    val ast = remember(latex) { LatexMathFormatter.parseAst(latex) }
    val accessibleText = remember(latex) { LatexMathFormatter.formatUnicode(latex) }
    val shape = RoundedCornerShape(10.dp)

    Box(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.bgInset)
            .border(1.dp, colors.border, shape)
            .semantics(mergeDescendants = true) {
                contentDescription = "Math: $accessibleText"
            }
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        MathNodeView(
            node = ast,
            fontSizeSp = fontSizeSp * 1.06f,
            textColor = textColor,
            isDisplay = true,
        )
    }
}

/**
 * Inline offline LaTeX math composable embedded via Compose `InlineTextContent`.
 */
@Composable
fun InlineMathContent(
    latex: String,
    fontSizeSp: Float,
    textColor: Color,
    modifier: Modifier = Modifier,
) {
    val formatted = remember(latex) { LatexMathFormatter.formatUnicode(latex) }
    Box(
        modifier = modifier,
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(
            text = formatted,
            style = TextStyle(
                fontFamily = FontFamily.Serif,
                fontStyle = FontStyle.Italic,
                fontSize = fontSizeSp.sp,
                lineHeight = (fontSizeSp * 1.25f).sp,
                color = textColor,
            ),
            maxLines = 1,
            softWrap = false,
        )
    }
}

@Composable
private fun MathNodeView(
    node: MathNode,
    fontSizeSp: Float,
    textColor: Color,
    isDisplay: Boolean,
) {
    when (node) {
        is MathNode.Row -> {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(1.dp),
            ) {
                for (child in node.children) {
                    MathNodeView(
                        node = child,
                        fontSizeSp = fontSizeSp,
                        textColor = textColor,
                        isDisplay = isDisplay,
                    )
                }
            }
        }

        is MathNode.Text -> {
            Text(
                text = node.text,
                style = TextStyle(
                    fontFamily = FontFamily.Serif,
                    fontStyle = if (node.italic) FontStyle.Italic else FontStyle.Normal,
                    fontWeight = if (node.bold) FontWeight.Bold else FontWeight.Normal,
                    fontSize = fontSizeSp.sp,
                    lineHeight = (fontSizeSp * 1.2f).sp,
                    color = textColor,
                ),
                softWrap = false,
            )
        }

        is MathNode.Fraction -> {
            val childSize = (fontSizeSp * 0.86f).coerceAtLeast(11f)
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                modifier = Modifier
                    .width(IntrinsicSize.Max)
                    .padding(horizontal = 3.dp),
            ) {
                Box(
                    modifier = Modifier.padding(horizontal = 4.dp, vertical = 1.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    MathNodeView(node.numerator, childSize, textColor, isDisplay = false)
                }
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(1.2.dp)
                        .background(textColor),
                )
                Box(
                    modifier = Modifier.padding(horizontal = 4.dp, vertical = 1.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    MathNodeView(node.denominator, childSize, textColor, isDisplay = false)
                }
            }
        }

        is MathNode.Sqrt -> {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (node.index != null) {
                    Box(modifier = Modifier.padding(bottom = (fontSizeSp * 0.45f).dp)) {
                        MathNodeView(
                            node = node.index,
                            fontSizeSp = (fontSizeSp * 0.62f).coerceAtLeast(9f),
                            textColor = textColor,
                            isDisplay = false,
                        )
                    }
                }
                Text(
                    text = "√",
                    style = TextStyle(
                        fontFamily = FontFamily.Serif,
                        fontSize = (fontSizeSp * 1.08f).sp,
                        color = textColor,
                    ),
                )
                Box(
                    modifier = Modifier
                        .drawBehind {
                            drawLine(
                                color = textColor,
                                start = Offset(0f, 1.dp.toPx()),
                                end = Offset(size.width, 1.dp.toPx()),
                                strokeWidth = 1.1.dp.toPx(),
                            )
                        }
                        .padding(start = 2.dp, end = 2.dp, top = 2.dp),
                ) {
                    MathNodeView(node.radicand, fontSizeSp * 0.94f, textColor, isDisplay = false)
                }
            }
        }

        is MathNode.Script -> {
            val scriptSize = (fontSizeSp * 0.72f).coerceAtLeast(10f)
            Row(verticalAlignment = Alignment.CenterVertically) {
                MathNodeView(node.base, fontSizeSp, textColor, isDisplay = false)
                Column(
                    verticalArrangement = Arrangement.Center,
                    modifier = Modifier.padding(start = 1.dp),
                ) {
                    if (node.superscript != null) {
                        Box(modifier = Modifier.padding(bottom = if (node.subscript == null) 6.dp else 0.dp)) {
                            MathNodeView(node.superscript, scriptSize, textColor, isDisplay = false)
                        }
                    }
                    if (node.subscript != null) {
                        Box(modifier = Modifier.padding(top = if (node.superscript == null) 6.dp else 0.dp)) {
                            MathNodeView(node.subscript, scriptSize, textColor, isDisplay = false)
                        }
                    }
                }
            }
        }

        is MathNode.BigOp -> {
            val limitSize = (fontSizeSp * 0.68f).coerceAtLeast(10f)
            val opSize = if (isDisplay) fontSizeSp * 1.45f else fontSizeSp * 1.15f
            if (isDisplay && (node.upper != null || node.lower != null)) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier.padding(horizontal = 3.dp),
                ) {
                    if (node.upper != null) {
                        MathNodeView(node.upper, limitSize, textColor, isDisplay = false)
                    }
                    Text(
                        text = node.symbol,
                        style = TextStyle(
                            fontFamily = FontFamily.Serif,
                            fontSize = opSize.sp,
                            lineHeight = (opSize * 1.05f).sp,
                            color = textColor,
                        ),
                    )
                    if (node.lower != null) {
                        MathNodeView(node.lower, limitSize, textColor, isDisplay = false)
                    }
                }
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = node.symbol,
                        style = TextStyle(
                            fontFamily = FontFamily.Serif,
                            fontSize = opSize.sp,
                            color = textColor,
                        ),
                    )
                    if (node.upper != null || node.lower != null) {
                        Column(modifier = Modifier.padding(start = 1.dp)) {
                            if (node.upper != null) {
                                MathNodeView(node.upper, limitSize, textColor, isDisplay = false)
                            }
                            if (node.lower != null) {
                                MathNodeView(node.lower, limitSize, textColor, isDisplay = false)
                            }
                        }
                    }
                }
            }
        }

        is MathNode.Matrix -> {
            val cellSize = (fontSizeSp * 0.9f).coerceAtLeast(11f)
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (node.leftDelim.isNotEmpty()) {
                    Text(
                        text = node.leftDelim,
                        style = TextStyle(
                            fontFamily = FontFamily.Serif,
                            fontSize = (fontSizeSp * (1.1f + 0.35f * (node.rows.size - 1).coerceAtLeast(0))).sp,
                            color = textColor,
                        ),
                    )
                }
                Column(
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier.padding(horizontal = 4.dp),
                ) {
                    for (row in node.rows) {
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            for (cell in row) {
                                MathNodeView(cell, cellSize, textColor, isDisplay = false)
                            }
                        }
                    }
                }
                if (node.rightDelim.isNotEmpty()) {
                    Text(
                        text = node.rightDelim,
                        style = TextStyle(
                            fontFamily = FontFamily.Serif,
                            fontSize = (fontSizeSp * (1.1f + 0.35f * (node.rows.size - 1).coerceAtLeast(0))).sp,
                            color = textColor,
                        ),
                    )
                }
            }
        }

        is MathNode.Overbar -> {
            Box(
                modifier = Modifier
                    .drawBehind {
                        drawLine(
                            color = textColor,
                            start = Offset(0f, 1.dp.toPx()),
                            end = Offset(size.width, 1.dp.toPx()),
                            strokeWidth = 1.1.dp.toPx(),
                        )
                    }
                    .padding(top = 2.dp),
            ) {
                MathNodeView(node.inner, fontSizeSp, textColor, isDisplay = false)
            }
        }
    }
}
