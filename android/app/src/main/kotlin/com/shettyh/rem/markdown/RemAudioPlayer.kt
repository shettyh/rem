package com.shettyh.rem.markdown

import android.content.Context
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Abstraction over Media3 [ExoPlayer] enabling deterministic lifecycle testing on JVM/Robolectric
 * while using real [ExoPlayer] with audio focus in production.
 */
interface RemAudioPlayerHandle {
    val isPlaying: Boolean
    val currentPositionMs: Long
    val durationMs: Long

    fun setListener(listener: Listener?)
    fun prepareFile(file: File, mimeType: String?)
    fun play()
    fun pause()
    fun stop()
    fun seekTo(positionMs: Long)
    fun release()

    interface Listener {
        fun onIsPlayingChanged(isPlaying: Boolean)
        fun onPlaybackEnded()
        fun onPlaybackError(message: String)
    }
}

fun interface RemAudioPlayerFactory {
    fun create(context: Context): RemAudioPlayerHandle
}

/**
 * Default production factory backed by Media3 [ExoPlayer] with automatic audio focus handling.
 */
object ExoPlayerAudioFactory : RemAudioPlayerFactory {
    override fun create(context: Context): RemAudioPlayerHandle {
        val attrs = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
            .build()
        val exoPlayer = ExoPlayer.Builder(context.applicationContext ?: context)
            .setAudioAttributes(attrs, /* handleAudioFocus = */ true)
            .build()
        return ExoPlayerHandleAdapter(exoPlayer)
    }
}

private class ExoPlayerHandleAdapter(
    private val player: ExoPlayer,
) : RemAudioPlayerHandle {

    private var listener: RemAudioPlayerHandle.Listener? = null
    private val playerListener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            listener?.onIsPlayingChanged(isPlaying)
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            if (playbackState == Player.STATE_ENDED) {
                listener?.onPlaybackEnded()
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            listener?.onPlaybackError(error.message ?: "Could not play audio")
        }
    }

    init {
        player.addListener(playerListener)
    }

    override val isPlaying: Boolean
        get() = player.isPlaying

    override val currentPositionMs: Long
        get() = player.currentPosition.coerceAtLeast(0L)

    override val durationMs: Long
        get() = player.duration.takeIf { it != C.TIME_UNSET && it > 0L } ?: 0L

    override fun setListener(listener: RemAudioPlayerHandle.Listener?) {
        this.listener = listener
    }

    override fun prepareFile(file: File, mimeType: String?) {
        val builder = MediaItem.Builder().setUri(Uri.fromFile(file))
        if (!mimeType.isNullOrBlank()) {
            builder.setMimeType(mimeType)
        }
        player.setMediaItem(builder.build())
        player.prepare()
    }

    override fun play() {
        player.play()
    }

    override fun pause() {
        player.pause()
    }

    override fun stop() {
        player.stop()
    }

    override fun seekTo(positionMs: Long) {
        player.seekTo(positionMs)
    }

    override fun release() {
        listener = null
        player.removeListener(playerListener)
        player.release()
    }
}

/**
 * Enforces single-active-player audio focus across all visible [RemAudioPill] instances so
 * starting a second audio clip automatically pauses the first.
 */
object ActiveAudioCoordinator {
    private var activePlayer: RemAudioPlayerHandle? = null

    @Synchronized
    fun claimActive(player: RemAudioPlayerHandle) {
        val previous = activePlayer
        if (previous != null && previous !== player) {
            runCatching { previous.pause() }
        }
        activePlayer = player
    }

    @Synchronized
    fun releaseActive(player: RemAudioPlayerHandle) {
        if (activePlayer === player) {
            activePlayer = null
        }
    }
}

val LocalRemAudioPlayerFactory = staticCompositionLocalOf<RemAudioPlayerFactory> {
    ExoPlayerAudioFactory
}

/**
 * Inline & standalone audio player pill backed by Media3 [ExoPlayer], LRU disk cache at
 * `cacheDir/audio/<hash>`, single-active-player audio focus, and deterministic
 * [DisposableEffect] release whenever [assetHash] changes or the composable leaves composition.
 */
@Composable
fun RemAudioPill(
    label: String,
    assetHash: String,
    engine: RemEngine,
    modifier: Modifier = Modifier,
    playerFactory: RemAudioPlayerFactory = LocalRemAudioPlayerFactory.current,
) {
    val context = LocalContext.current
    val colors = RemThemeTokens.colors
    val scope = rememberCoroutineScope()
    val cache = remember(context) { AudioAssetCache(context.cacheDir) }

    var isPlaying by remember(assetHash) { mutableStateOf(false) }
    var isLoading by remember(assetHash) { mutableStateOf(false) }
    var isPrepared by remember(assetHash) { mutableStateOf(false) }
    var hasEnded by remember(assetHash) { mutableStateOf(false) }
    var positionMs by remember(assetHash) { mutableLongStateOf(0L) }
    var durationMs by remember(assetHash) { mutableLongStateOf(0L) }
    var errorMessage by remember(assetHash) { mutableStateOf<String?>(null) }

    var playerHandle by remember(assetHash) { mutableStateOf<RemAudioPlayerHandle?>(null) }
    var disposed by remember(assetHash) { mutableStateOf(false) }

    // Deterministically release ExoPlayer on card advance (assetHash change) or screen dismissal.
    DisposableEffect(assetHash, playerFactory) {
        disposed = false
        onDispose {
            disposed = true
            val active = playerHandle
            playerHandle = null
            if (active != null) {
                ActiveAudioCoordinator.releaseActive(active)
                runCatching {
                    active.stop()
                    active.release()
                }
            }
        }
    }

    // Poll playback progress cleanly while playing.
    LaunchedEffect(assetHash, isPlaying) {
        while (isPlaying) {
            val handle = playerHandle ?: break
            positionMs = handle.currentPositionMs
            val dur = handle.durationMs
            if (dur > 0L) durationMs = dur
            delay(100L)
        }
    }

    fun togglePlayback() {
        if (isLoading) return
        errorMessage = null

        val existing = playerHandle
        if (existing != null && isPrepared) {
            if (existing.isPlaying) {
                existing.pause()
                isPlaying = false
            } else {
                if (hasEnded || (durationMs > 0L && existing.currentPositionMs >= durationMs - 50L)) {
                    existing.seekTo(0L)
                    positionMs = 0L
                }
                hasEnded = false
                ActiveAudioCoordinator.claimActive(existing)
                existing.play()
                isPlaying = true
            }
            return
        }

        isLoading = true
        scope.launch {
            try {
                val cachedFile: File?
                var mimeType: String? = null
                val hit = withContext(Dispatchers.IO) { cache.getIfPresent(assetHash) }
                if (hit != null) {
                    cachedFile = hit
                } else {
                    val asset = engine.getAsset(assetHash)
                    if (asset == null) {
                        if (!disposed) {
                            errorMessage = "Audio not downloaded yet"
                        }
                        return@launch
                    }
                    mimeType = asset.mime
                    cachedFile = withContext(Dispatchers.IO) {
                        cache.getOrPut(assetHash) { asset.bytes }
                    }
                }
                if (disposed) return@launch

                val handle = playerHandle ?: playerFactory.create(context).also { created ->
                    created.setListener(
                        object : RemAudioPlayerHandle.Listener {
                            override fun onIsPlayingChanged(playing: Boolean) {
                                if (!disposed) {
                                    isPlaying = playing
                                    val dur = created.durationMs
                                    if (dur > 0L) durationMs = dur
                                }
                            }

                            override fun onPlaybackEnded() {
                                if (!disposed) {
                                    isPlaying = false
                                    positionMs = 0L
                                    hasEnded = true
                                    created.pause()
                                    created.seekTo(0L)
                                    ActiveAudioCoordinator.releaseActive(created)
                                }
                            }

                            override fun onPlaybackError(message: String) {
                                if (!disposed) {
                                    isPlaying = false
                                    errorMessage = message
                                    ActiveAudioCoordinator.releaseActive(created)
                                }
                            }
                        },
                    )
                    playerHandle = created
                }

                handle.prepareFile(cachedFile, mimeType)
                isPrepared = true
                hasEnded = false
                ActiveAudioCoordinator.claimActive(handle)
                handle.play()
                isPlaying = true
                val dur = handle.durationMs
                if (dur > 0L) durationMs = dur
            } catch (e: Exception) {
                if (!disposed) {
                    errorMessage = "Could not play audio"
                }
            } finally {
                if (!disposed) {
                    isLoading = false
                }
            }
        }
    }

    val displayLabel = label.ifBlank { "Audio clip" }
    val shape = RoundedCornerShape(12.dp)
    val progress = if (durationMs > 0L) {
        (positionMs.toFloat() / durationMs.toFloat()).coerceIn(0f, 1f)
    } else {
        0f
    }

    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.bgInset)
            .border(1.dp, colors.border, shape)
            .clickable(
                role = Role.Button,
                onClick = ::togglePlayback,
            )
            .semantics {
                contentDescription = if (isPlaying) {
                    "Pause $displayLabel"
                } else {
                    "Play $displayLabel"
                }
            }
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(
            imageVector = if (isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
            contentDescription = null,
            tint = colors.onAccent,
            modifier = Modifier
                .size(34.dp)
                .clip(CircleShape)
                .background(colors.accent)
                .padding(6.dp),
        )

        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = displayLabel,
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = colors.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                val timeLabel = when {
                    errorMessage != null -> null
                    durationMs > 0L -> "${formatAudioTime(positionMs)} / ${formatAudioTime(durationMs)}"
                    isPlaying -> "Playing…"
                    else -> null
                }
                if (timeLabel != null) {
                    Text(
                        text = timeLabel,
                        style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                        color = colors.muted,
                        modifier = Modifier.padding(start = 8.dp),
                    )
                }
            }

            if (errorMessage != null) {
                Text(
                    text = errorMessage.orEmpty(),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.again,
                )
            } else if (durationMs > 0L || isPlaying) {
                LinearProgressIndicator(
                    progress = { progress },
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(4.dp)
                        .clip(RoundedCornerShape(2.dp)),
                    color = colors.accent,
                    trackColor = colors.border,
                )
            } else {
                Text(
                    text = "Tap to play",
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                )
            }
        }
    }
}

internal fun formatAudioTime(ms: Long): String {
    val totalSecs = (ms.coerceAtLeast(0L) / 1000L).toInt()
    val mins = totalSecs / 60
    val secs = totalSecs % 60
    return "$mins:${secs.toString().padStart(2, '0')}"
}
