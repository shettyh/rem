package com.shettyh.rem.markdown

/**
 * Horizontal alignment fragment parsed from `asset:<64-hex>#left|#center|#right`.
 */
enum class ImageAlignment(val fragment: String) {
    Left("left"),
    Center("center"),
    Right("right"),
    ;

    companion object {
        fun fromFragment(fragment: String?): ImageAlignment? = when (fragment) {
            null -> Center
            "left" -> Left
            "center" -> Center
            "right" -> Right
            else -> null
        }
    }
}

sealed interface MarkdownImageSource {
    val alignment: ImageAlignment

    data class Asset(
        val hash: String,
        override val alignment: ImageAlignment = ImageAlignment.Center,
    ) : MarkdownImageSource

    data class Remote(
        val url: String,
        override val alignment: ImageAlignment = ImageAlignment.Center,
    ) : MarkdownImageSource
}

enum class TableColumnAlignment {
    Left,
    Center,
    Right,
    None,
}

sealed interface MarkdownBlock {
    val kind: String

    data class Heading(
        val level: Int,
        val text: String,
    ) : MarkdownBlock {
        override val kind: String = "heading"
    }

    data class Paragraph(
        val text: String,
    ) : MarkdownBlock {
        override val kind: String = "paragraph"
    }

    data class CodeBlock(
        val language: String?,
        val code: String,
    ) : MarkdownBlock {
        override val kind: String = "codeBlock"
    }

    data class MathBlock(
        val latex: String,
    ) : MarkdownBlock {
        override val kind: String = "mathBlock"
    }

    data class Blockquote(
        val text: String,
    ) : MarkdownBlock {
        override val kind: String = "blockquote"
    }

    data class BulletList(
        val items: List<String>,
    ) : MarkdownBlock {
        override val kind: String = "bulletList"
    }

    data class OrderedList(
        val items: List<String>,
    ) : MarkdownBlock {
        override val kind: String = "orderedList"
    }

    data class Table(
        val headers: List<String>,
        val alignments: List<TableColumnAlignment>,
        val rows: List<List<String>>,
    ) : MarkdownBlock {
        override val kind: String = "table"
    }

    data class Image(
        val alt: String,
        val source: MarkdownImageSource,
    ) : MarkdownBlock {
        override val kind: String = "image"
    }

    data class ImageOcclusion(
        val block: OcclusionBlock,
        val rawJson: String,
    ) : MarkdownBlock {
        override val kind: String = "imageOcclusion"
    }

    data class Audio(
        val label: String,
        val assetHash: String,
    ) : MarkdownBlock {
        override val kind: String = "audio"
    }

    data object Divider : MarkdownBlock {
        override val kind: String = "divider"
    }
}

sealed interface InlineSpan {
    val kind: String

    data class Text(val text: String) : InlineSpan {
        override val kind: String = "text"
    }

    data class Bold(val children: List<InlineSpan>) : InlineSpan {
        override val kind: String = "bold"
    }

    data class Italic(val children: List<InlineSpan>) : InlineSpan {
        override val kind: String = "italic"
    }

    data class BoldItalic(val children: List<InlineSpan>) : InlineSpan {
        override val kind: String = "boldItalic"
    }

    data class Strikethrough(val children: List<InlineSpan>) : InlineSpan {
        override val kind: String = "strikethrough"
    }

    data class Code(val text: String) : InlineSpan {
        override val kind: String = "code"
    }

    data class Link(val text: String, val url: String) : InlineSpan {
        override val kind: String = "link"
    }

    data class InlineMath(val latex: String) : InlineSpan {
        override val kind: String = "inlineMath"
    }

    data class Ruby(val base: String, val reading: String) : InlineSpan {
        override val kind: String = "ruby"
    }

    data class ClozeBlank(
        val index: Int,
        val hint: String?,
        val placeholder: String,
    ) : InlineSpan {
        override val kind: String = "clozeBlank"
    }

    data class ClozeReveal(
        val index: Int,
        val rawText: String,
        val children: List<InlineSpan>,
    ) : InlineSpan {
        override val kind: String = "clozeReveal"

        val containsInlineMath: Boolean
            get() = children.any { it.hasInlineMath() }
    }
}

fun InlineSpan.plainText(): String = when (this) {
    is InlineSpan.Text -> text
    is InlineSpan.Bold -> children.joinToString("") { it.plainText() }
    is InlineSpan.Italic -> children.joinToString("") { it.plainText() }
    is InlineSpan.BoldItalic -> children.joinToString("") { it.plainText() }
    is InlineSpan.Strikethrough -> children.joinToString("") { it.plainText() }
    is InlineSpan.Code -> text
    is InlineSpan.Link -> text
    is InlineSpan.InlineMath -> LatexMathFormatter.formatUnicode(latex)
    is InlineSpan.Ruby -> base
    is InlineSpan.ClozeBlank -> placeholder
    is InlineSpan.ClozeReveal -> children.joinToString("") { it.plainText() }
}

private fun InlineSpan.hasInlineMath(): Boolean = when (this) {
    is InlineSpan.InlineMath -> true
    is InlineSpan.Bold -> children.any { it.hasInlineMath() }
    is InlineSpan.Italic -> children.any { it.hasInlineMath() }
    is InlineSpan.BoldItalic -> children.any { it.hasInlineMath() }
    is InlineSpan.Strikethrough -> children.any { it.hasInlineMath() }
    is InlineSpan.ClozeReveal -> children.any { it.hasInlineMath() }
    else -> false
}
