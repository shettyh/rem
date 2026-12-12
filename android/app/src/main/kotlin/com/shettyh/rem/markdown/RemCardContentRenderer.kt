package com.shettyh.rem.markdown

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.OpenInFull
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.ImageLoader
import coil3.compose.AsyncImagePainter
import coil3.compose.rememberAsyncImagePainter
import coil3.request.ImageRequest
import com.shettyh.rem.contracts.CardContentRenderer
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.delay
import kotlin.math.max

/**
 * Production implementation of [CardContentRenderer] rendering Markdown blocks/inlines,
 * Cloze pills, Japanese Furigana ruby layout, offline Apache-2.0 LaTeX math, Coil 3
 * `asset:<hash>` images/GIFs, Media3 ExoPlayer audio pills, and `rem-occlusion` v1 diagrams.
 */
class RemCardContentRenderer(
    private val engine: RemEngine,
    private val imageLoaderOverride: ImageLoader? = null,
    private val audioPlayerFactoryOverride: RemAudioPlayerFactory? = null,
) : CardContentRenderer {

    @Composable
    override fun Render(
        markdown: String,
        isRevealed: Boolean,
        clozeIndex: Int?,
        textScale: Float,
        modifier: Modifier,
        onOpenImageLightbox: (assetHash: String, occlusionJson: String?, isRevealed: Boolean) -> Unit,
    ) {
        val context = LocalContext.current
        val localImageLoader = LocalRemImageLoader.current
        val resolvedImageLoader = imageLoaderOverride
            ?: localImageLoader
            ?: remember(context, engine) { RemImageLoaderFactory.create(context, engine) }
        val resolvedAudioFactory = audioPlayerFactoryOverride ?: LocalRemAudioPlayerFactory.current

        val blocks = remember(markdown) { MarkdownParser.parseBlocks(markdown) }
        val baseFontSizeSp = (17f * textScale).coerceIn(12f, 34f)
        val codeFontSizeSp = (13f * textScale).coerceIn(10.5f, 24f)

        Column(
            modifier = modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            for (block in blocks) {
                RenderMarkdownBlock(
                    block = block,
                    isRevealed = isRevealed,
                    clozeIndex = clozeIndex,
                    baseFontSizeSp = baseFontSizeSp,
                    codeFontSizeSp = codeFontSizeSp,
                    engine = engine,
                    imageLoader = resolvedImageLoader,
                    audioPlayerFactory = resolvedAudioFactory,
                    onOpenImageLightbox = onOpenImageLightbox,
                )
            }
        }
    }
}

@Composable
private fun RenderMarkdownBlock(
    block: MarkdownBlock,
    isRevealed: Boolean,
    clozeIndex: Int?,
    baseFontSizeSp: Float,
    codeFontSizeSp: Float,
    engine: RemEngine,
    imageLoader: ImageLoader,
    audioPlayerFactory: RemAudioPlayerFactory,
    onOpenImageLightbox: (assetHash: String, occlusionJson: String?, isRevealed: Boolean) -> Unit,
) {
    val colors = RemThemeTokens.colors
    val bodyStyle = MaterialTheme.typography.bodyLarge.copy(
        fontSize = baseFontSizeSp.sp,
        lineHeight = (baseFontSizeSp * 1.48f).sp,
    )

    when (block) {
        is MarkdownBlock.Heading -> {
            val scale = when (block.level) {
                1 -> 1.38f
                2 -> 1.24f
                3 -> 1.14f
                4 -> 1.06f
                5 -> 1.0f
                else -> 0.94f
            }
            val headingSize = baseFontSizeSp * scale
            val spans = remember(block.text, clozeIndex, isRevealed) {
                MarkdownParser.parseInline(block.text, clozeIndex, isRevealed)
            }
            RichInlineText(
                spans = spans,
                baseStyle = bodyStyle.copy(
                    fontSize = headingSize.sp,
                    lineHeight = (headingSize * 1.3f).sp,
                    fontWeight = FontWeight.Bold,
                ),
                textColor = if (block.level >= 6) colors.muted else colors.text,
            )
        }

        is MarkdownBlock.Paragraph -> {
            val spans = remember(block.text, clozeIndex, isRevealed) {
                MarkdownParser.parseInline(block.text, clozeIndex, isRevealed)
            }
            RichInlineText(
                spans = spans,
                baseStyle = bodyStyle,
                textColor = colors.text,
            )
        }

        is MarkdownBlock.CodeBlock -> {
            FencedCodeBlockView(
                code = block.code,
                language = block.language,
                fontSizeSp = codeFontSizeSp,
            )
        }

        is MarkdownBlock.MathBlock -> {
            DisplayMathBlock(
                latex = block.latex,
                fontSizeSp = baseFontSizeSp,
                textColor = colors.text,
            )
        }

        is MarkdownBlock.Blockquote -> {
            val quoteSize = (baseFontSizeSp - 1.2f).coerceAtLeast(13f)
            val spans = remember(block.text, clozeIndex, isRevealed) {
                MarkdownParser.parseInline(block.text, clozeIndex, isRevealed)
            }
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(IntrinsicSize.Min)
                    .padding(vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Box(
                    modifier = Modifier
                        .width(3.dp)
                        .fillMaxHeight()
                        .clip(RoundedCornerShape(2.dp))
                        .background(colors.borderStrong),
                )
                RichInlineText(
                    spans = spans,
                    baseStyle = bodyStyle.copy(
                        fontSize = quoteSize.sp,
                        lineHeight = (quoteSize * 1.45f).sp,
                    ),
                    textColor = colors.muted,
                    modifier = Modifier.weight(1f),
                )
            }
        }

        is MarkdownBlock.BulletList -> {
            Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                for (item in block.items) {
                    val spans = remember(item, clozeIndex, isRevealed) {
                        MarkdownParser.parseInline(item, clozeIndex, isRevealed)
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Text(
                            text = "•",
                            style = bodyStyle.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.muted,
                        )
                        RichInlineText(
                            spans = spans,
                            baseStyle = bodyStyle,
                            textColor = colors.text,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }

        is MarkdownBlock.OrderedList -> {
            Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                for ((idx, item) in block.items.withIndex()) {
                    val spans = remember(item, clozeIndex, isRevealed) {
                        MarkdownParser.parseInline(item, clozeIndex, isRevealed)
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = "${idx + 1}.",
                            style = bodyStyle.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.SemiBold,
                                fontSize = (baseFontSizeSp - 1f).coerceAtLeast(12f).sp,
                            ),
                            color = colors.muted,
                        )
                        RichInlineText(
                            spans = spans,
                            baseStyle = bodyStyle,
                            textColor = colors.text,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }

        is MarkdownBlock.Table -> {
            GfmTableView(
                table = block,
                baseFontSizeSp = (baseFontSizeSp - 2f).coerceAtLeast(12.5f),
                clozeIndex = clozeIndex,
                isRevealed = isRevealed,
            )
        }

        is MarkdownBlock.Image -> {
            MarkdownImageBlockView(
                alt = block.alt,
                source = block.source,
                imageLoader = imageLoader,
                onOpenLightbox = { hash -> onOpenImageLightbox(hash, null, isRevealed) },
            )
        }

        is MarkdownBlock.ImageOcclusion -> {
            ImageOcclusionCardView(
                block = block.block,
                rawJson = block.rawJson,
                imageLoader = imageLoader,
                activeClozeIndex = clozeIndex,
                isRevealed = isRevealed,
                onOpenLightbox = onOpenImageLightbox,
            )
        }

        is MarkdownBlock.Audio -> {
            RemAudioPill(
                label = block.label,
                assetHash = block.assetHash,
                engine = engine,
                playerFactory = audioPlayerFactory,
            )
        }

        MarkdownBlock.Divider -> {
            HorizontalDivider(
                thickness = 1.dp,
                color = colors.border,
                modifier = Modifier.padding(vertical = 4.dp),
            )
        }
    }
}

@Composable
private fun FencedCodeBlockView(
    code: String,
    language: String?,
    fontSizeSp: Float,
) {
    val colors = RemThemeTokens.colors
    val clipboard = LocalClipboardManager.current
    var copied by remember(code) { mutableStateOf(false) }

    LaunchedEffect(copied) {
        if (copied) {
            delay(1500L)
            copied = false
        }
    }

    val highlighted = remember(code, language) {
        CodeHighlighter.highlight(code, language)
    }
    val shape = RoundedCornerShape(11.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.codeBg)
            .border(1.dp, Color.White.copy(alpha = 0.08f), shape),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 13.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = language?.lowercase() ?: "code",
                style = MaterialTheme.typography.labelSmall.copy(
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold,
                ),
                color = Color.White.copy(alpha = 0.68f),
            )
            Text(
                text = if (copied) "Copied" else "Copy",
                style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                color = if (copied) colors.good else Color.White.copy(alpha = 0.78f),
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .clickable {
                        clipboard.setText(AnnotatedString(code))
                        copied = true
                    }
                    .padding(horizontal = 8.dp, vertical = 4.dp)
                    .semantics {
                        contentDescription = if (copied) "Code copied" else "Copy code"
                    },
            )
        }

        SelectionContainer {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(start = 13.dp, end = 13.dp, bottom = 12.dp),
            ) {
                Text(
                    text = highlighted,
                    style = TextStyle(
                        fontFamily = FontFamily.Monospace,
                        fontSize = fontSizeSp.sp,
                        lineHeight = (fontSizeSp * 1.45f).sp,
                        color = colors.codeFg,
                    ),
                    softWrap = false,
                )
            }
        }
    }
}

@Composable
private fun GfmTableView(
    table: MarkdownBlock.Table,
    baseFontSizeSp: Float,
    clozeIndex: Int?,
    isRevealed: Boolean,
) {
    val colCount = table.headers.size
    if (colCount == 0) return

    val colors = RemThemeTokens.colors
    val shape = RoundedCornerShape(10.dp)
    val cellStyle = MaterialTheme.typography.bodyMedium.copy(
        fontSize = baseFontSizeSp.sp,
        lineHeight = (baseFontSizeSp * 1.38f).sp,
    )
    val rowCount = 1 + table.rows.size

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
    ) {
        Layout(
            modifier = Modifier
                .clip(shape)
                .background(colors.surface)
                .border(1.dp, colors.border, shape),
            content = {
                // Index 0: header row background
                Box(modifier = Modifier.background(colors.bgInset))

                // Indices 1..table.rows.size: horizontal dividers before each data row
                repeat(table.rows.size) {
                    HorizontalDivider(thickness = 1.dp, color = colors.border)
                }

                // Header cells
                for ((colIdx, header) in table.headers.withIndex()) {
                    val colAlign = table.alignments.getOrElse(colIdx) { TableColumnAlignment.None }
                    val spans = remember(header, clozeIndex, isRevealed) {
                        MarkdownParser.parseInline(header, clozeIndex, isRevealed)
                    }
                    Box(modifier = Modifier.padding(horizontal = 12.dp, vertical = 9.dp)) {
                        RichInlineText(
                            spans = spans,
                            baseStyle = cellStyle.copy(
                                fontWeight = FontWeight.SemiBold,
                                textAlign = colAlign.toTextAlign(),
                            ),
                            textColor = colors.text,
                        )
                    }
                }

                // Data cells
                for (row in table.rows) {
                    for (colIdx in 0 until colCount) {
                        val cell = row.getOrElse(colIdx) { "" }
                        val colAlign = table.alignments.getOrElse(colIdx) { TableColumnAlignment.None }
                        val spans = remember(cell, clozeIndex, isRevealed) {
                            MarkdownParser.parseInline(cell, clozeIndex, isRevealed)
                        }
                        Box(modifier = Modifier.padding(horizontal = 12.dp, vertical = 9.dp)) {
                            RichInlineText(
                                spans = spans,
                                baseStyle = cellStyle.copy(textAlign = colAlign.toTextAlign()),
                                textColor = colors.text,
                            )
                        }
                    }
                }
            },
        ) { measurables, _ ->
            val minColPx = 96.dp.roundToPx()
            val maxColPx = 260.dp.roundToPx()
            val dividerHeightPx = 1.dp.roundToPx().coerceAtLeast(1)

            val headerBgMeasurable = measurables[0]
            val dividerMeasurables = measurables.subList(1, 1 + table.rows.size)
            val cellMeasurables = measurables.subList(1 + table.rows.size, measurables.size)

            val cellConstraints = Constraints(minWidth = 0, maxWidth = maxColPx)
            val colWidths = IntArray(colCount) { minColPx }
            val rowHeights = IntArray(rowCount)
            val cellPlaceables = Array(rowCount) { r ->
                Array(colCount) { c ->
                    val placeable = cellMeasurables[r * colCount + c].measure(cellConstraints)
                    colWidths[c] = max(colWidths[c], placeable.width)
                    rowHeights[r] = max(rowHeights[r], placeable.height)
                    placeable
                }
            }

            val totalWidth = colWidths.sum()
            val totalHeight = rowHeights.sum() + dividerHeightPx * table.rows.size

            val headerBgPlaceable = headerBgMeasurable.measure(
                Constraints.fixed(totalWidth, rowHeights[0]),
            )
            val dividerPlaceables = dividerMeasurables.map {
                it.measure(Constraints.fixed(totalWidth, dividerHeightPx))
            }

            layout(totalWidth, totalHeight) {
                headerBgPlaceable.placeRelative(0, 0)
                var y = 0
                for (r in 0 until rowCount) {
                    if (r > 0) {
                        dividerPlaceables[r - 1].placeRelative(0, y)
                        y += dividerHeightPx
                    }
                    var x = 0
                    for (c in 0 until colCount) {
                        val p = cellPlaceables[r][c]
                        val align = table.alignments.getOrElse(c) { TableColumnAlignment.None }
                        val cellX = when (align) {
                            TableColumnAlignment.Center -> x + (colWidths[c] - p.width) / 2
                            TableColumnAlignment.Right -> x + colWidths[c] - p.width
                            TableColumnAlignment.Left, TableColumnAlignment.None -> x
                        }
                        val cellY = y + (rowHeights[r] - p.height) / 2
                        p.placeRelative(cellX, cellY)
                        x += colWidths[c]
                    }
                    y += rowHeights[r]
                }
            }
        }
    }
}

private fun TableColumnAlignment.toTextAlign(): TextAlign = when (this) {
    TableColumnAlignment.Center -> TextAlign.Center
    TableColumnAlignment.Right -> TextAlign.End
    TableColumnAlignment.Left, TableColumnAlignment.None -> TextAlign.Start
}

@Composable
private fun MarkdownImageBlockView(
    alt: String,
    source: MarkdownImageSource,
    imageLoader: ImageLoader,
    onOpenLightbox: (assetHash: String) -> Unit,
) {
    val context = LocalContext.current
    val colors = RemThemeTokens.colors
    val horizontalAlignment = when (source.alignment) {
        ImageAlignment.Left -> Alignment.Start
        ImageAlignment.Center -> Alignment.CenterHorizontally
        ImageAlignment.Right -> Alignment.End
    }

    Column(
        modifier = Modifier.fillMaxWidth(),
        horizontalAlignment = horizontalAlignment,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        when (source) {
            is MarkdownImageSource.Asset -> {
                val request = remember(source.hash) {
                    ImageRequest.Builder(context)
                        .data(RemAssetImageRequest(source.hash))
                        .build()
                }
                val painter = rememberAsyncImagePainter(model = request, imageLoader = imageLoader)
                val state by painter.state.collectAsState()
                val shape = RoundedCornerShape(11.dp)

                when (state) {
                    is AsyncImagePainter.State.Success -> {
                        Box(
                            modifier = Modifier
                                .clip(shape)
                                .border(1.dp, colors.border, shape)
                                .clickable { onOpenLightbox(source.hash) }
                                .semantics {
                                    contentDescription = if (alt.isBlank()) {
                                        "Image. Tap to zoom"
                                    } else {
                                        "$alt. Tap to zoom"
                                    }
                                },
                        ) {
                            Image(
                                painter = painter,
                                contentDescription = alt.ifBlank { "Card image" },
                                contentScale = ContentScale.Fit,
                                modifier = Modifier
                                    .widthIn(max = 520.dp)
                                    .heightIn(max = 340.dp),
                            )
                            Box(
                                modifier = Modifier
                                    .align(Alignment.BottomEnd)
                                    .padding(8.dp)
                                    .size(28.dp)
                                    .clip(CircleShape)
                                    .background(Color.Black.copy(alpha = 0.56f)),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.OpenInFull,
                                    contentDescription = null,
                                    tint = Color.White,
                                    modifier = Modifier.size(14.dp),
                                )
                            }
                        }
                        if (alt.isNotBlank()) {
                            Text(
                                text = alt,
                                style = MaterialTheme.typography.bodySmall,
                                color = colors.muted,
                            )
                        }
                    }

                    is AsyncImagePainter.State.Error -> {
                        MissingDiagramPlaceholder(
                            title = alt.ifBlank { "Image not downloaded yet" },
                            subtitle = "asset:${source.hash.take(12)}… · sync online to cache offline",
                        )
                    }

                    else -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 80.dp)
                                .clip(shape)
                                .background(colors.bgInset)
                                .border(1.dp, colors.border, shape),
                            contentAlignment = Alignment.Center,
                        ) {
                            CircularProgressIndicator(
                                color = colors.accent,
                                strokeWidth = 2.dp,
                                modifier = Modifier.size(22.dp),
                            )
                        }
                    }
                }
            }

            is MarkdownImageSource.Remote -> {
                MissingDiagramPlaceholder(
                    title = alt.ifBlank { "Remote image unavailable offline" },
                    subtitle = source.url,
                )
            }
        }
    }
}
