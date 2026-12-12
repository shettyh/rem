package com.shettyh.rem.markdown

import java.io.File
import java.io.IOException

/**
 * Thread-safe disk LRU cache storing decoded audio asset bytes under `cacheDir/audio/<hash>`
 * so Media3 [androidx.media3.exoplayer.ExoPlayer] can seek and stream reliably without
 * unbounded cache growth.
 */
class AudioAssetCache(
    cacheDir: File,
    private val maxBytes: Long = DEFAULT_MAX_BYTES,
    private val maxEntries: Int = DEFAULT_MAX_ENTRIES,
) {
    val audioDir: File = File(cacheDir, "audio")
    private val lock = Any()

    /**
     * Returns an existing cached file for [hash] (bumping its LRU timestamp), or writes [bytes]
     * atomically to `cacheDir/audio/<hash>` and evicts least-recently-used entries if limits
     * are exceeded.
     */
    @Throws(IOException::class)
    fun getOrPut(hash: String, bytesProvider: () -> ByteArray): File {
        require(OcclusionParser.isValidAssetHash(hash)) {
            "Invalid audio asset hash: $hash"
        }
        synchronized(lock) {
            if (!audioDir.exists() && !audioDir.mkdirs()) {
                throw IOException("Could not create audio cache directory: ${audioDir.absolutePath}")
            }
            val target = File(audioDir, hash)
            if (target.isFile && target.length() > 0L) {
                target.setLastModified(System.currentTimeMillis())
                return target
            }
            val bytes = bytesProvider()
            val tmp = File(audioDir, "$hash.tmp")
            tmp.writeBytes(bytes)
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = true)
                tmp.delete()
            }
            target.setLastModified(System.currentTimeMillis())
            evictIfNeededLocked(protectedHash = hash)
            return target
        }
    }

    /**
     * Checks if [hash] is already cached on disk without loading bytes.
     */
    fun getIfPresent(hash: String): File? {
        if (!OcclusionParser.isValidAssetHash(hash)) return null
        synchronized(lock) {
            val target = File(audioDir, hash)
            if (target.isFile && target.length() > 0L) {
                target.setLastModified(System.currentTimeMillis())
                return target
            }
            return null
        }
    }

    fun currentEntryCount(): Int = synchronized(lock) {
        audioDir.listFiles()?.count { it.isFile && !it.name.endsWith(".tmp") } ?: 0
    }

    fun currentTotalBytes(): Long = synchronized(lock) {
        audioDir.listFiles()
            ?.filter { it.isFile && !it.name.endsWith(".tmp") }
            ?.sumOf { it.length() }
            ?: 0L
    }

    private fun evictIfNeededLocked(protectedHash: String) {
        val files = audioDir.listFiles()
            ?.filter { it.isFile && !it.name.endsWith(".tmp") }
            ?.sortedBy { it.lastModified() }
            ?.toMutableList()
            ?: return

        var totalBytes = files.sumOf { it.length() }
        val iterator = files.iterator()
        while (iterator.hasNext() && (totalBytes > maxBytes || files.size > maxEntries)) {
            val candidate = iterator.next()
            if (candidate.name == protectedHash) continue
            val size = candidate.length()
            if (candidate.delete()) {
                totalBytes -= size
                iterator.remove()
            }
        }
    }

    companion object {
        const val DEFAULT_MAX_BYTES: Long = 50L * 1024L * 1024L // 50 MiB
        const val DEFAULT_MAX_ENTRIES: Int = 128
    }
}
