package com.shettyh.rem.media

import android.graphics.Bitmap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.ByteArrayOutputStream

@RunWith(RobolectricTestRunner::class)
class ImageDownscalerTest {

    @Test
    fun computeTargetDimensionsPreservesAspectRatioWithin1600px() {
        assertEquals(800 to 600, ImageDownscaler.computeTargetDimensions(800, 600))
        assertEquals(1600 to 1200, ImageDownscaler.computeTargetDimensions(1600, 1200))
        assertEquals(1600 to 1200, ImageDownscaler.computeTargetDimensions(3200, 2400))
        assertEquals(900 to 1600, ImageDownscaler.computeTargetDimensions(1800, 3200))
        assertEquals(1600 to 400, ImageDownscaler.computeTargetDimensions(4000, 1000))
    }

    @Test
    fun computeInSampleSizeUsesPowersOfTwo() {
        assertEquals(1, ImageDownscaler.computeInSampleSize(1200, 800))
        assertEquals(1, ImageDownscaler.computeInSampleSize(2000, 1500))
        assertEquals(2, ImageDownscaler.computeInSampleSize(3200, 2400))
        assertEquals(4, ImageDownscaler.computeInSampleSize(6400, 4800))
    }

    @Test
    fun validateMediaSizeEnforcesTenMegabyteLimit() {
        ImageDownscaler.validateMediaSize(0L)
        ImageDownscaler.validateMediaSize(ImageDownscaler.MAX_MEDIA_BYTES.toLong())

        assertThrows(IllegalArgumentException::class.java) {
            ImageDownscaler.validateMediaSize(ImageDownscaler.MAX_MEDIA_BYTES.toLong() + 1L)
        }
        assertThrows(IllegalArgumentException::class.java) {
            ImageDownscaler.validateMediaSize(-1L)
        }
    }

    @Test
    fun animatedGifPreservedWhenUnderTenMegabytesAndRejectedWhenOver() {
        // Valid minimal 1x1 GIF89a
        val smallGif = byteArrayOf(
            0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80.toByte(),
            0x00, 0x00, 0x00, 0x00, 0x00, 0xFF.toByte(), 0xFF.toByte(), 0xFF.toByte(),
            0x21, 0xF9.toByte(), 0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x2C, 0x00, 0x00,
            0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3B,
        )
        val processed = ImageDownscaler.downscaleAndCompress(smallGif, "image/gif")
        assertEquals("image/gif", processed.mimeType)
        assertEquals(smallGif.size, processed.bytes.size)
        assertEquals(1, processed.width)
        assertEquals(1, processed.height)

        val oversizedGif = ByteArray(ImageDownscaler.MAX_MEDIA_BYTES + 1)
        assertThrows(IllegalArgumentException::class.java) {
            ImageDownscaler.downscaleAndCompress(oversizedGif, "image/gif")
        }
    }

    @Test
    fun downscalesOversizedBitmapWithin1600pxAndTenMegabytes() {
        val largeBitmap = Bitmap.createBitmap(2400, 1200, Bitmap.Config.ARGB_8888)
        val rawPng = ByteArrayOutputStream().use { out ->
            largeBitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            out.toByteArray()
        }
        largeBitmap.recycle()

        val processed = ImageDownscaler.downscaleAndCompress(rawPng, "image/png")
        assertTrue("Width must be <= 1600 (was ${processed.width})", processed.width <= 1600)
        assertTrue("Height must be <= 1600 (was ${processed.height})", processed.height <= 1600)
        assertEquals(1600, processed.width)
        assertEquals(800, processed.height)
        assertTrue(processed.bytes.size <= ImageDownscaler.MAX_MEDIA_BYTES)
    }
}
