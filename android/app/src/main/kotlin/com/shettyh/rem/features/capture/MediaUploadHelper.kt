package com.shettyh.rem.features.capture

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import com.shettyh.rem.media.ImageDownscaler
import com.shettyh.rem.media.ProcessedImage
import java.io.ByteArrayOutputStream
import java.io.IOException

data class ProcessedAudio(
    val bytes: ByteArray,
    val mimeType: String,
    val displayLabel: String,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is ProcessedAudio) return false
        return bytes.contentEquals(other.bytes) &&
            mimeType == other.mimeType &&
            displayLabel == other.displayLabel
    }

    override fun hashCode(): Int {
        var result = bytes.contentHashCode()
        result = 31 * result + mimeType.hashCode()
        result = 31 * result + displayLabel.hashCode()
        return result
    }
}

/**
 * Enforces `ImageDownscaler` (`<= 1600px`, JPEG/WebP/PNG/GIF) and `<= 10 MiB` media limits
 * before calling `RemEngine.putAsset`.
 */
object MediaUploadHelper {
    const val MAX_MEDIA_BYTES: Long = ImageDownscaler.MAX_MEDIA_BYTES.toLong()
    const val MAX_IMAGE_DIMENSION_PX: Int = ImageDownscaler.MAX_IMAGE_DIMENSION_PX
    private const val MAX_RAW_IMAGE_READ_BYTES: Long = 50L * 1024L * 1024L
    private const val STREAM_BUFFER_SIZE = 64 * 1024

    fun processImageBytes(
        bytes: ByteArray,
        mimeType: String,
        maxDimensionPx: Int = MAX_IMAGE_DIMENSION_PX,
        maxBytes: Int = ImageDownscaler.MAX_MEDIA_BYTES,
    ): ProcessedImage {
        return ImageDownscaler.downscaleAndCompress(
            bytes = bytes,
            mimeType = mimeType,
            maxDimensionPx = maxDimensionPx,
            maxBytes = maxBytes,
        )
    }

    fun processAudioBytes(
        bytes: ByteArray,
        mimeType: String?,
        fileName: String?,
        maxBytes: Long = MAX_MEDIA_BYTES,
    ): ProcessedAudio {
        require(bytes.isNotEmpty()) { "Audio file is empty" }
        ImageDownscaler.validateMediaSize(bytes.size.toLong(), maxBytes)
        val resolvedMime = resolveAudioMime(mimeType, fileName)
        val label = sanitizeAudioLabel(fileName)
        return ProcessedAudio(
            bytes = bytes,
            mimeType = resolvedMime,
            displayLabel = label,
        )
    }

    fun readPickedImageFromUri(context: Context, uri: Uri): ProcessedImage {
        val resolver = context.contentResolver
        val mime = resolver.getType(uri)?.takeIf { it.isNotBlank() } ?: "image/jpeg"
        val rawBytes = readUriBytesBounded(
            context = context,
            uri = uri,
            maxBytes = if (mime.equals("image/gif", ignoreCase = true)) MAX_MEDIA_BYTES else MAX_RAW_IMAGE_READ_BYTES,
        )
        return processImageBytes(rawBytes, mime)
    }

    fun readPickedAudioFromUri(context: Context, uri: Uri): ProcessedAudio {
        val resolver = context.contentResolver
        val mime = resolver.getType(uri)
        val displayName = queryDisplayName(context, uri)
        val declaredSize = queryDeclaredSize(context, uri)
        if (declaredSize != null && declaredSize > MAX_MEDIA_BYTES) {
            ImageDownscaler.validateMediaSize(declaredSize, MAX_MEDIA_BYTES)
        }
        val rawBytes = readUriBytesBounded(
            context = context,
            uri = uri,
            maxBytes = MAX_MEDIA_BYTES,
        )
        return processAudioBytes(
            bytes = rawBytes,
            mimeType = mime,
            fileName = displayName,
        )
    }

    fun resolveAudioMime(mimeType: String?, fileName: String?): String {
        val cleanMime = mimeType?.lowercase()?.substringBefore(';')?.trim()
        if (!cleanMime.isNullOrEmpty() && cleanMime.startsWith("audio/")) {
            return cleanMime
        }
        val ext = fileName?.substringAfterLast('.', "")?.lowercase().orEmpty()
        return when (ext) {
            "mp3" -> "audio/mpeg"
            "m4a" -> "audio/mp4"
            "aac" -> "audio/aac"
            "ogg", "oga", "opus" -> "audio/ogg"
            "wav" -> "audio/wav"
            "flac" -> "audio/flac"
            "webm" -> "audio/webm"
            else -> "audio/mpeg"
        }
    }

    fun sanitizeAudioLabel(fileName: String?): String {
        val cleaned = fileName
            .orEmpty()
            .replace("[", "")
            .replace("]", "")
            .replace("(", "")
            .replace(")", "")
            .trim()
        return cleaned.ifEmpty { "Audio" }
    }

    private fun readUriBytesBounded(context: Context, uri: Uri, maxBytes: Long): ByteArray {
        val input = context.contentResolver.openInputStream(uri)
            ?: throw IOException("Unable to open selected file")
        return input.use { stream ->
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(STREAM_BUFFER_SIZE)
            var total = 0L
            while (true) {
                val read = stream.read(buffer)
                if (read <= 0) break
                total += read
                if (total > maxBytes) {
                    ImageDownscaler.validateMediaSize(total, maxBytes)
                }
                out.write(buffer, 0, read)
            }
            out.toByteArray()
        }
    }

    private fun queryDisplayName(context: Context, uri: Uri): String? = runCatching {
        context.contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val col = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (col >= 0) cursor.getString(col) else null
            } else {
                null
            }
        }
    }.getOrNull() ?: uri.lastPathSegment

    private fun queryDeclaredSize(context: Context, uri: Uri): Long? = runCatching {
        context.contentResolver.query(
            uri,
            arrayOf(OpenableColumns.SIZE),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val col = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (col >= 0 && !cursor.isNull(col)) cursor.getLong(col) else null
            } else {
                null
            }
        }
    }.getOrNull()
}
