package com.shettyh.rem.markdown

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle

/**
 * Lightweight GitHub-Dark syntax highlighter for fenced code blocks, mirroring
 * `ios/RemApp/Markdown/MarkdownBlockParser.swift` (`CodeHighlighter`).
 */
object CodeHighlighter {
    private val kwColor = Color(0xFFFF7B72)
    private val strColor = Color(0xFFA5D6FF)
    private val typeColor = Color(0xFFD2A8FF)
    private val numColor = Color(0xFF79C0FF)
    private val commentColor = Color(0xFF8B949E)
    private val plainColor = Color(0xFFECEAF6)

    private val keywords: Set<String> = setOf(
        "fn", "let", "mut", "pub", "struct", "enum", "impl", "trait", "for", "in",
        "match", "if", "else", "while", "loop", "return", "async", "await", "use",
        "mod", "where", "const", "static", "type", "self", "Self", "true", "false",
        "func", "var", "val", "fun", "class", "object", "data", "sealed", "suspend",
        "override", "open", "companion", "when", "actor", "protocol", "extension",
        "guard", "switch", "case", "default", "import", "package", "throws", "throw",
        "try", "catch", "finally", "final", "private", "public", "internal", "protected",
        "nil", "function", "export", "from", "satisfies", "as", "is", "interface",
        "extends", "implements", "new", "null", "undefined", "def", "lambda", "None",
        "True", "False", "select", "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES",
        "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "PRIMARY", "KEY", "ORDER", "BY",
    )

    private val hashCommentLanguages: Set<String> = setOf(
        "py", "python", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "rb", "ruby",
    )

    fun highlight(code: String, language: String?): AnnotatedString = buildAnnotatedString {
        val lines = code.split('\n')
        val usesHashComment = language?.lowercase() in hashCommentLanguages
        for ((lineIdx, line) in lines.withIndex()) {
            if (lineIdx > 0) append('\n')
            highlightLine(line, usesHashComment)
        }
    }

    private fun AnnotatedString.Builder.highlightLine(line: String, usesHashComment: Boolean) {
        var i = 0
        val n = line.length
        while (i < n) {
            val c = line[i]

            // Line comments: //, --, or # for hash-comment languages
            if ((c == '/' && i + 1 < n && line[i + 1] == '/') ||
                (c == '-' && i + 1 < n && line[i + 1] == '-') ||
                (usesHashComment && c == '#')
            ) {
                withStyle(SpanStyle(color = commentColor)) {
                    append(line.substring(i))
                }
                break
            }

            // Strings ('...', "...", `...`)
            if (c == '"' || c == '\'' || c == '`') {
                var j = i + 1
                while (j < n) {
                    if (line[j] == '\\' && j + 1 < n) {
                        j += 2
                        continue
                    }
                    if (line[j] == c) {
                        j++
                        break
                    }
                    j++
                }
                withStyle(SpanStyle(color = strColor)) {
                    append(line.substring(i, j))
                }
                i = j
                continue
            }

            // Numbers
            if (c.isDigit()) {
                var j = i + 1
                while (j < n && (line[j].isDigit() || line[j] == '.' || line[j] == '_' ||
                        line[j] == 'x' || line[j] == 'X' || line[j] in 'a'..'f' || line[j] in 'A'..'F')
                ) {
                    j++
                }
                withStyle(SpanStyle(color = numColor)) {
                    append(line.substring(i, j))
                }
                i = j
                continue
            }

            // Identifiers / Keywords / PascalCase Types
            if (c.isLetter() || c == '_') {
                var j = i + 1
                while (j < n && (line[j].isLetterOrDigit() || line[j] == '_')) {
                    j++
                }
                val word = line.substring(i, j)
                val color = when {
                    word in keywords -> kwColor
                    word.length > 1 && word[0].isUpperCase() -> typeColor
                    else -> plainColor
                }
                withStyle(SpanStyle(color = color)) {
                    append(word)
                }
                i = j
                continue
            }

            // Plain punctuation / whitespace
            var j = i + 1
            while (j < n) {
                val nc = line[j]
                if (nc.isLetterOrDigit() || nc == '_' || nc == '"' || nc == '\'' || nc == '`' ||
                    nc == '/' || nc == '-' || (usesHashComment && nc == '#')
                ) {
                    break
                }
                j++
            }
            withStyle(SpanStyle(color = plainColor)) {
                append(line.substring(i, j))
            }
            i = j
        }
    }
}
