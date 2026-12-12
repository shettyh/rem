package com.shettyh.rem.markdown

import androidx.test.core.app.ApplicationProvider
import coil3.fetch.SourceFetchResult
import coil3.request.Options
import com.shettyh.rem.ffi.FakeRemEngine
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

@RunWith(RobolectricTestRunner::class)
class OcclusionAndMathUnitTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private val sampleHashA = "a".repeat(64)
    private val sampleHashB = "b".repeat(64)
    private val sampleHashC = "c".repeat(64)

    @Test
    fun occlusionSerializeRoundTripRoundsTo4DecimalsAndOmitsGroupField() {
        val block = OcclusionBlock(
            v = 1,
            image = "asset:$sampleHashA",
            mode = OcclusionMode.HideOne,
            alt = "CPU Pipeline",
            masks = listOf(
                OcclusionMask(
                    id = 1,
                    type = OcclusionShapeType.Rect,
                    x = 0.123456,
                    y = 0.25,
                    w = 0.3,
                    h = 0.15,
                    label = "Fetch",
                ),
                OcclusionMask(
                    id = 1,
                    type = OcclusionShapeType.Ellipse,
                    x = 0.50005,
                    y = -0.0,
                    w = 0.49995,
                    h = 1.0,
                ),
            ),
        )

        val rawJson = OcclusionParser.serializeJson(block)
        assertFalse("Schema must never emit a 'group' field", rawJson.contains("\"group\""))
        assertTrue(rawJson.contains("\"v\":1"))
        assertTrue(rawJson.contains("\"mode\":\"hide-one\""))

        val fenced = OcclusionParser.serializeBlock(block)
        val parsed = OcclusionParser.parseBlocks(fenced)
        assertEquals(1, parsed.size)
        assertEquals(0.1235, parsed[0].masks[0].x, 1e-6)
        assertEquals("Fetch", parsed[0].masks[0].label)
        assertTrue(parsed[0].masks[1].x + parsed[0].masks[1].w <= 1.0 + 1e-6)
        assertEquals(listOf(1), OcclusionParser.extractIndices(fenced))
        assertEquals("[Image occlusion: CPU Pipeline]", OcclusionParser.stripMarkup(fenced))
    }

    @Test
    fun occlusionEnforcesMaxMasksAndClosesUnclosedHeaderFences() {
        val masks = (1..250).map { idx ->
            OcclusionMask(
                id = idx,
                type = OcclusionShapeType.Rect,
                x = 0.01,
                y = 0.01,
                w = 0.1,
                h = 0.1,
            )
        }
        val block = OcclusionBlock(
            v = 1,
            image = "asset:$sampleHashA",
            mode = OcclusionMode.HideAll,
            masks = masks,
        )
        val json = OcclusionParser.serializeJson(block)
        val parsed = OcclusionParser.parseJson(json)
        assertNotNull(parsed)
        assertEquals(OcclusionParser.MAX_OCCLUSION_MASKS, parsed!!.masks.size)

        val composed = OcclusionParser.composeDocument(
            header = "# Diagram\n```rust\nlet x = 1;",
            block = block.copy(masks = masks.take(2)),
            footer = "Footer text",
        )
        val blocks = MarkdownParser.parseBlocks(composed)
        assertTrue(blocks.any { it is MarkdownBlock.ImageOcclusion })
        assertTrue(composed.endsWith("Footer text"))
    }

    @Test
    fun latexMathParsesFractionsRootsMatricesAndHandlesMalformedInputGracefully() {
        val fracAst = LatexMathFormatter.parseAst("""\frac{-b \pm \sqrt{b^2 - 4ac}}{2a}""")
        assertTrue(fracAst is MathNode.Fraction)

        val sumAst = LatexMathFormatter.parseAst("""\sum_{n=1}^{\infty} \frac{1}{n^2}""")
        assertTrue(sumAst is MathNode.Row)

        val matrixAst = LatexMathFormatter.parseAst("""\begin{pmatrix} a & b \\ c & d \end{pmatrix}""")
        assertTrue(matrixAst is MathNode.Matrix)
        assertEquals(2, (matrixAst as MathNode.Matrix).rows.size)

        // Malformed / unclosed braces must never throw
        val malformed = LatexMathFormatter.parseAst("""\frac{\sqrt{a + {{{ \begin{pmatrix}""")
        assertNotNull(malformed)
        assertTrue(LatexMathFormatter.formatUnicode("""\alpha + \beta \in \mathbb{R}""").contains("ℝ"))
    }

    @Test
    fun audioAssetCacheStoresUnderAudioDirAndEvictsLru() {
        val cacheDir = tempFolder.newFolder("cache")
        val cache = AudioAssetCache(cacheDir = cacheDir, maxBytes = 250L, maxEntries = 2)

        val fileA = cache.getOrPut(sampleHashA) { ByteArray(100) { 1 } }
        assertEquals(File(File(cacheDir, "audio"), sampleHashA), fileA)
        fileA.setLastModified(1_000L)

        val fileB = cache.getOrPut(sampleHashB) { ByteArray(100) { 2 } }
        fileB.setLastModified(2_000L)
        assertEquals(2, cache.currentEntryCount())

        // Touch A so B becomes least-recently used
        val hitA = cache.getIfPresent(sampleHashA)
        assertNotNull(hitA)
        hitA!!.setLastModified(3_000L)

        // Insert C -> exceeds maxEntries (2) and maxBytes (250) -> should evict B (oldest)
        val fileC = cache.getOrPut(sampleHashC) { ByteArray(100) { 3 } }
        assertTrue(fileC.isFile)
        assertEquals(2, cache.currentEntryCount())
        assertNull("Expected oldest entry B to be evicted", cache.getIfPresent(sampleHashB))
        assertNotNull("Expected recently-used entry A to remain", cache.getIfPresent(sampleHashA))
        assertNotNull("Expected newly-written entry C to remain", cache.getIfPresent(sampleHashC))

        assertThrows(IllegalArgumentException::class.java) {
            cache.getOrPut("not-a-valid-hash") { ByteArray(10) }
        }
    }

    @Test
    fun remAssetFetcherServesBytesAndMimeFromRemEngine() = runTest {
        val engine = FakeRemEngine()
        val pngBytes = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        val hash = engine.putAsset(pngBytes, "image/png")

        val options = Options(ApplicationProvider.getApplicationContext())
        val fetcher = RemAssetFetcher(engine = engine, hash = hash, options = options)
        val result = fetcher.fetch()
        assertTrue(result is SourceFetchResult)
        val sourceResult = result as SourceFetchResult
        assertEquals("image/png", sourceResult.mimeType)
        assertTrue(sourceResult.source.source().readByteArray().contentEquals(pngBytes))

        val missingFetcher = RemAssetFetcher(engine = engine, hash = sampleHashB, options = options)
        var threwMissing = false
        try {
            missingFetcher.fetch()
        } catch (e: RemAssetMissingException) {
            threwMissing = true
            assertEquals(sampleHashB, e.hash)
        }
        assertTrue("Expected RemAssetMissingException for unknown hash", threwMissing)
    }

    @Test
    fun codeHighlighterHighlightsKeywordsStringsAndComments() {
        val rust = CodeHighlighter.highlight(
            code = "pub fn answer() -> String {\n    // comment\n    \"42\".into()\n}",
            language = "rust",
        )
        assertTrue(rust.spanStyles.isNotEmpty())
        assertEquals("pub fn answer() -> String {\n    // comment\n    \"42\".into()\n}", rust.text)

        val py = CodeHighlighter.highlight("# python comment\ndef f(): return 1", "python")
        assertTrue(py.spanStyles.isNotEmpty())
    }

    @Test
    fun inlineCodeProtectsAudioAndImageSyntaxInParagraphs() {
        val md = "Use `[Audio: Sample](asset:$sampleHashA)` and `![Alt](asset:$sampleHashB)` literally."
        val blocks = MarkdownParser.parseBlocks(md)
        assertEquals(1, blocks.size)
        assertTrue(blocks[0] is MarkdownBlock.Paragraph)
        val spans = MarkdownParser.parseInline((blocks[0] as MarkdownBlock.Paragraph).text)
        assertTrue(spans.any { it is InlineSpan.Code && it.text == "[Audio: Sample](asset:$sampleHashA)" })
        assertTrue(spans.any { it is InlineSpan.Code && it.text == "![Alt](asset:$sampleHashB)" })
    }
}
