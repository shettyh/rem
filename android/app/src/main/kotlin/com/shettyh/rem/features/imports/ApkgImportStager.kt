package com.shettyh.rem.features.imports

import android.content.Context
import android.net.Uri
import android.os.Process
import android.provider.OpenableColumns
import com.shettyh.rem.media.AndroidFdInspector
import com.shettyh.rem.media.ExternalUriSecurity
import com.shettyh.rem.media.ExternalUriValidationResult
import com.shettyh.rem.media.FdInspector
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.UUID

data class StagedApkgFile(
    val file: File,
    val displayName: String?,
    val byteCount: Long,
)

data class ResolvedUriMetadata(
    val displayName: String?,
    val sizeBytes: Long?,
)

sealed class ImportValidationException(
    override val message: String,
    cause: Throwable? = null,
) : Exception(message, cause) {
    class UnsafeUri(message: String, cause: Throwable? = null) :
        ImportValidationException(message, cause)

    class UnsupportedFormat(message: String) :
        ImportValidationException(message)

    class FileTooLarge(message: String) :
        ImportValidationException(message)

    class ReadFailed(message: String, cause: Throwable? = null) :
        ImportValidationException(message, cause)
}

/**
 * Streams SAF `content://` and external `file://` URIs into `cacheDir/imports/` on [ioDispatcher]
 * without buffering full archives in heap, enforcing [ExternalUriSecurity], `DISPLAY_NAME`
 * checks, size caps, and ZIP magic-byte validation.
 */
class ApkgImportStager(
    context: Context,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val myUidProvider: () -> Int = { Process.myUid() },
    private val fdInspector: FdInspector = AndroidFdInspector,
    private val maxApkgBytes: Long = DEFAULT_MAX_APKG_BYTES,
    private val maxBackupJsonBytes: Long = DEFAULT_MAX_BACKUP_JSON_BYTES,
) {
    private val appContext = context.applicationContext ?: context

    fun importsCacheDir(): File = File(appContext.cacheDir, IMPORTS_CACHE_SUBDIR)

    fun queryUriMetadata(uri: Uri): ResolvedUriMetadata {
        var displayName: String? = null
        var sizeBytes: Long? = null
        if (uri.scheme.equals("content", ignoreCase = true)) {
            runCatching {
                appContext.contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                            displayName = cursor.getString(nameIdx)?.trim()?.takeIf { it.isNotEmpty() }
                        }
                        val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                            sizeBytes = cursor.getLong(sizeIdx).takeIf { it >= 0L }
                        }
                    }
                }
            }
        }
        if (displayName == null) {
            displayName = uri.lastPathSegment
                ?.substringAfterLast('/')
                ?.substringAfterLast(':')
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
        }
        if (sizeBytes == null && uri.scheme.equals("file", ignoreCase = true)) {
            val path = uri.path
            if (!path.isNullOrBlank()) {
                val f = File(path)
                if (f.isFile) sizeBytes = f.length()
            }
        }
        return ResolvedUriMetadata(displayName = displayName, sizeBytes = sizeBytes)
    }

    /**
     * Streams a validated `.apkg`/`.colpkg` URI into `cacheDir/imports/` in 64 KB chunks.
     * Any validation or IO failure cleans up the partial temp file before throwing.
     */
    suspend fun stageApkgUri(
        uri: Uri,
        displayNameHint: String? = null,
    ): StagedApkgFile = withContext(ioDispatcher) {
        val myUid = myUidProvider()
        val schemeCheck = ExternalUriSecurity.validateScheme(uri)
        if (schemeCheck is ExternalUriValidationResult.Rejected) {
            throw ImportValidationException.UnsafeUri(schemeCheck.reason)
        }

        val uriCheck = ExternalUriSecurity.validateExternalUri(
            context = appContext,
            uri = uri,
            myUid = myUid,
            inspector = fdInspector,
        )
        if (uriCheck is ExternalUriValidationResult.Rejected) {
            throw ImportValidationException.UnsafeUri(uriCheck.reason)
        }

        val metadata = queryUriMetadata(uri)
        val resolvedName = displayNameHint?.trim()?.takeIf { it.isNotEmpty() }
            ?: metadata.displayName

        if (!isAllowedApkgDisplayName(resolvedName)) {
            throw ImportValidationException.UnsupportedFormat(
                "Expected an Anki .apkg or .colpkg archive (got '$resolvedName').",
            )
        }

        val reportedSize = metadata.sizeBytes
        if (reportedSize != null && reportedSize > maxApkgBytes) {
            throw ImportValidationException.FileTooLarge(
                "Anki archive exceeds the ${maxApkgBytes / (1024 * 1024)} MB import limit.",
            )
        }

        val ext = if (resolvedName?.lowercase(Locale.ROOT)?.endsWith(".colpkg") == true) {
            "colpkg"
        } else {
            "apkg"
        }
        val cacheDir = importsCacheDir().apply { mkdirs() }
        val tempFile = File(cacheDir, "rem-import-${UUID.randomUUID()}.$ext")

        try {
            val copiedBytes = ExternalUriSecurity.copyValidatedUriToFile(
                context = appContext,
                uri = uri,
                destination = tempFile,
                maxBytes = maxApkgBytes,
                myUid = myUid,
                inspector = fdInspector,
            )

            if (copiedBytes < 4L || !hasValidZipMagicBytes(tempFile)) {
                throw ImportValidationException.UnsupportedFormat(
                    "Selected file is not a valid .apkg or .colpkg ZIP archive.",
                )
            }

            StagedApkgFile(
                file = tempFile,
                displayName = resolvedName,
                byteCount = copiedBytes,
            )
        } catch (e: ImportValidationException) {
            cleanupTempFile(tempFile)
            throw e
        } catch (e: SecurityException) {
            cleanupTempFile(tempFile)
            throw ImportValidationException.UnsafeUri(e.message ?: "Rejected unsafe URI", e)
        } catch (e: IllegalArgumentException) {
            cleanupTempFile(tempFile)
            throw ImportValidationException.FileTooLarge(
                e.message ?: "Anki archive exceeds the size limit.",
            )
        } catch (e: IOException) {
            cleanupTempFile(tempFile)
            throw ImportValidationException.ReadFailed(
                e.message ?: "Unable to read the selected Anki file.",
                e,
            )
        } catch (e: Exception) {
            cleanupTempFile(tempFile)
            throw e
        }
    }

    /**
     * Validates and reads a JSON backup URI on [ioDispatcher] with sandbox protection and size cap.
     */
    suspend fun readBackupJsonUri(uri: Uri): Pair<String, String?> = withContext(ioDispatcher) {
        val myUid = myUidProvider()
        val schemeCheck = ExternalUriSecurity.validateScheme(uri)
        if (schemeCheck is ExternalUriValidationResult.Rejected) {
            throw ImportValidationException.UnsafeUri(schemeCheck.reason)
        }

        val uriCheck = ExternalUriSecurity.validateExternalUri(
            context = appContext,
            uri = uri,
            myUid = myUid,
            inspector = fdInspector,
        )
        if (uriCheck is ExternalUriValidationResult.Rejected) {
            throw ImportValidationException.UnsafeUri(uriCheck.reason)
        }

        val metadata = queryUriMetadata(uri)
        val reportedSize = metadata.sizeBytes
        if (reportedSize != null && reportedSize > maxBackupJsonBytes) {
            throw ImportValidationException.FileTooLarge(
                "Backup file exceeds the ${maxBackupJsonBytes / (1024 * 1024)} MB limit.",
            )
        }

        try {
            val bytes = ExternalUriSecurity.readValidatedBytes(
                context = appContext,
                uri = uri,
                maxBytes = maxBackupJsonBytes,
                myUid = myUid,
                inspector = fdInspector,
            )
            val decoded = String(bytes, StandardCharsets.UTF_8).removePrefix("\uFEFF")
            decoded to metadata.displayName
        } catch (e: SecurityException) {
            throw ImportValidationException.UnsafeUri(e.message ?: "Rejected unsafe URI", e)
        } catch (e: IllegalArgumentException) {
            throw ImportValidationException.FileTooLarge(
                e.message ?: "Backup file exceeds the size limit.",
            )
        } catch (e: IOException) {
            throw ImportValidationException.ReadFailed(
                e.message ?: "Unable to read the selected backup file.",
                e,
            )
        }
    }

    /**
     * Writes UTF-8 JSON backup contents to a SAF `CreateDocument` URI on [ioDispatcher].
     */
    suspend fun writeBackupJsonUri(uri: Uri, json: String): Int = withContext(ioDispatcher) {
        val schemeCheck = ExternalUriSecurity.validateScheme(uri)
        if (schemeCheck is ExternalUriValidationResult.Rejected) {
            throw ImportValidationException.UnsafeUri(schemeCheck.reason)
        }
        val bytes = json.toByteArray(StandardCharsets.UTF_8)
        try {
            val stream = runCatching {
                appContext.contentResolver.openOutputStream(uri, "wt")
            }.getOrNull() ?: appContext.contentResolver.openOutputStream(uri)
                ?: throw IOException("Could not open destination for writing")
            stream.use { out ->
                out.write(bytes)
                out.flush()
            }
            bytes.size
        } catch (e: SecurityException) {
            throw ImportValidationException.UnsafeUri(
                e.message ?: "Permission denied writing backup file",
                e,
            )
        } catch (e: IOException) {
            throw ImportValidationException.ReadFailed(
                e.message ?: "Unable to write backup file.",
                e,
            )
        }
    }

    fun cleanupTempFile(file: File?) {
        if (file == null) return
        runCatching {
            if (file.exists()) {
                file.delete()
            }
        }
    }

    fun cleanupStaleTempFiles(
        maxAgeMs: Long = DEFAULT_STALE_TEMP_AGE_MS,
        nowMs: Long = System.currentTimeMillis(),
    ): Int {
        val dir = importsCacheDir()
        if (!dir.isDirectory) return 0
        var removed = 0
        dir.listFiles()?.forEach { child ->
            if (child.isFile && (nowMs - child.lastModified()) >= maxAgeMs) {
                if (child.delete()) removed++
            }
        }
        return removed
    }

    companion object {
        const val IMPORTS_CACHE_SUBDIR = "imports"
        const val DEFAULT_MAX_APKG_BYTES: Long = 250L * 1024L * 1024L // 250 MiB
        const val DEFAULT_MAX_BACKUP_JSON_BYTES: Long = 50L * 1024L * 1024L // 50 MiB
        const val DEFAULT_STALE_TEMP_AGE_MS: Long = 24L * 60L * 60L * 1000L

        private val ALLOWED_ARCHIVE_EXTENSIONS = setOf("apkg", "colpkg", "zip")

        /**
         * Validates `DISPLAY_NAME` for Anki archive imports.
         * Allows `.apkg`, `.colpkg`, `.zip`, and opaque names without a filename extension
         * (common from Gmail/Drive/Chrome `content://` providers); rejects explicit non-archive
         * extensions such as `.txt`, `.json`, `.pdf`, or image files.
         */
        fun isAllowedApkgDisplayName(displayName: String?): Boolean {
            val cleaned = displayName?.trim()?.takeIf { it.isNotEmpty() } ?: return true
            val dotIdx = cleaned.lastIndexOf('.')
            if (dotIdx <= 0 || dotIdx == cleaned.lastIndex) return true
            val ext = cleaned.substring(dotIdx + 1).lowercase(Locale.ROOT)
            if (ext.isEmpty() || ext.any { !it.isLetterOrDigit() }) return true
            return ext in ALLOWED_ARCHIVE_EXTENSIONS
        }

        /**
         * Inspects only the first 4 bytes of [file] for standard ZIP magic signatures
         * (`PK\x03\x04`, `PK\x05\x06`, or `PK\x07\x08`).
         */
        fun hasValidZipMagicBytes(file: File): Boolean {
            if (!file.isFile || file.length() < 4L) return false
            val header = ByteArray(4)
            val read = runCatching {
                FileInputStream(file).use { input -> input.read(header) }
            }.getOrDefault(-1)
            if (read < 4) return false
            return isZipMagicHeader(header)
        }

        fun isZipMagicHeader(bytes: ByteArray): Boolean {
            if (bytes.size < 4) return false
            val b0 = bytes[0].toInt() and 0xFF
            val b1 = bytes[1].toInt() and 0xFF
            val b2 = bytes[2].toInt() and 0xFF
            val b3 = bytes[3].toInt() and 0xFF
            if (b0 != 0x50 || b1 != 0x4B) return false // 'P', 'K'
            return (b2 == 0x03 && b3 == 0x04) || // local file header
                (b2 == 0x05 && b3 == 0x06) || // empty archive EOCD
                (b2 == 0x07 && b3 == 0x08) // spanned archive
        }
    }
}
