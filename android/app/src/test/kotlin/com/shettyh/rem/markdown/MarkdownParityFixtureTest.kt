package com.shettyh.rem.markdown

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Exercises all 25 cross-platform test cases in `docs/fixtures/markdown_parity.json`.
 */
class MarkdownParityFixtureTest {

    private val json = Json { ignoreUnknownKeys = false }

    private fun locateFixtureFile(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        repeat(6) {
            val candidate = File(dir, "docs/fixtures/markdown_parity.json")
            if (candidate.isFile) return candidate
            dir = dir?.parentFile
        }
        error("Could not locate docs/fixtures/markdown_parity.json from ${System.getProperty("user.dir")}")
    }

    @Test
    fun allCrossPlatformMarkdownParityFixturesPass() {
        val fixtureFile = locateFixtureFile()
        val root = json.parseToJsonElement(fixtureFile.readText()).jsonObject
        assertEquals(1, root["schemaVersion"]!!.jsonPrimitive.int)

        val cases = root["cases"]!!.jsonArray
        assertTrue("Expected at least 25 parity fixture cases, got ${cases.size}", cases.size >= 25)

        for (caseEl in cases) {
            val caseObj = caseEl.jsonObject
            val id = caseObj["id"]!!.jsonPrimitive.content
            val markdown = caseObj["markdown"]!!.jsonPrimitive.content
            val clozeIndex = caseObj["clozeIndex"]?.jsonPrimitive?.intOrNull
            val isRevealed = caseObj["isRevealed"]?.jsonPrimitive?.booleanOrNull ?: false
            val expected = caseObj["expected"]!!.jsonObject

            val blocks = MarkdownParser.parseBlocks(markdown)

            // 1. Occlusion validity flag
            expected["valid"]?.jsonPrimitive?.booleanOrNull?.let { expectedValid ->
                assertEquals(
                    "[$id] occlusion validity mismatch",
                    expectedValid,
                    OcclusionParser.hasOcclusion(markdown),
                )
            }

            // 2. Block kinds
            expected["blockKinds"]?.jsonArray?.let { expectedKindsJson ->
                val expectedKinds = expectedKindsJson.map { it.jsonPrimitive.content }
                assertEquals(
                    "[$id] blockKinds mismatch",
                    expectedKinds,
                    blocks.map { it.kind },
                )
            }

            // 3. Detailed block assertions
            expected["blocks"]?.jsonArray?.let { expectedBlocks ->
                assertEquals("[$id] block count mismatch", expectedBlocks.size, blocks.size)
                for (idx in expectedBlocks.indices) {
                    assertBlockMatches(
                        caseId = id,
                        expected = expectedBlocks[idx].jsonObject,
                        actual = blocks[idx],
                        clozeIndex = clozeIndex,
                    )
                }
            }

            // 4. Cloze indices (must ignore fenced code blocks & inline code)
            expected["clozeIndices"]?.jsonArray?.let { expectedIndicesJson ->
                val expectedIndices = expectedIndicesJson.map { it.jsonPrimitive.int }
                assertEquals(
                    "[$id] clozeIndices mismatch",
                    expectedIndices,
                    ClozeParser.extractIndices(markdown),
                )
            }

            // 5. Inline spans (evaluated on first paragraph block)
            expected["inlineSpans"]?.jsonArray?.let { expectedSpansJson ->
                val paragraph = blocks.filterIsInstance<MarkdownBlock.Paragraph>().firstOrNull()
                assertNotNull("[$id] expected a paragraph block for inlineSpans", paragraph)
                val actualSpans = MarkdownParser.parseInline(
                    raw = paragraph!!.text,
                    clozeIndex = clozeIndex,
                    isRevealed = isRevealed,
                )
                assertEquals(
                    "[$id] inlineSpans count mismatch: actual=$actualSpans",
                    expectedSpansJson.size,
                    actualSpans.size,
                )
                for (idx in expectedSpansJson.indices) {
                    assertInlineSpanMatches(
                        caseId = id,
                        expected = expectedSpansJson[idx].jsonObject,
                        actual = actualSpans[idx],
                    )
                }
            }

            // 6. Ruby tokens
            expected["rubyTokens"]?.jsonArray?.let { expectedRubyJson ->
                val expectedTokens = expectedRubyJson.map { tokenEl ->
                    val obj = tokenEl.jsonObject
                    val readingEl = obj["reading"]
                    val reading = if (readingEl == null || readingEl is JsonNull) {
                        null
                    } else {
                        readingEl.jsonPrimitive.contentOrNull
                    }
                    RubyToken(
                        base = obj["base"]!!.jsonPrimitive.content,
                        reading = reading,
                    )
                }
                val actualTokens = MarkdownParser.extractRubyTokens(
                    markdown = markdown,
                    clozeIndex = clozeIndex,
                    isRevealed = isRevealed,
                )
                val annotatedOnly = actualTokens.filter { it.reading != null }
                when {
                    expectedTokens.isEmpty() -> {
                        assertEquals("[$id] expected no ruby tokens", emptyList<RubyToken>(), annotatedOnly)
                    }
                    expectedTokens.all { it.reading != null } -> {
                        assertEquals("[$id] annotated rubyTokens mismatch", expectedTokens, annotatedOnly)
                    }
                    else -> {
                        assertEquals("[$id] full rubyTokens mismatch", expectedTokens, actualTokens)
                    }
                }
            }

            // 7. Plain-text preview
            expected["plainTextPreview"]?.jsonPrimitive?.contentOrNull?.let { expectedPreview ->
                assertEquals(
                    "[$id] plainTextPreview mismatch",
                    expectedPreview,
                    MarkdownParser.plainTextPreview(markdown),
                )
            }
        }
    }

    private fun assertBlockMatches(
        caseId: String,
        expected: JsonObject,
        actual: MarkdownBlock,
        clozeIndex: Int?,
    ) {
        val kind = expected["kind"]!!.jsonPrimitive.content
        assertEquals("[$caseId] block kind mismatch", kind, actual.kind)
        when (kind) {
            "heading" -> {
                val h = actual as MarkdownBlock.Heading
                assertEquals("[$caseId] heading level", expected["level"]!!.jsonPrimitive.int, h.level)
                assertEquals("[$caseId] heading text", expected["text"]!!.jsonPrimitive.content, h.text)
            }

            "paragraph" -> {
                val p = actual as MarkdownBlock.Paragraph
                assertEquals("[$caseId] paragraph text", expected["text"]!!.jsonPrimitive.content, p.text)
            }

            "divider" -> {
                assertEquals(MarkdownBlock.Divider, actual)
            }

            "blockquote" -> {
                val bq = actual as MarkdownBlock.Blockquote
                assertEquals("[$caseId] blockquote text", expected["text"]!!.jsonPrimitive.content, bq.text)
            }

            "bulletList" -> {
                val bl = actual as MarkdownBlock.BulletList
                val expectedItems = expected["items"]!!.jsonArray.map { it.jsonPrimitive.content }
                assertEquals("[$caseId] bulletList items", expectedItems, bl.items)
            }

            "orderedList" -> {
                val ol = actual as MarkdownBlock.OrderedList
                val expectedItems = expected["items"]!!.jsonArray.map { it.jsonPrimitive.content }
                assertEquals("[$caseId] orderedList items", expectedItems, ol.items)
            }

            "codeBlock" -> {
                val cb = actual as MarkdownBlock.CodeBlock
                expected["language"]?.let { langEl ->
                    val expectedLang = if (langEl is JsonNull) null else langEl.jsonPrimitive.content
                    assertEquals("[$caseId] codeBlock language", expectedLang, cb.language)
                }
                expected["code"]?.jsonPrimitive?.contentOrNull?.let { expectedCode ->
                    assertEquals("[$caseId] codeBlock code", expectedCode, cb.code)
                }
            }

            "table" -> {
                val tbl = actual as MarkdownBlock.Table
                val expectedHeaders = expected["headers"]!!.jsonArray.map { it.jsonPrimitive.content }
                val expectedRows = expected["rows"]!!.jsonArray.map { rowEl ->
                    rowEl.jsonArray.map { it.jsonPrimitive.content }
                }
                assertEquals("[$caseId] table headers", expectedHeaders, tbl.headers)
                assertEquals("[$caseId] table rows", expectedRows, tbl.rows)
            }

            "mathBlock" -> {
                val mb = actual as MarkdownBlock.MathBlock
                assertEquals("[$caseId] mathBlock latex", expected["latex"]!!.jsonPrimitive.content, mb.latex)
            }

            "audio" -> {
                val audio = actual as MarkdownBlock.Audio
                assertEquals("[$caseId] audio label", expected["label"]!!.jsonPrimitive.content, audio.label)
                assertEquals(
                    "[$caseId] audio assetHash",
                    expected["assetHash"]!!.jsonPrimitive.content,
                    audio.assetHash,
                )
            }

            "image" -> {
                val img = actual as MarkdownBlock.Image
                assertEquals("[$caseId] image alt", expected["alt"]!!.jsonPrimitive.content, img.alt)
                val assetSource = img.source as MarkdownImageSource.Asset
                assertEquals(
                    "[$caseId] image assetHash",
                    expected["assetHash"]!!.jsonPrimitive.content,
                    assetSource.hash,
                )
                assertEquals(
                    "[$caseId] image align",
                    expected["align"]!!.jsonPrimitive.content,
                    assetSource.alignment.fragment,
                )
            }

            "imageOcclusion" -> {
                val occ = (actual as MarkdownBlock.ImageOcclusion).block
                assertEquals("[$caseId] occlusion v", expected["v"]!!.jsonPrimitive.int, occ.v)
                assertEquals("[$caseId] occlusion image", expected["image"]!!.jsonPrimitive.content, occ.image)
                assertEquals(
                    "[$caseId] occlusion mode",
                    expected["mode"]!!.jsonPrimitive.content,
                    occ.mode.wireValue,
                )
                val altEl = expected["alt"]
                val expectedAlt = if (altEl == null || altEl is JsonNull) null else altEl.jsonPrimitive.content
                assertEquals("[$caseId] occlusion alt", expectedAlt, occ.alt)

                val expectedMasks = expected["masks"]!!.jsonArray
                assertEquals("[$caseId] mask count", expectedMasks.size, occ.masks.size)
                for (mIdx in expectedMasks.indices) {
                    val mExp = expectedMasks[mIdx].jsonObject
                    val mAct = occ.masks[mIdx]
                    assertEquals("[$caseId] mask[$mIdx].id", mExp["id"]!!.jsonPrimitive.int, mAct.id)
                    assertEquals("[$caseId] mask[$mIdx].type", mExp["type"]!!.jsonPrimitive.content, mAct.type.wireValue)
                    assertEquals("[$caseId] mask[$mIdx].x", mExp["x"]!!.jsonPrimitive.double, mAct.x, 1e-6)
                    assertEquals("[$caseId] mask[$mIdx].y", mExp["y"]!!.jsonPrimitive.double, mAct.y, 1e-6)
                    assertEquals("[$caseId] mask[$mIdx].w", mExp["w"]!!.jsonPrimitive.double, mAct.w, 1e-6)
                    assertEquals("[$caseId] mask[$mIdx].h", mExp["h"]!!.jsonPrimitive.double, mAct.h, 1e-6)
                    val labelEl = mExp["label"]
                    val expectedLabel = if (labelEl == null || labelEl is JsonNull) null else labelEl.jsonPrimitive.content
                    assertEquals("[$caseId] mask[$mIdx].label", expectedLabel, mAct.label)
                }

                expected["activeMaskIds"]?.jsonArray?.let { arr ->
                    assertEquals(
                        "[$caseId] activeMaskIds",
                        arr.map { it.jsonPrimitive.int },
                        occ.activeMaskIds(clozeIndex),
                    )
                }
                expected["hiddenMaskIdsWhenUnrevealed"]?.jsonArray?.let { arr ->
                    assertEquals(
                        "[$caseId] hiddenMaskIdsWhenUnrevealed",
                        arr.map { it.jsonPrimitive.int },
                        occ.hiddenMaskIds(clozeIndex, isRevealed = false),
                    )
                }
                expected["hiddenMaskIdsWhenRevealed"]?.jsonArray?.let { arr ->
                    assertEquals(
                        "[$caseId] hiddenMaskIdsWhenRevealed",
                        arr.map { it.jsonPrimitive.int },
                        occ.hiddenMaskIds(clozeIndex, isRevealed = true),
                    )
                }
            }

            else -> error("Unhandled block kind '$kind' in case '$caseId'")
        }
    }

    private fun assertInlineSpanMatches(
        caseId: String,
        expected: JsonObject,
        actual: InlineSpan,
    ) {
        val kind = expected["kind"]!!.jsonPrimitive.content
        assertEquals("[$caseId] inlineSpan kind mismatch (actual=$actual)", kind, actual.kind)
        when (kind) {
            "text" -> assertEquals(
                "[$caseId] text span",
                expected["text"]!!.jsonPrimitive.content,
                (actual as InlineSpan.Text).text,
            )

            "bold" -> assertEquals(
                "[$caseId] bold span",
                expected["text"]!!.jsonPrimitive.content,
                (actual as InlineSpan.Bold).plainText(),
            )

            "italic" -> assertEquals(
                "[$caseId] italic span",
                expected["text"]!!.jsonPrimitive.content,
                (actual as InlineSpan.Italic).plainText(),
            )

            "boldItalic" -> assertEquals(
                "[$caseId] boldItalic span",
                expected["text"]!!.jsonPrimitive.content,
                (actual as InlineSpan.BoldItalic).plainText(),
            )

            "strikethrough" -> assertEquals(
                "[$caseId] strikethrough span",
                expected["text"]!!.jsonPrimitive.content,
                (actual as InlineSpan.Strikethrough).plainText(),
            )

            "code" -> assertEquals(
                "[$caseId] code span",
                expected["text"]!!.jsonPrimitive.content,
                (actual as InlineSpan.Code).text,
            )

            "link" -> {
                val link = actual as InlineSpan.Link
                assertEquals("[$caseId] link text", expected["text"]!!.jsonPrimitive.content, link.text)
                assertEquals("[$caseId] link url", expected["url"]!!.jsonPrimitive.content, link.url)
            }

            "inlineMath" -> assertEquals(
                "[$caseId] inlineMath latex",
                expected["latex"]!!.jsonPrimitive.content,
                (actual as InlineSpan.InlineMath).latex,
            )

            "clozeBlank" -> {
                val blank = actual as InlineSpan.ClozeBlank
                assertEquals("[$caseId] clozeBlank index", expected["index"]!!.jsonPrimitive.int, blank.index)
                expected["hint"]?.jsonPrimitive?.contentOrNull?.let { hint ->
                    assertEquals("[$caseId] clozeBlank hint", hint, blank.hint)
                }
                assertEquals(
                    "[$caseId] clozeBlank placeholder",
                    expected["placeholder"]!!.jsonPrimitive.content,
                    blank.placeholder,
                )
            }

            "clozeReveal" -> {
                val reveal = actual as InlineSpan.ClozeReveal
                assertEquals("[$caseId] clozeReveal index", expected["index"]!!.jsonPrimitive.int, reveal.index)
                assertEquals("[$caseId] clozeReveal text", expected["text"]!!.jsonPrimitive.content, reveal.rawText)
                expected["containsInlineMath"]?.jsonPrimitive?.boolean?.let { expectedHasMath ->
                    assertEquals(
                        "[$caseId] clozeReveal containsInlineMath",
                        expectedHasMath,
                        reveal.containsInlineMath,
                    )
                }
            }

            else -> error("Unhandled inlineSpan kind '$kind' in case '$caseId'")
        }
    }
}
