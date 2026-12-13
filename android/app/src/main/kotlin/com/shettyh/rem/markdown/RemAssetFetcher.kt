package com.shettyh.rem.markdown

import android.content.Context
import androidx.compose.runtime.staticCompositionLocalOf
import coil3.ImageLoader
import coil3.decode.DataSource
import coil3.decode.ImageSource
import coil3.fetch.FetchResult
import coil3.fetch.Fetcher
import coil3.fetch.SourceFetchResult
import coil3.gif.AnimatedImageDecoder
import coil3.key.Keyer
import coil3.request.Options
import com.shettyh.rem.ffi.RemEngine
import okio.Buffer

/**
 * Strongly typed Coil 3 image request model for content-addressed `asset:<64-hex>` images.
 */
data class RemAssetImageRequest(
    val hash: String,
)

/**
 * Coil 3 [Keyer] for [RemAssetImageRequest] so decoded bitmaps/GIFs cache in memory by SHA-256 hash.
 */
class RemAssetKeyer : Keyer<RemAssetImageRequest> {
    override fun key(data: RemAssetImageRequest, options: Options): String = "rem-asset:${data.hash}"
}

/**
 * Coil 3 custom [Fetcher] serving content-addressed PNG, JPEG, WebP, and animated GIF assets
 * directly from [RemEngine.getAsset] without leaking temporary files.
 */
class RemAssetFetcher(
    private val engine: RemEngine,
    private val hash: String,
    private val options: Options,
) : Fetcher {

    override suspend fun fetch(): FetchResult {
        require(OcclusionParser.isValidAssetHash(hash)) {
            "Invalid asset hash: $hash"
        }
        val asset = engine.getAsset(hash)
            ?: throw RemAssetMissingException(hash)
        val buffer = Buffer().write(asset.bytes)
        return SourceFetchResult(
            source = ImageSource(
                source = buffer,
                fileSystem = options.fileSystem,
            ),
            mimeType = asset.mime,
            dataSource = DataSource.DISK,
        )
    }

    class Factory(
        private val engine: RemEngine,
    ) : Fetcher.Factory<RemAssetImageRequest> {
        override fun create(
            data: RemAssetImageRequest,
            options: Options,
            imageLoader: ImageLoader,
        ): Fetcher = RemAssetFetcher(engine = engine, hash = data.hash, options = options)
    }
}

class RemAssetMissingException(val hash: String) :
    Exception("Asset not downloaded yet: asset:${hash.take(12)}")

/**
 * Builds a Coil 3 [ImageLoader] configured with [RemAssetFetcher], [RemAssetKeyer], and
 * Android 14+ [AnimatedImageDecoder] for animated GIFs and WebPs.
 */
object RemImageLoaderFactory {
    fun create(context: Context, engine: RemEngine): ImageLoader =
        ImageLoader.Builder(context.applicationContext ?: context)
            .components {
                add(RemAssetKeyer())
                add(RemAssetFetcher.Factory(engine))
                add(AnimatedImageDecoder.Factory())
            }
            .build()
}

val LocalRemImageLoader = staticCompositionLocalOf<ImageLoader?> { null }
