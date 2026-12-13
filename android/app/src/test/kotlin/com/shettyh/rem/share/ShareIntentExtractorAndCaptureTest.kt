package com.shettyh.rem.share

import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Process
import androidx.test.core.app.ApplicationProvider
import com.shettyh.rem.TestRemApplication
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.media.FdInspector
import com.shettyh.rem.media.ImageDownscaler
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileDescriptor

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class ShareIntentExtractorAndCaptureTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private lateinit var app: TestRemApplication

    @Before
    fun setUp() {
        app = ApplicationProvider.getApplicationContext()
        app.resetForTest()
    }

    private fun writeExternalImageFile(name: String, width: Int, height: Int): File {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        bitmap.recycle()
        val file = tempFolder.newFile(name)
        file.writeBytes(out.toByteArray())
        return file
    }

    private fun externalInspector(externalPath: String): FdInspector = object : FdInspector {
        override fun statUid(fd: FileDescriptor): Int = Process.myUid() + 1000
        override fun readlinkFd(fdInt: Int): String = externalPath
    }

    @Test
    fun extractTextPlain_handlesPlainQuoteAndUrlWithSubject() {
        val extractor = ShareIntentExtractor()

        val quoteIntent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, "Spaced repetition beats cramming.")
        }
        val quotePayload = extractor.extract(app, quoteIntent)
        assertEquals("Spaced repetition beats cramming.", quotePayload.frontText)
        assertEquals("", quotePayload.backText)
        assertNull(quotePayload.sourceUrl)

        val linkIntent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, "FSRS-7 Paper")
            putExtra(Intent.EXTRA_TEXT, "https://example.org/fsrs7")
        }
        val linkPayload = extractor.extract(app, linkIntent)
        assertEquals("FSRS-7 Paper", linkPayload.frontText)
        assertEquals("https://example.org/fsrs7", linkPayload.sourceUrl)
    }

    @Test
    fun extractImage_downscalesLargeImageAndEnforcesExternalUriSecurity() {
        val imageFile = writeExternalImageFile("large_diagram.png", 2400, 1200)
        val uri = Uri.fromFile(imageFile)

        val extractor = ShareIntentExtractor(
            fdInspector = externalInspector(imageFile.canonicalPath),
        )
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "image/png"
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_TEXT, "Anatomy diagram")
        }

        val payload = extractor.extract(app, intent)
        assertEquals("Unexpected warnings: ${payload.warnings}", 0, payload.rejectedCount)
        assertEquals("Anatomy diagram", payload.frontText)
        assertEquals(1, payload.images.size)

        val processed = payload.images[0].processed
        assertTrue(processed.width <= ImageDownscaler.MAX_IMAGE_DIMENSION_PX)
        assertTrue(processed.height <= ImageDownscaler.MAX_IMAGE_DIMENSION_PX)
        assertEquals(1600, processed.width)
        assertEquals(800, processed.height)
        assertTrue(processed.bytes.size <= ImageDownscaler.MAX_MEDIA_BYTES)
    }

    @Test
    fun extractImage_rejectsOversizedGifExceedingTenMegabytes() {
        val oversizedGif = tempFolder.newFile("huge.gif").apply {
            writeBytes(ByteArray(1024) { 0x47 })
        }
        val extractor = ShareIntentExtractor(
            fdInspector = externalInspector(oversizedGif.canonicalPath),
            maxMediaBytes = 512,
        )
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "image/gif"
            putExtra(Intent.EXTRA_STREAM, Uri.fromFile(oversizedGif))
        }

        val payload = extractor.extract(app, intent)
        assertEquals(0, payload.images.size)
        assertEquals(1, payload.rejectedCount)
        assertTrue(payload.warnings.isNotEmpty())
    }

    @Test
    fun extractMultipleImages_capsAtFourWithWarning() {
        val files = (1..6).map { idx -> writeExternalImageFile("img_$idx.png", 100, 100) }
        val uris = ArrayList(files.map { Uri.fromFile(it) })

        val extractor = ShareIntentExtractor(
            fdInspector = externalInspector("/sdcard/Pictures/shared.png"),
        )
        val intent = Intent(Intent.ACTION_SEND_MULTIPLE).apply {
            type = "image/png"
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
        }

        val payload = extractor.extract(app, intent)
        assertEquals(ShareIntentExtractor.MAX_SHARED_IMAGES, payload.images.size)
        assertTrue(payload.warnings.any { it.contains("first 4 images") })
    }

    @Test
    fun extractImage_rejectsSandboxFileUriAndAppOwnedFdAndPrivateReadlink() {
        // 1. File URI directly inside app filesDir (sandbox exfiltration attempt).
        val secretFile = File(app.filesDir, "rem/rem.sqlite").apply {
            parentFile?.mkdirs()
            writeBytes(ByteArray(32) { 1 })
        }
        val secretUri = Uri.fromFile(secretFile)
        val safeExternalInspector = externalInspector("/sdcard/Download/fake.png")
        val sandboxPayload = ShareIntentExtractor(fdInspector = safeExternalInspector).extract(
            app,
            Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, secretUri)
            },
        )
        assertEquals(0, sandboxPayload.images.size)
        assertEquals(1, sandboxPayload.rejectedCount)
        assertTrue(sandboxPayload.warnings.any { it.contains("private storage", ignoreCase = true) })

        // 2. External path whose opened FD reports st_uid == Process.myUid().
        val externalImg = writeExternalImageFile("owned_uid.png", 64, 64)
        val sameUidInspector = object : FdInspector {
            override fun statUid(fd: FileDescriptor): Int = Process.myUid()
            override fun readlinkFd(fdInt: Int): String = "/sdcard/Pictures/owned_uid.png"
        }
        val uidPayload = ShareIntentExtractor(fdInspector = sameUidInspector).extract(
            app,
            Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, Uri.fromFile(externalImg))
            },
        )
        assertEquals(0, uidPayload.images.size)
        assertEquals(1, uidPayload.rejectedCount)
        assertTrue(uidPayload.warnings.any { it.contains("UID", ignoreCase = true) })

        // 3. FD whose /proc/self/fd readlink resolves inside app dataDir.
        val symlinkBypassInspector = object : FdInspector {
            override fun statUid(fd: FileDescriptor): Int = Process.myUid() + 999
            override fun readlinkFd(fdInt: Int): String = "${app.dataDir.canonicalPath}/files/rem/rem.sqlite"
        }
        val readlinkPayload = ShareIntentExtractor(fdInspector = symlinkBypassInspector).extract(
            app,
            Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, Uri.fromFile(externalImg))
            },
        )
        assertEquals(0, readlinkPayload.images.size)
        assertEquals(1, readlinkPayload.rejectedCount)
        assertTrue(readlinkPayload.warnings.any { it.contains("private storage", ignoreCase = true) })

        // 4. Unsupported scheme.
        val badSchemePayload = ShareIntentExtractor(fdInspector = safeExternalInspector).extract(
            app,
            Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, Uri.parse("https://evil.example/a.png"))
            },
        )
        assertEquals(0, badSchemePayload.images.size)
        assertEquals(1, badSchemePayload.rejectedCount)

        secretFile.delete()
    }

    @Test
    fun viewModel_cancelNeverPersistsAndNeverSweepsOrphanAssets() = runTest {
        val engine = FakeRemEngine()
        // Simulate an active QuickCapture draft in the same process that already uploaded an asset.
        val existingDraftHash = engine.putAsset(byteArrayOf(7, 8, 9), "image/png", 1000L)
        val prefs = InMemoryAppPreferencesStore()
        val sync = NoOpSyncCoordinator()
        val widgets = NoOpWidgetRefreshTrigger()

        val imageFile = writeExternalImageFile("cancel_test.png", 120, 120)
        val extractor = ShareIntentExtractor(fdInspector = externalInspector(imageFile.canonicalPath))
        val vm = ShareCaptureViewModel(
            engine = engine,
            appPreferences = prefs,
            syncCoordinator = sync,
            widgetRefreshTrigger = widgets,
            extractor = extractor,
            ioDispatcher = Dispatchers.Unconfined,
        )

        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "image/png"
            putExtra(Intent.EXTRA_STREAM, Uri.fromFile(imageFile))
            putExtra(Intent.EXTRA_TEXT, "Do not persist this")
        }

        vm.initialize(app, intent)

        // Before save: nothing written to SQLite!
        assertEquals(0, engine.listDecks().size)
        assertEquals(0, engine.listCards(null).size)
        assertEquals(1uL, engine.getStorageSummary().assetCount)

        vm.cancel()

        // After cancel: still zero cards/decks, existing draft asset untouched, sweep NEVER called.
        assertEquals(0, engine.sweepOrphanAssetsCalls)
        assertEquals(0, engine.listDecks().size)
        assertEquals(0, engine.listCards(null).size)
        assertEquals(existingDraftHash, engine.getAsset(existingDraftHash)?.hash)
        assertEquals(0, widgets.refreshCount)
    }

    @Test
    fun viewModel_saveAutoCreatesInboxWhenEmptyAndPersistsAssetsAndTriggersWidgetRefresh() = runTest {
        val engine = FakeRemEngine()
        val prefs = InMemoryAppPreferencesStore()
        val sync = NoOpSyncCoordinator()
        val widgets = NoOpWidgetRefreshTrigger()

        val imageFile = writeExternalImageFile("capture_save.png", 320, 200)
        val extractor = ShareIntentExtractor(fdInspector = externalInspector(imageFile.canonicalPath))
        val vm = ShareCaptureViewModel(
            engine = engine,
            appPreferences = prefs,
            syncCoordinator = sync,
            widgetRefreshTrigger = widgets,
            extractor = extractor,
            ioDispatcher = Dispatchers.Unconfined,
            clock = { 5_000L },
        )

        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "image/png"
            putExtra(Intent.EXTRA_STREAM, Uri.fromFile(imageFile))
            putExtra(Intent.EXTRA_SUBJECT, "Neuron Structure")
            putExtra(Intent.EXTRA_TEXT, "https://en.wikipedia.org/wiki/Neuron")
        }

        vm.initialize(app, intent)
        assertTrue(vm.uiState.value.canSave)
        assertNull(vm.uiState.value.selectedDeckId)

        vm.updateBack("Axon + dendrites")
        vm.updateImagePlacement(ShareImagePlacement.Back)

        val result = vm.save()
        assertTrue(result.isSuccess)

        val decks = engine.listDecks()
        assertEquals(1, decks.size)
        assertEquals("Inbox", decks[0].name)
        assertEquals(decks[0].id, prefs.preferences.value.lastSelectedDeckId)

        val cards = engine.listCards(decks[0].id)
        assertEquals(1, cards.size)
        assertEquals("Neuron Structure", cards[0].front)
        assertTrue(cards[0].back.contains("Axon + dendrites"))
        assertTrue(cards[0].back.contains("![capture_save](asset:"))
        assertTrue(cards[0].back.contains("Source: [en.wikipedia.org](https://en.wikipedia.org/wiki/Neuron)"))
        assertEquals(1, cards[0].assetHashes.size)
        assertFalse(engine.getAsset(cards[0].assetHashes[0]) == null)

        assertEquals(1L, sync.dataVersion.value)
        assertEquals(1, widgets.refreshCount)
        assertEquals(0, engine.sweepOrphanAssetsCalls)
    }
}
