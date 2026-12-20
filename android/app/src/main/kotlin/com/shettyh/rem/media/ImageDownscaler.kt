package com.shettyh.rem.media

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import androidx.exifinterface.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

data class ProcessedImage(
    val bytes: ByteArray,
    val mimeType: String,
    val width: Int,
    val height: Int,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is ProcessedImage) return false
        return bytes.contentEquals(other.bytes) &&
            mimeType == other.mimeType &&
            width == other.width &&
            height == other.height
    }

    override fun hashCode(): Int {
        var result = bytes.contentHashCode()
        result = 31 * result + mimeType.hashCode()
        result = 31 * result + width
        result = 31 * result + height
        return result
    }
}

/**
 * Downscales picked/shared images to `<= 1600px` on the longest side and caps images & audio
 * at `<= 10 MiB` (matching `sync-server`'s `DEFAULT_MAX_ASSET_BYTES = 10 MiB`).
 */
object ImageDownscaler {
    const val MAX_IMAGE_DIMENSION_PX = 1600
    const val MAX_MEDIA_BYTES = 10 * 1024 * 1024 // 10 MiB
    private val JPEG_QUALITY_STEPS = intArrayOf(88, 78, 68, 55, 42)

    fun validateMediaSize(byteCount: Long, maxBytes: Long = MAX_MEDIA_BYTES.toLong()) {
        require(byteCount >= 0L) { "Invalid negative media size" }
        if (byteCount > maxBytes) {
            throw IllegalArgumentException(
                "Media file is too large (${byteCount / (1024 * 1024)} MB). Maximum allowed size is ${maxBytes / (1024 * 1024)} MB.",
            )
        }
    }

    fun computeTargetDimensions(
        width: Int,
        height: Int,
        maxDimensionPx: Int = MAX_IMAGE_DIMENSION_PX,
    ): Pair<Int, Int> {
        require(width > 0 && height > 0) { "Image dimensions must be positive ($width x $height)" }
        require(maxDimensionPx > 0) { "maxDimensionPx must be positive" }
        val longest = max(width, height)
        if (longest <= maxDimensionPx) return width to height
        val scale = maxDimensionPx.toDouble() / longest.toDouble()
        val targetW = (width * scale).roundToInt().coerceAtLeast(1)
        val targetH = (height * scale).roundToInt().coerceAtLeast(1)
        return targetW to targetH
    }

    fun computeInSampleSize(
        width: Int,
        height: Int,
        maxDimensionPx: Int = MAX_IMAGE_DIMENSION_PX,
    ): Int {
        var sampleSize = 1
        val longest = max(width, height)
        while ((longest / (sampleSize * 2)) >= maxDimensionPx) {
            sampleSize *= 2
        }
        return sampleSize
    }

    fun downscaleAndCompress(
        bytes: ByteArray,
        mimeType: String,
        maxDimensionPx: Int = MAX_IMAGE_DIMENSION_PX,
        maxBytes: Int = MAX_MEDIA_BYTES,
    ): ProcessedImage {
        require(bytes.isNotEmpty()) { "Image data is empty" }

        val normalizedMime = mimeType.lowercase().substringBefore(';').trim()
        // Preserve animated GIFs verbatim if within the 10 MiB ceiling.
        if (normalizedMime == "image/gif") {
            validateMediaSize(bytes.size.toLong(), maxBytes.toLong())
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds) }
            return ProcessedImage(
                bytes = bytes,
                mimeType = "image/gif",
                width = bounds.outWidth.coerceAtLeast(0),
                height = bounds.outHeight.coerceAtLeast(0),
            )
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("Unsupported or unreadable image format")
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = computeInSampleSize(bounds.outWidth, bounds.outHeight, maxDimensionPx)
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOpts)
            ?: throw IllegalArgumentException("Unable to decode image bitmap")

        try {
            val oriented = applyExifOrientation(bitmap, bytes)
            if (oriented !== bitmap) {
                bitmap.recycle()
                bitmap = oriented
            }

            val (targetW, targetH) = computeTargetDimensions(bitmap.width, bitmap.height, maxDimensionPx)
            if (targetW != bitmap.width || targetH != bitmap.height) {
                val scaled = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
                if (scaled !== bitmap) {
                    bitmap.recycle()
                    bitmap = scaled
                }
            }

            // Preserve PNG when original is PNG (e.g., diagrams/transparency) and fits within cap.
            if (normalizedMime == "image/png") {
                val pngOut = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, pngOut)
                val pngBytes = pngOut.toByteArray()
                if (pngBytes.size <= maxBytes) {
                    return ProcessedImage(
                        bytes = pngBytes,
                        mimeType = "image/png",
                        width = bitmap.width,
                        height = bitmap.height,
                    )
                }
            }

            for (quality in JPEG_QUALITY_STEPS) {
                val out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
                val encoded = out.toByteArray()
                if (encoded.size <= maxBytes) {
                    return ProcessedImage(
                        bytes = encoded,
                        mimeType = "image/jpeg",
                        width = bitmap.width,
                        height = bitmap.height,
                    )
                }
            }

            throw IllegalArgumentException(
                "Compressed image still exceeds maximum allowed size of ${maxBytes / (1024 * 1024)} MB",
            )
        } finally {
            if (!bitmap.isRecycled) {
                bitmap.recycle()
            }
        }
    }

    private fun applyExifOrientation(bitmap: Bitmap, rawBytes: ByteArray): Bitmap {
        val orientation = runCatching {
            ExifInterface(ByteArrayInputStream(rawBytes))
                .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)

        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
            }
            else -> return bitmap
        }

        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }
}
