package com.shettyh.rem.share

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Process
import android.provider.OpenableColumns
import androidx.core.content.IntentCompat
import com.shettyh.rem.media.AndroidFdInspector
import com.shettyh.rem.media.ExternalUriSecurity
import com.shettyh.rem.media.ExternalUriValidationResult
import com.shettyh.rem.media.FdInspector
import com.shettyh.rem.media.ImageDownscaler
import com.shettyh.rem.media.ProcessedImage
import java.net.URI

enum class ShareImagePlacement {
    Front,
    Back,
}

data class ExtractedShareImage(
    val sourceUri: Uri,
    val processed: ProcessedImage,
    val altText: String? = null,
)

data class ExtractedSharePayload(
    val frontText: String = "",
    val backText: String = "",
    val sourceUrl: String? = null,
    val sourceTitle: String? = null,
    val images: List<ExtractedShareImage> = emptyList(),
    val warnings: List<String> = emptyList(),
    val rejectedCount: Int = 0,
) {
    val hasContent: Boolean
        get() = frontText.isNotBlank() || backText.isNotBlank() || !sourceUrl.isNullOrBlank() || images.isNotEmpty()
}

/**
 * Extracts text, URLs, and images from Android `ACTION_SEND` (plain text or single image) and
 * `ACTION_SEND_MULTIPLE` (up to 4 images) intents.
 *
 * Enforces [ExternalUriSecurity.validateExternalUri] + [ExternalUriSecurity.readValidatedBytes]
 * and [ImageDownscaler.downscaleAndCompress] (`<= 1600px`, `<= 10 MiB`) in memory without
 * writing anything to SQLite until the user confirms Save.
 */
class ShareIntentExtractor(
    private val fdInspector: FdInspector = AndroidFdInspector,
    private val myUidProvider: () -> Int = { Process.myUid() },
    private val maxImages: Int = MAX_SHARED_IMAGES,
    private val maxImageDimensionPx: Int = ImageDownscaler.MAX_IMAGE_DIMENSION_PX,
    private val maxMediaBytes: Int = ImageDownscaler.MAX_MEDIA_BYTES,
) {

    fun extract(context: Context, intent: Intent?): ExtractedSharePayload {
        if (intent == null) {
            return ExtractedSharePayload(warnings = listOf("Nothing to capture."))
        }
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) {
            return ExtractedSharePayload(
                warnings = listOf("Unsupported share action: ${action ?: "unknown"}"),
            )
        }

        val warnings = mutableListOf<String>()
        val textResult = extractTextAndUrl(intent)
        val rawUris = collectImageUris(intent)

        val limitedUris = if (rawUris.size > maxImages) {
            warnings.add("Only the first $maxImages images can be attached at once.")
            rawUris.take(maxImages)
        } else {
            rawUris
        }

        val processedImages = mutableListOf<ExtractedShareImage>()
        var rejectedCount = 0
        val myUid = myUidProvider()

        for (uri in limitedUris) {
            when (val result = loadAndProcessImage(context, uri, intent.type, myUid)) {
                is ImageLoadOutcome.Success -> processedImages.add(result.image)
                is ImageLoadOutcome.Failure -> {
                    rejectedCount++
                    warnings.add(result.reason)
                }
            }
        }

        return ExtractedSharePayload(
            frontText = textResult.frontText,
            backText = textResult.backText,
            sourceUrl = textResult.sourceUrl,
            sourceTitle = textResult.sourceTitle,
            images = processedImages,
            warnings = warnings.distinct(),
            rejectedCount = rejectedCount,
        )
    }

    private data class TextExtraction(
        val frontText: String = "",
        val backText: String = "",
        val sourceUrl: String? = null,
        val sourceTitle: String? = null,
    )

    private fun extractTextAndUrl(intent: Intent): TextExtraction {
        val rawText = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim().orEmpty()
        val rawSubject = intent.getStringExtra(Intent.EXTRA_SUBJECT)?.trim().orEmpty()

        if (rawText.isEmpty() && rawSubject.isEmpty()) {
            return TextExtraction()
        }

        if (isStandaloneHttpUrl(rawText)) {
            val title = rawSubject.ifEmpty { null }
            return TextExtraction(
                frontText = title ?: rawText,
                backText = "",
                sourceUrl = rawText,
                sourceTitle = title,
            )
        }

        // Check if shared text contains a trailing URL (common from Chrome/browser share sheets).
        val trailingUrl = extractTrailingHttpUrl(rawText)
        if (trailingUrl != null) {
            val withoutUrl = rawText.removeSuffix(trailingUrl).trim().trimEnd('-', '—', '|', ':').trim()
            val front = when {
                withoutUrl.isNotEmpty() -> withoutUrl
                rawSubject.isNotEmpty() -> rawSubject
                else -> trailingUrl
            }
            return TextExtraction(
                frontText = front,
                backText = "",
                sourceUrl = trailingUrl,
                sourceTitle = rawSubject.ifEmpty { null },
            )
        }

        return when {
            rawText.isNotEmpty() && rawSubject.isNotEmpty() && rawText != rawSubject -> TextExtraction(
                frontText = rawText,
                backText = rawSubject,
                sourceTitle = rawSubject,
            )
            rawText.isNotEmpty() -> TextExtraction(frontText = rawText)
            else -> TextExtraction(frontText = rawSubject, sourceTitle = rawSubject)
        }
    }

    private fun collectImageUris(intent: Intent): List<Uri> {
        val uris = LinkedHashSet<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val streamUri = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
                if (streamUri != null) {
                    uris.add(streamUri)
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val streamList = IntentCompat.getParcelableArrayListExtra(
                    intent,
                    Intent.EXTRA_STREAM,
                    Uri::class.java,
                )
                streamList?.filterNotNull()?.forEach { uris.add(it) }
            }
        }

        // Fallback to ClipData when EXTRA_STREAM is omitted on image shares.
        if (uris.isEmpty() && intent.type?.startsWith("image/", ignoreCase = true) == true) {
            val clipData = intent.clipData
            if (clipData != null) {
                for (i in 0 until clipData.itemCount) {
                    clipData.getItemAt(i).uri?.let { uris.add(it) }
                }
            }
        }
        return uris.toList()
    }

    private sealed class ImageLoadOutcome {
        data class Success(val image: ExtractedShareImage) : ImageLoadOutcome()
        data class Failure(val reason: String) : ImageLoadOutcome()
    }

    private fun loadAndProcessImage(
        context: Context,
        uri: Uri,
        intentMimeType: String?,
        myUid: Int,
    ): ImageLoadOutcome {
        // Explicit sandbox exfiltration guard (checks scheme, private roots, Os.fstat UID, /proc/self/fd).
        val validation = ExternalUriSecurity.validateExternalUri(
            context = context,
            uri = uri,
            myUid = myUid,
            inspector = fdInspector,
        )
        if (validation is ExternalUriValidationResult.Rejected) {
            return ImageLoadOutcome.Failure(validation.reason)
        }

        val resolvedMime = resolveImageMimeType(context, uri, intentMimeType)
        if (!resolvedMime.startsWith("image/", ignoreCase = true)) {
            return ImageLoadOutcome.Failure("Unsupported attachment type: $resolvedMime")
        }

        val rawReadLimitBytes = if (resolvedMime == "image/gif") {
            maxMediaBytes.toLong()
        } else {
            maxOf(maxMediaBytes.toLong(), MAX_RAW_IMAGE_INPUT_BYTES)
        }
        val rawBytes = try {
            ExternalUriSecurity.readValidatedBytes(
                context = context,
                uri = uri,
                maxBytes = rawReadLimitBytes,
                myUid = myUid,
                inspector = fdInspector,
            )
        } catch (e: SecurityException) {
            return ImageLoadOutcome.Failure(e.message ?: "Blocked unsafe external URI")
        } catch (e: IllegalArgumentException) {
            return ImageLoadOutcome.Failure(e.message ?: "Image exceeds maximum allowed size")
        } catch (e: Exception) {
            return ImageLoadOutcome.Failure("Unable to read shared image: ${e.message ?: "I/O error"}")
        }

        val processed = try {
            ImageDownscaler.downscaleAndCompress(
                bytes = rawBytes,
                mimeType = resolvedMime,
                maxDimensionPx = maxImageDimensionPx,
                maxBytes = maxMediaBytes,
            )
        } catch (e: Exception) {
            return ImageLoadOutcome.Failure(e.message ?: "Could not process shared image")
        }

        val altText = queryDisplayName(context, uri)
            ?.substringBeforeLast('.')
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

        return ImageLoadOutcome.Success(
            ExtractedShareImage(
                sourceUri = uri,
                processed = processed,
                altText = altText,
            ),
        )
    }

    private fun resolveImageMimeType(
        context: Context,
        uri: Uri,
        intentMimeType: String?,
    ): String {
        val resolverType = runCatching { context.contentResolver.getType(uri) }
            .getOrNull()
            ?.lowercase()
            ?.substringBefore(';')
            ?.trim()
        if (!resolverType.isNullOrBlank() && resolverType != "*/*" && resolverType != "image/*") {
            return resolverType
        }

        val normalizedIntent = intentMimeType
            ?.lowercase()
            ?.substringBefore(';')
            ?.trim()
        if (!normalizedIntent.isNullOrBlank() && normalizedIntent != "*/*" && normalizedIntent != "image/*") {
            return normalizedIntent
        }

        val name = (queryDisplayName(context, uri) ?: uri.lastPathSegment).orEmpty().lowercase()
        return when {
            name.endsWith(".png") -> "image/png"
            name.endsWith(".gif") -> "image/gif"
            name.endsWith(".webp") -> "image/webp"
            else -> "image/jpeg"
        }
    }

    private fun queryDisplayName(context: Context, uri: Uri): String? {
        if (!uri.scheme.equals("content", ignoreCase = true)) {
            return uri.lastPathSegment
        }
        return runCatching {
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
        }.getOrNull()
    }

    companion object {
        const val MAX_SHARED_IMAGES = 4
        const val DEFAULT_INBOX_DECK_NAME = "Inbox"
        /** Safety bound on raw pre-downscale image streams to prevent OOM while allowing large camera photos to downscale under 10 MiB. */
        const val MAX_RAW_IMAGE_INPUT_BYTES: Long = 50L * 1024L * 1024L

        private val HTTP_URL_REGEX = Regex("""https?://\S+""", RegexOption.IGNORE_CASE)

        fun isStandaloneHttpUrl(value: String): Boolean {
            val trimmed = value.trim()
            if (trimmed.isEmpty() || trimmed.any { it.isWhitespace() }) return false
            val parsed = runCatching { URI(trimmed) }.getOrNull() ?: return false
            val scheme = parsed.scheme?.lowercase()
            return (scheme == "http" || scheme == "https") && !parsed.host.isNullOrBlank()
        }

        fun extractTrailingHttpUrl(value: String): String? {
            val trimmed = value.trim()
            val match = HTTP_URL_REGEX.findAll(trimmed).lastOrNull() ?: return null
            if (match.range.last != trimmed.lastIndex) return null
            val candidate = match.value.trimEnd('.', ',', ')', ']')
            return candidate.takeIf { isStandaloneHttpUrl(it) }
        }

        fun formatUrlHost(url: String): String =
            runCatching { URI(url).host?.removePrefix("www.") }.getOrNull()
                ?.takeIf { it.isNotBlank() }
                ?: url
    }
}
