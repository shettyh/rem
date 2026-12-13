package com.shettyh.rem.features.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OcclusionCodecTest {
    private val sampleHash = "a".repeat(64)
    private val sampleAssetRef = "asset:$sampleHash"

    @Test
    fun roundTripsV1JsonWith4DecimalRoundingAndSharedGroupIds() {
        val block = OcclusionBlock(
            v = 1,
            image = sampleAssetRef,
            mode = OcclusionMode.HideAll,
            alt = "TCP Header",
            masks = listOf(
                OcclusionMask(
                    id = 1,
                    type = OcclusionShapeType.Rect,
                    x = 0.123456,
                    y = 0.25,
                    w = 0.3,
                    h = 0.15,
                    label = "Source Port",
                ),
                OcclusionMask(
                    id = 1,
                    type = OcclusionShapeType.Ellipse,
                    x = 0.50004,
                    y = 0.4,
                    w = 0.2,
                    h = 0.1,
                    label = null,
                ),
                OcclusionMask(
                    id = 2,
                    type = OcclusionShapeType.Rect,
                    x = 0.50005,
                    y = -0.0,
                    w = 0.49995,
                    h = 1.0,
                ),
            ),
        )

        val serializedJson = OcclusionCodec.serializeJson(block)
        assertTrue(serializedJson.contains("\"v\":1"))
        assertTrue(serializedJson.contains("\"mode\":\"hide-all\""))
        assertFalse("Schema must NOT contain a group field", serializedJson.contains("\"group\""))

        val fenced = OcclusionCodec.serializeBlock(block)
        val parsed = OcclusionCodec.parseOcclusionBlocks(fenced)
        assertEquals(1, parsed.size)
        val parsedBlock = parsed[0].block
        assertEquals(1, parsedBlock.v)
        assertEquals(OcclusionMode.HideAll, parsedBlock.mode)
        assertEquals("TCP Header", parsedBlock.alt)
        assertEquals(3, parsedBlock.masks.size)
        assertEquals(0.1235, parsedBlock.masks[0].x, 1e-9)
        assertEquals(1, parsedBlock.masks[0].id)
        assertEquals(1, parsedBlock.masks[1].id)
        assertEquals(OcclusionShapeType.Ellipse, parsedBlock.masks[1].type)
        assertTrue(parsedBlock.masks[2].x + parsedBlock.masks[2].w <= 1.0)
        assertEquals(listOf(1, 2), OcclusionCodec.extractOcclusionIndices(fenced))
    }

    @Test
    fun sanitizesInvalidMasksAndRejectsUnsupportedVersionOrBadAssetRef() {
        val raw = """
            {
              "v": 1,
              "image": "$sampleAssetRef",
              "mode": "unknown-mode",
              "masks": [
                {"id": 0, "type": "rect", "x": 0.1, "y": 0.1, "w": 0.2, "h": 0.2},
                {"id": 1, "type": "triangle", "x": -0.2, "y": 0.9, "w": 0.5, "h": 0.5},
                {"id": 2, "type": "rect", "x": 0.1, "y": 0.1, "w": 0.0001, "h": 0.2}
              ]
            }
        """.trimIndent()
        val parsed = OcclusionCodec.parseJson(raw)
        assertNotNull(parsed)
        assertEquals(OcclusionMode.HideAll, parsed!!.mode)
        assertEquals(1, parsed.masks.size)
        assertEquals(1, parsed.masks[0].id)
        assertEquals(OcclusionShapeType.Rect, parsed.masks[0].type)
        assertEquals(0.0, parsed.masks[0].x, 1e-9)
        assertEquals(0.9, parsed.masks[0].y, 1e-9)
        assertEquals(0.5, parsed.masks[0].w, 1e-9)
        assertEquals(0.1, parsed.masks[0].h, 1e-9)

        val badVersion = """{"v":2,"image":"$sampleAssetRef","masks":[{"id":1,"x":0.1,"y":0.1,"w":0.2,"h":0.2}]}"""
        assertNull(OcclusionCodec.parseJson(badVersion))

        val badAsset = """{"v":1,"image":"https://evil.example/a.png","masks":[{"id":1,"x":0.1,"y":0.1,"w":0.2,"h":0.2}]}"""
        assertNull(OcclusionCodec.parseJson(badAsset))
    }

    @Test
    fun sanitizesHeaderUnclosedCodeFencesAndBareCarriageReturns() {
        val block = OcclusionBlock(
            v = 1,
            image = sampleAssetRef,
            mode = OcclusionMode.HideOne,
            masks = listOf(
                OcclusionMask(id = 1, type = OcclusionShapeType.Rect, x = 0.1, y = 0.2, w = 0.3, h = 0.4),
            ),
        )

        val composed = OcclusionCodec.composeDocument(
            header = "# Diagram\n```rust\nlet x = 1;",
            block = block,
            footer = "Footer text",
        )
        val parsed = OcclusionCodec.parseOcclusionBlocks(composed)
        assertEquals(1, parsed.size)
        assertEquals(OcclusionMode.HideOne, parsed[0].block.mode)
        assertEquals("Diagram", parsed[0].block.alt)
        assertTrue(composed.endsWith("Footer text"))

        val bareCrComposed = OcclusionCodec.composeDocument(
            header = "Title\r```",
            block = block,
            footer = "",
        )
        assertEquals(1, OcclusionCodec.parseOcclusionBlocks(bareCrComposed).size)

        val fenceOnlyHeader = OcclusionCodec.composeDocument(
            header = "```kotlin\nval x = 1;",
            block = block,
            footer = "",
        )
        val fenceDoc = OcclusionCodec.extractDocument(fenceOnlyHeader)
        assertNotNull(fenceDoc)
        assertNull(fenceDoc!!.block.alt)
    }

    @Test
    fun editorSnapshotSupportsDrawMoveResizeGroupLinkingAndUndoRedo() {
        var state = OcclusionEditorSnapshot(imageRef = sampleAssetRef)
        assertEquals(OcclusionMode.HideAll, state.mode)

        // Draw rect (id 1) and ellipse (id 2)
        state = state.addMaskFromPoints(OcclusionShapeType.Rect, 0.1, 0.1, 0.4, 0.3)
        state = state.addMaskFromPoints(OcclusionShapeType.Ellipse, 0.5, 0.5, 0.8, 0.7)
        assertEquals(2, state.masks.size)
        assertEquals(listOf(1, 2), state.distinctGroupIds)

        // Link ellipse (index 1) to shared group id 1
        state = state.setMaskGroupId(1, 1)
        assertEquals(listOf(1), state.distinctGroupIds)

        // Move rect within 0..1 bounds
        state = state.moveMask(0, dx = 0.2, dy = 0.1)
        assertEquals(0.3, state.masks[0].x, 1e-4)
        assertEquals(0.2, state.masks[0].y, 1e-4)

        // Resize rect clamped to bounds
        state = state.resizeMask(0, newX = 0.3, newY = 0.2, newW = 0.9, newH = 0.3)
        assertTrue(state.masks[0].x + state.masks[0].w <= 1.0)
        assertEquals(0.7, state.masks[0].w, 1e-4)

        // Toggle hide-all -> hide-one
        state = state.toggleMode()
        assertEquals(OcclusionMode.HideOne, state.mode)

        // Undo & redo
        assertTrue(state.canUndo)
        val undone = state.undo()
        assertEquals(0.3, undone.masks[0].w, 1e-4)
        assertTrue(undone.canRedo)
        val redone = undone.redo()
        assertEquals(0.7, redone.masks[0].w, 1e-4)

        // Compose final markdown and verify round-trip
        val markdown = state.withHeader("## Anatomy\n```").toComposedMarkdown()
        val extracted = OcclusionCodec.extractDocument(markdown)
        assertNotNull(extracted)
        assertEquals(OcclusionMode.HideOne, extracted!!.block.mode)
        assertEquals(2, extracted.block.masks.size)
        assertEquals(listOf(1), OcclusionCodec.extractOcclusionIndices(markdown))
    }
}
