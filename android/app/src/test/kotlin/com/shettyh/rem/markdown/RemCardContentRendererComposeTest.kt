package com.shettyh.rem.markdown

import android.content.Context
import android.graphics.Bitmap
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.height
import androidx.compose.ui.unit.width
import android.content.ClipboardManager
import androidx.test.core.app.ApplicationProvider
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.ByteArrayOutputStream
import java.io.File

@RunWith(RobolectricTestRunner::class)
class RemCardContentRendererComposeTest {

    @get:Rule
    val composeRule = createComposeRule()

    private fun createTinyPngBytes(width: Int = 16, height: Int = 16): ByteArray {
        val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        return ByteArrayOutputStream().use { out ->
            bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
            bmp.recycle()
            out.toByteArray()
        }
    }

    private fun renderRichCardSample(appearance: AppAppearance) {
        val engine = FakeRemEngine()
        val imgHash = runBlocking { engine.putAsset(createTinyPngBytes(), "image/png") }
        val audioHash = runBlocking { engine.putAsset(ByteArray(32) { 7 }, "audio/mpeg") }
        val renderer = RemCardContentRenderer(engine = engine)

        val markdown = """
            # Card Title

            Body with **bold**, *italic*, ~~strike~~, `code()`, and ${'$'}e^{i\pi}+1=0${'$'}.

            Cloze: {{c1::Mitochondria::organelle}} and {日本語|にほんご}.

            > Quoted insight

            - First bullet
            - Second bullet

            1. Ordered one
            2. Ordered two

            | Col A | Col B |
            | :--- | ---: |
            | Val 1 | Val 2 |

            ```kotlin
            val answer = 42
            ```

            $$
            \frac{a + b}{c}
            $$

            [Audio: Pronunciation](asset:$audioHash)

            ```rem-occlusion
            {"v":1,"image":"asset:$imgHash","mode":"hide-all","alt":"Cell diagram","masks":[{"id":1,"type":"rect","x":0.1,"y":0.1,"w":0.3,"h":0.3},{"id":2,"type":"ellipse","x":0.5,"y":0.5,"w":0.3,"h":0.3}]}
            ```
        """.trimIndent()

        var revealed by mutableStateOf(false)

        composeRule.setContent {
            RemTheme(appearance = appearance) {
                Column(modifier = Modifier.verticalScroll(rememberScrollState())) {
                    renderer.Render(
                        markdown = markdown,
                        isRevealed = revealed,
                        clozeIndex = 1,
                        textScale = 1.0f,
                        modifier = Modifier,
                        onOpenImageLightbox = { _, _, _ -> },
                    )
                }
            }
        }

        composeRule.onNodeWithText("Card Title", substring = true).assertExists()
        composeRule.onNodeWithText("organelle", substring = true).assertExists()
        composeRule.onNodeWithText("Quoted insight", substring = true).assertExists()
        composeRule.onNodeWithText("Col A", substring = true).assertExists()
        composeRule.onNodeWithText("Val 2", substring = true).assertExists()
        composeRule.onNodeWithText("Pronunciation", substring = true).assertExists()
        composeRule.onNodeWithText("Copy").assertExists()

        // Scroll Copy button into view while autoAdvance is enabled, then pause clock to inspect transient "Copied" state
        composeRule.onNodeWithText("Copy").performScrollTo()
        composeRule.mainClock.autoAdvance = false
        try {
            composeRule.onNodeWithText("Copy").performClick()
            composeRule.mainClock.advanceTimeBy(100L)
            composeRule.onNodeWithText("Copied").assertExists()

            val clipboard = ApplicationProvider.getApplicationContext<Context>()
                .getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            assertEquals("val answer = 42", clipboard.primaryClip?.getItemAt(0)?.text?.toString())

            composeRule.mainClock.advanceTimeBy(1_600L)
            composeRule.onNodeWithText("Copy").assertExists()
        } finally {
            composeRule.mainClock.autoAdvance = true
        }

        // Reveal cloze & occlusion
        revealed = true
        composeRule.waitForIdle()
        composeRule.onNodeWithText("Mitochondria", substring = true).assertExists()
        composeRule.onNodeWithText("Show all masks").performScrollTo().assertExists()
    }

    @Test
    fun rendersAllRichBlocksInLightMode() {
        renderRichCardSample(AppAppearance.Light)
    }

    @Test
    fun rendersAllRichBlocksInDarkMode() {
        renderRichCardSample(AppAppearance.Dark)
    }

    @Test
    fun rendersFuriganaRubyBaseAndReadingWithoutClipping() {
        val engine = FakeRemEngine()
        val renderer = RemCardContentRenderer(engine = engine)

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Light) {
                renderer.Render(
                    markdown = "{日本語|にほんご}を{勉強|べんきょう}しています。",
                    isRevealed = false,
                    clozeIndex = null,
                    textScale = 1.0f,
                    modifier = Modifier,
                    onOpenImageLightbox = { _, _, _ -> },
                )
            }
        }

        composeRule.onNodeWithText("日本語").assertExists()
        composeRule.onNodeWithText("にほんご").assertExists()
        composeRule.onNodeWithText("勉強").assertExists()
        composeRule.onNodeWithText("べんきょう").assertExists()
    }

    @Test
    fun audioPillReleasesExoPlayerDeterministicallyOnCardAdvanceAndDismiss() {
        val engine = FakeRemEngine()
        val hashA = runBlocking { engine.putAsset(ByteArray(64) { 1 }, "audio/mpeg") }
        val hashB = runBlocking { engine.putAsset(ByteArray(64) { 2 }, "audio/mpeg") }

        val createdPlayers = mutableListOf<SpyAudioPlayerHandle>()
        val spyFactory = RemAudioPlayerFactory { _: Context ->
            SpyAudioPlayerHandle().also { createdPlayers.add(it) }
        }
        val renderer = RemCardContentRenderer(
            engine = engine,
            audioPlayerFactoryOverride = spyFactory,
        )

        var currentHash by mutableStateOf(hashA)
        var showCard by mutableStateOf(true)

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Light) {
                if (showCard) {
                    renderer.Render(
                        markdown = "[Audio: Clip](asset:$currentHash)",
                        isRevealed = false,
                        clozeIndex = null,
                        textScale = 1.0f,
                        modifier = Modifier,
                        onOpenImageLightbox = { _, _, _ -> },
                    )
                }
            }
        }

        // Start playback on card A
        composeRule.onNodeWithContentDescription("Play Clip").performClick()
        composeRule.waitUntil(timeoutMillis = 3_000) {
            createdPlayers.size == 1 && createdPlayers[0].playCount == 1
        }

        val playerA = createdPlayers[0]
        assertNotNull(playerA.preparedFile)
        assertEquals(hashA, playerA.preparedFile!!.name)
        assertEquals("audio", playerA.preparedFile!!.parentFile?.name)
        assertTrue(playerA.isPlaying)
        assertFalse(playerA.released)

        // Advance card to hashB -> playerA must be stopped & released immediately
        currentHash = hashB
        composeRule.waitForIdle()
        assertTrue("Expected player A to be stopped on card advance", playerA.stopped)
        assertTrue("Expected player A to be released on card advance", playerA.released)

        // Start playback on card B
        composeRule.onNodeWithContentDescription("Play Clip").performClick()
        composeRule.waitUntil(timeoutMillis = 3_000) {
            createdPlayers.size == 2 && createdPlayers[1].playCount == 1
        }
        val playerB = createdPlayers[1]
        assertEquals(hashB, playerB.preparedFile?.name)
        assertFalse(playerB.released)

        // Dismiss screen -> playerB must be stopped & released immediately
        showCard = false
        composeRule.waitForIdle()
        assertTrue("Expected player B to be stopped on screen dismissal", playerB.stopped)
        assertTrue("Expected player B to be released on screen dismissal", playerB.released)
    }

    @Test
    fun singleActiveAudioCoordinatorPausesPreviousPlayerWhenSecondStarts() {
        val engine = FakeRemEngine()
        val hashA = runBlocking { engine.putAsset(ByteArray(48) { 3 }, "audio/mpeg") }
        val hashB = runBlocking { engine.putAsset(ByteArray(48) { 4 }, "audio/mpeg") }

        val createdPlayers = mutableListOf<SpyAudioPlayerHandle>()
        val spyFactory = RemAudioPlayerFactory { _: Context ->
            SpyAudioPlayerHandle().also { createdPlayers.add(it) }
        }
        val renderer = RemCardContentRenderer(
            engine = engine,
            audioPlayerFactoryOverride = spyFactory,
        )

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Light) {
                renderer.Render(
                    markdown = "[Audio: Clip One](asset:$hashA)\n\n[Audio: Clip Two](asset:$hashB)",
                    isRevealed = false,
                    clozeIndex = null,
                    textScale = 1.0f,
                    modifier = Modifier,
                    onOpenImageLightbox = { _, _, _ -> },
                )
            }
        }

        composeRule.onNodeWithContentDescription("Play Clip One").performClick()
        composeRule.waitUntil(timeoutMillis = 3_000) {
            createdPlayers.size == 1 && createdPlayers[0].isPlaying
        }

        composeRule.onNodeWithContentDescription("Play Clip Two").performClick()
        composeRule.waitUntil(timeoutMillis = 3_000) {
            createdPlayers.size == 2 && createdPlayers[1].isPlaying
        }

        assertFalse("First audio player should be paused when second starts", createdPlayers[0].isPlaying)
        assertTrue("Second audio player should be playing", createdPlayers[1].isPlaying)
    }

    @Test
    fun imageLightboxDismissesOnCloseClick() {
        val engine = FakeRemEngine()
        val hash = runBlocking { engine.putAsset(createTinyPngBytes(), "image/png") }
        val imageLoader = RemImageLoaderFactory.create(
            ApplicationProvider.getApplicationContext(),
            engine,
        )
        val occlusionJson = """{"v":1,"image":"asset:$hash","mode":"hide-all","masks":[{"id":1,"type":"rect","x":0.1,"y":0.1,"w":0.4,"h":0.4}]}"""
        var dismissed = false

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Dark) {
                RemImageLightboxContent(
                    assetHash = hash,
                    occlusionJson = occlusionJson,
                    isRevealed = false,
                    clozeIndex = 1,
                    imageLoader = imageLoader,
                    onDismiss = { dismissed = true },
                )
            }
        }

        composeRule.onNodeWithContentDescription("Close lightbox").assertIsDisplayed().performClick()
        assertTrue(dismissed)
    }

    @Test
    fun imageLightboxPreservesPortraitAspectRatioInLandscapeViewport() {
        val engine = FakeRemEngine()
        // Portrait 20x40 image -> aspectRatio = 0.5
        val hash = runBlocking { engine.putAsset(createTinyPngBytes(width = 20, height = 40), "image/png") }
        val imageLoader = RemImageLoaderFactory.create(
            ApplicationProvider.getApplicationContext(),
            engine,
        )

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Dark) {
                Box(modifier = Modifier.size(width = 400.dp, height = 200.dp)) {
                    RemImageLightboxContent(
                        assetHash = hash,
                        occlusionJson = null,
                        isRevealed = false,
                        clozeIndex = null,
                        imageLoader = imageLoader,
                        onDismiss = {},
                    )
                }
            }
        }

        composeRule.waitUntil(timeoutMillis = 5_000) {
            runCatching {
                composeRule.onNodeWithContentDescription("Zoomed image").fetchSemanticsNode()
                true
            }.getOrDefault(false)
        }

        val bounds = composeRule.onNodeWithContentDescription("Zoomed image").getUnclippedBoundsInRoot()
        val renderedRatio = bounds.width.value / bounds.height.value
        assertEquals(
            "Portrait image in landscape viewport must preserve 0.5 aspect ratio",
            0.5f,
            renderedRatio,
            0.05f,
        )
        assertTrue(
            "Portrait image width (${bounds.width}) must fit height-constrained bounds without stretching",
            bounds.width < 120.dp,
        )
    }

    @Test
    fun audioPillReplaysCleanlyAfterEndWhenDurationIsUnknown() {
        val engine = FakeRemEngine()
        val hash = runBlocking { engine.putAsset(ByteArray(48) { 9 }, "audio/mpeg") }

        val createdPlayers = mutableListOf<SpyAudioPlayerHandle>()
        val spyFactory = RemAudioPlayerFactory { _: Context ->
            SpyAudioPlayerHandle(initialDurationMs = 0L).also { createdPlayers.add(it) }
        }
        val renderer = RemCardContentRenderer(
            engine = engine,
            audioPlayerFactoryOverride = spyFactory,
        )

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Light) {
                renderer.Render(
                    markdown = "[Audio: Short clip](asset:$hash)",
                    isRevealed = false,
                    clozeIndex = null,
                    textScale = 1.0f,
                    modifier = Modifier,
                    onOpenImageLightbox = { _, _, _ -> },
                )
            }
        }

        composeRule.onNodeWithContentDescription("Play Short clip").performClick()
        composeRule.waitUntil(timeoutMillis = 3_000) {
            createdPlayers.size == 1 && createdPlayers[0].isPlaying
        }

        val player = createdPlayers[0]
        composeRule.runOnUiThread {
            player.simulateEnded()
        }
        composeRule.waitForIdle()
        assertFalse("Player should not auto-loop after ending", player.isPlaying)
        assertTrue("Ended playback should seek back to 0L", player.seekToZeroCount >= 1)

        // Tap again to replay
        composeRule.onNodeWithContentDescription("Play Short clip").performClick()
        composeRule.waitForIdle()
        assertTrue("Replaying after end should start playback", player.isPlaying)
        assertEquals(2, player.playCount)
        assertTrue("Replay should seek to 0L even when durationMs == 0L", player.seekToZeroCount >= 2)
    }
}

private class SpyAudioPlayerHandle(
    initialDurationMs: Long = 5_000L,
) : RemAudioPlayerHandle {
    override var isPlaying: Boolean = false
    override var currentPositionMs: Long = 0L
    override var durationMs: Long = initialDurationMs

    var preparedFile: File? = null
    var preparedMime: String? = null
    var playCount: Int = 0
    var seekToZeroCount: Int = 0
    var stopped: Boolean = false
    var released: Boolean = false
    private var listener: RemAudioPlayerHandle.Listener? = null

    fun simulateEnded() {
        isPlaying = false
        listener?.onPlaybackEnded()
    }

    override fun setListener(listener: RemAudioPlayerHandle.Listener?) {
        this.listener = listener
    }

    override fun prepareFile(file: File, mimeType: String?) {
        preparedFile = file
        preparedMime = mimeType
    }

    override fun play() {
        playCount++
        isPlaying = true
        listener?.onIsPlayingChanged(true)
    }

    override fun pause() {
        isPlaying = false
        listener?.onIsPlayingChanged(false)
    }

    override fun stop() {
        stopped = true
        isPlaying = false
    }

    override fun seekTo(positionMs: Long) {
        currentPositionMs = positionMs
        if (positionMs == 0L) seekToZeroCount++
    }

    override fun release() {
        released = true
        isPlaying = false
        listener = null
    }
}
