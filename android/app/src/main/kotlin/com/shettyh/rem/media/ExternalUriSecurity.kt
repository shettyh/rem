package com.shettyh.rem.media

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.os.Process
import android.system.Os
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException

sealed class ExternalUriValidationResult {
    data object Allowed : ExternalUriValidationResult()
    data class Rejected(val reason: String) : ExternalUriValidationResult()

    val isAllowed: Boolean
        get() = this is Allowed
}

interface FdInspector {
    fun statUid(fd: FileDescriptor): Int
    fun readlinkFd(fdInt: Int): String?
}

object AndroidFdInspector : FdInspector {
    override fun statUid(fd: FileDescriptor): Int = Os.fstat(fd).st_uid

    override fun readlinkFd(fdInt: Int): String? = runCatching {
        Os.readlink("/proc/self/fd/$fdInt")
    }.getOrNull()
}

/**
 * Guards all external `ACTION_VIEW` and `ACTION_SEND` URIs against sandbox exfiltration
 * (including `/data/data/...` symlinks and malicious `ContentProvider` bypasses) by
 * inspecting the opened `ParcelFileDescriptor` via `Os.fstat` and `Os.readlink("/proc/self/fd/...")`.
 */
object ExternalUriSecurity {
    const val MAX_MEDIA_BYTES: Long = 10L * 1024L * 1024L // 10 MiB

    private val ALLOWED_SCHEMES = setOf("content", "file")
    private const val STREAM_BUFFER_BYTES = 64 * 1024

    fun validateScheme(uri: Uri): ExternalUriValidationResult {
        val scheme = uri.scheme?.lowercase()
        if (scheme == null || scheme !in ALLOWED_SCHEMES) {
            return ExternalUriValidationResult.Rejected(
                "Unsupported URI scheme: ${scheme ?: "<none>"}",
            )
        }
        return ExternalUriValidationResult.Allowed
    }

    fun collectPrivateStorageRoots(context: Context): List<File> {
        val roots = LinkedHashSet<File>()
        context.applicationInfo?.dataDir?.takeIf { it.isNotBlank() }?.let { roots.add(File(it)) }
        context.dataDir?.let { roots.add(it) }
        runCatching {
            context.createDeviceProtectedStorageContext().dataDir
        }.getOrNull()?.let { roots.add(it) }
        return roots.map { file ->
            runCatching { file.canonicalFile }.getOrElse { file.absoluteFile }
        }
    }

    fun isPathInsideRoots(targetPath: String?, privateRoots: List<File>): Boolean {
        if (targetPath.isNullOrBlank() || !targetPath.startsWith("/")) return false
        val normalized = targetPath.removeSuffix(" (deleted)")
        val canonicalTarget = runCatching { File(normalized).canonicalPath }
            .getOrElse { File(normalized).absolutePath }
        return privateRoots.any { root ->
            val rootPath = runCatching { root.canonicalPath }.getOrElse { root.absolutePath }
            canonicalTarget == rootPath || canonicalTarget.startsWith("$rootPath/")
        }
    }

    /**
     * Validates an already-opened [ParcelFileDescriptor] using `Os.fstat` UID comparison and
     * `/proc/self/fd/<fd>` canonical path inspection against [privateRoots].
     */
    fun validateOpenedFileDescriptor(
        pfd: ParcelFileDescriptor,
        myUid: Int = Process.myUid(),
        privateRoots: List<File>,
        inspector: FdInspector = AndroidFdInspector,
    ): ExternalUriValidationResult {
        val uid = try {
            inspector.statUid(pfd.fileDescriptor)
        } catch (e: Exception) {
            return ExternalUriValidationResult.Rejected("Unable to stat file descriptor: ${e.message}")
        }

        if (uid == myUid) {
            return ExternalUriValidationResult.Rejected(
                "Rejected URI owned by app UID ($myUid)",
            )
        }

        val resolvedPath = inspector.readlinkFd(pfd.fd)
        if (isPathInsideRoots(resolvedPath, privateRoots)) {
            return ExternalUriValidationResult.Rejected(
                "Rejected URI resolving inside app private storage",
            )
        }

        return ExternalUriValidationResult.Allowed
    }

    /**
     * Validates an external `ACTION_VIEW` / `ACTION_SEND` [uri].
     */
    fun validateExternalUri(
        context: Context,
        uri: Uri,
        myUid: Int = Process.myUid(),
        inspector: FdInspector = AndroidFdInspector,
    ): ExternalUriValidationResult {
        val schemeCheck = validateScheme(uri)
        if (schemeCheck is ExternalUriValidationResult.Rejected) return schemeCheck

        val privateRoots = collectPrivateStorageRoots(context)
        if (uri.scheme.equals("file", ignoreCase = true)) {
            val filePath = uri.path
            if (isPathInsideRoots(filePath, privateRoots)) {
                return ExternalUriValidationResult.Rejected(
                    "Rejected file URI inside app private storage",
                )
            }
        }

        val pfd = try {
            context.contentResolver.openFileDescriptor(uri, "r")
        } catch (e: SecurityException) {
            return ExternalUriValidationResult.Rejected("Permission denied opening URI: ${e.message}")
        } catch (e: IOException) {
            return ExternalUriValidationResult.Rejected("Failed to open URI: ${e.message}")
        } ?: return ExternalUriValidationResult.Rejected("URI could not be opened")

        return pfd.use { opened ->
            validateOpenedFileDescriptor(
                pfd = opened,
                myUid = myUid,
                privateRoots = privateRoots,
                inspector = inspector,
            )
        }
    }

    /**
     * Streams a validated external URI directly to [destination] on disk from the **same**
     * opened [ParcelFileDescriptor] (preventing TOCTOU races and avoiding loading large `.apkg`
     * decks into JVM heap).
     */
    fun copyValidatedUriToFile(
        context: Context,
        uri: Uri,
        destination: File,
        maxBytes: Long = Long.MAX_VALUE,
        myUid: Int = Process.myUid(),
        inspector: FdInspector = AndroidFdInspector,
    ): Long {
        val schemeCheck = validateScheme(uri)
        if (schemeCheck is ExternalUriValidationResult.Rejected) {
            throw SecurityException(schemeCheck.reason)
        }
        val privateRoots = collectPrivateStorageRoots(context)
        if (uri.scheme.equals("file", ignoreCase = true) && isPathInsideRoots(uri.path, privateRoots)) {
            throw SecurityException("Rejected file URI inside app private storage")
        }

        val pfd = context.contentResolver.openFileDescriptor(uri, "r")
            ?: throw IOException("Unable to open external URI")

        pfd.use { opened ->
            val validation = validateOpenedFileDescriptor(opened, myUid, privateRoots, inspector)
            if (validation is ExternalUriValidationResult.Rejected) {
                throw SecurityException(validation.reason)
            }
            destination.parentFile?.mkdirs()
            var totalCopied = 0L
            FileInputStream(opened.fileDescriptor).use { input ->
                FileOutputStream(destination).use { output ->
                    val buffer = ByteArray(STREAM_BUFFER_BYTES)
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        totalCopied += read
                        if (totalCopied > maxBytes) {
                            destination.delete()
                            throw IllegalArgumentException(
                                "File exceeds maximum allowed size of ${maxBytes / (1024 * 1024)} MB",
                            )
                        }
                        output.write(buffer, 0, read)
                    }
                    output.flush()
                }
            }
            return totalCopied
        }
    }

    /**
     * Reads a validated external media URI into memory up to [maxBytes] (default 10 MiB)
     * from the same opened [ParcelFileDescriptor].
     */
    fun readValidatedBytes(
        context: Context,
        uri: Uri,
        maxBytes: Long = MAX_MEDIA_BYTES,
        myUid: Int = Process.myUid(),
        inspector: FdInspector = AndroidFdInspector,
    ): ByteArray {
        val schemeCheck = validateScheme(uri)
        if (schemeCheck is ExternalUriValidationResult.Rejected) {
            throw SecurityException(schemeCheck.reason)
        }
        val privateRoots = collectPrivateStorageRoots(context)
        if (uri.scheme.equals("file", ignoreCase = true) && isPathInsideRoots(uri.path, privateRoots)) {
            throw SecurityException("Rejected file URI inside app private storage")
        }

        val pfd = context.contentResolver.openFileDescriptor(uri, "r")
            ?: throw IOException("Unable to open external URI")

        pfd.use { opened ->
            val validation = validateOpenedFileDescriptor(opened, myUid, privateRoots, inspector)
            if (validation is ExternalUriValidationResult.Rejected) {
                throw SecurityException(validation.reason)
            }
            FileInputStream(opened.fileDescriptor).use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(STREAM_BUFFER_BYTES)
                var total = 0L
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    total += read
                    if (total > maxBytes) {
                        throw IllegalArgumentException(
                            "Media exceeds maximum allowed size of ${maxBytes / (1024 * 1024)} MB",
                        )
                    }
                    out.write(buffer, 0, read)
                }
                return out.toByteArray()
            }
        }
    }
}
