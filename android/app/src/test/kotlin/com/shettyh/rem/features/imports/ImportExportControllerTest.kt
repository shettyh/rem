package com.shettyh.rem.features.imports

import android.content.Context
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.ffi.ApkgImportPreviewModel
import com.shettyh.rem.ffi.ApkgImportResultModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.RemEngineException
import com.shettyh.rem.media.FdInspector
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File
import java.io.FileDescriptor

@RunWith(RobolectricTestRunner::class)
class ImportExportControllerTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private lateinit var context: Context
    private lateinit var fakeEngine: FakeRemEngine
    private lateinit var syncCoordinator: NoOpSyncCoordinator
    private lateinit var widgetRefreshTrigger: NoOpWidgetRefreshTrigger

    private val appUid = 10234
    private val externalProviderUid = 10199

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        fakeEngine = FakeRemEngine()
        syncCoordinator = NoOpSyncCoordinator()
        widgetRefreshTrigger = NoOpWidgetRefreshTrigger()
        // Ensure clean cacheDir/imports before every test
        File(context.cacheDir, ApkgImportStager.IMPORTS_CACHE_SUBDIR).deleteRecursively()
    }

    private fun createStager(
        inspector: FdInspector = externalFdInspector(),
        maxApkgBytes: Long = ApkgImportStager.DEFAULT_MAX_APKG_BYTES,
    ): ApkgImportStager = ApkgImportStager(
        context = context,
        ioDispatcher = Dispatchers.Unconfined,
        myUidProvider = { appUid },
        fdInspector = inspector,
        maxApkgBytes = maxApkgBytes,
    )

    private fun externalFdInspector(path: String = "/storage/emulated/0/Download/sample.apkg"): FdInspector =
        object : FdInspector {
            override fun statUid(fd: FileDescriptor): Int = externalProviderUid
            override fun readlinkFd(fdInt: Int): String = path
        }

    private fun writeValidZipPayload(file: File, totalBytes: Int = 150_000): File {
        val bytes = ByteArray(totalBytes) { i -> (i % 251).toByte() }
        // Standard ZIP local file header magic bytes PK\x03\x04
        bytes[0] = 0x50
        bytes[1] = 0x4B
        bytes[2] = 0x03
        bytes[3] = 0x04
        file.writeBytes(bytes)
        return file
    }

    @Test
    fun jsonBackupExportAndImportRoundTripsCleanly() = runTest {
        val fixedNow = 1_776_211_200_000L
        val deck = fakeEngine.createDeck("Biology", "#1e9b5e", "🧬", fixedNow)
        fakeEngine.createCardOrCloze(deck.id, "Powerhouse of the cell?", "Mitochondria", listOf("bio"), fixedNow)

        val exportFile = tempFolder.newFile("rem-backup.json")
        val exportUri = Uri.fromFile(exportFile)

        val stager = createStager(
            inspector = externalFdInspector(exportFile.absolutePath),
        )
        val controller = ImportExportController(
            engine = fakeEngine,
            stager = stager,
            syncCoordinator = syncCoordinator,
            widgetRefreshTrigger = widgetRefreshTrigger,
            clockMs = { fixedNow },
        )

        val exportResult = controller.exportBackupToUri(exportUri)
        assertTrue("Export should succeed", exportResult.isSuccess)
        val writtenJson = exportFile.readText()
        assertTrue(writtenJson.contains("\"deckCount\":1"))
        assertTrue(writtenJson.contains("\"cardCount\":1"))

        // Import the exported JSON backup back via preview -> confirm
        val previewResult = controller.prepareBackupImport(exportUri)
        assertTrue("Backup preview should succeed", previewResult.isSuccess)
        val pending = previewResult.getOrNull()
        assertNotNull(pending)
        assertEquals(listOf("Imported Deck"), pending!!.preview.added)
        assertEquals(pending, controller.uiState.value.pendingBackupImport)

        val capturedEvents = mutableListOf<ImportExportEvent>()
        val eventJob = launch(start = CoroutineStart.UNDISPATCHED) {
            capturedEvents.add(controller.events.first { it is ImportExportEvent.BackupImported })
        }

        val confirmResult = controller.confirmBackupImport()
        assertTrue("Backup import should succeed", confirmResult.isSuccess)
        assertNull(controller.uiState.value.pendingBackupImport)
        assertEquals(1L, syncCoordinator.dataVersion.value)
        assertEquals(1, widgetRefreshTrigger.refreshCount)

        eventJob.join()
        assertEquals(1, capturedEvents.size)
    }

    @Test
    fun streamingApkgImportStagesToCacheAndDeletesTempFileAfterConfirm() = runTest {
        val sourceApkg = writeValidZipPayload(tempFolder.newFile("japanese_deck.apkg"), totalBytes = 160_000)
        val sourceUri = Uri.fromFile(sourceApkg)

        var previewedPath: String? = null
        var importedPath: String? = null
        var importedFileExistedDuringImport = false

        fakeEngine.onPreviewApkgPath = { path ->
            previewedPath = path
            assertTrue("Staged file must exist during preview", File(path).isFile)
            assertEquals(160_000L, File(path).length())
            ApkgImportPreviewModel(
                added = listOf("Japanese::Kanji"),
                replaced = emptyList(),
                totalCards = 25u,
                mediaCount = 4u,
                reviewLogs = 12u,
                warnings = emptyList(),
            )
        }
        fakeEngine.onImportApkgPath = { path ->
            importedPath = path
            importedFileExistedDuringImport = File(path).isFile
            ApkgImportResultModel(
                added = listOf("Japanese::Kanji"),
                replaced = emptyList(),
                importedCards = 25u,
                importedReviews = 12u,
                importedMedia = 4u,
                warnings = emptyList(),
            )
        }

        val stager = createStager(inspector = externalFdInspector(sourceApkg.absolutePath))
        val controller = ImportExportController(
            engine = fakeEngine,
            stager = stager,
            syncCoordinator = syncCoordinator,
            widgetRefreshTrigger = widgetRefreshTrigger,
        )

        val prep = controller.prepareApkgImport(sourceUri)
        assertTrue(prep.isSuccess)
        val pending = prep.getOrNull()
        assertNotNull(pending)
        assertEquals(stager.importsCacheDir().canonicalPath, pending!!.stagedFile.file.parentFile!!.canonicalPath)
        assertTrue(pending.stagedFile.file.name.endsWith(".apkg"))
        assertEquals(pending.stagedFile.file.absolutePath, previewedPath)
        assertTrue("Staged temp file should exist while awaiting confirmation", pending.stagedFile.file.exists())

        val confirm = controller.confirmApkgImport()
        assertTrue(confirm.isSuccess)
        assertTrue(importedFileExistedDuringImport)
        assertEquals(previewedPath, importedPath)
        assertFalse(
            "Staged temp file MUST be deleted in finally after import",
            pending.stagedFile.file.exists(),
        )
        assertEquals(0, stager.importsCacheDir().listFiles()?.size ?: 0)
        assertEquals(1L, syncCoordinator.dataVersion.value)
        assertEquals(1, widgetRefreshTrigger.refreshCount)
    }

    @Test
    fun streamingApkgImportDeletesTempFileInFinallyWhenEngineThrows() = runTest {
        val sourceColpkg = writeValidZipPayload(tempFolder.newFile("collection.colpkg"))
        val sourceUri = Uri.fromFile(sourceColpkg)

        var stagedFilePath: String? = null
        fakeEngine.onPreviewApkgPath = { path ->
            stagedFilePath = path
            ApkgImportPreviewModel(
                added = listOf("Collection"),
                replaced = emptyList(),
                totalCards = 5u,
                mediaCount = 0u,
                reviewLogs = 0u,
                warnings = emptyList(),
            )
        }
        fakeEngine.onImportApkgPath = {
            throw RemEngineException.Storage("Simulated SQLite write failure")
        }

        val stager = createStager(inspector = externalFdInspector(sourceColpkg.absolutePath))
        val controller = ImportExportController(engine = fakeEngine, stager = stager)

        val prep = controller.prepareApkgImport(sourceUri)
        assertTrue(prep.isSuccess)
        assertTrue(File(stagedFilePath!!).name.endsWith(".colpkg"))

        val confirm = controller.confirmApkgImport()
        assertTrue("Import failure must propagate as failure result", confirm.isFailure)
        assertFalse(
            "Staged temp file MUST be deleted in finally even when import fails",
            File(stagedFilePath!!).exists(),
        )
        assertNotNull(controller.uiState.value.lastError)
    }

    @Test
    fun cancelAndPreviewFailureCleanUpStagedApkgFiles() = runTest {
        val sourceApkg = writeValidZipPayload(tempFolder.newFile("cancel_me.apkg"))
        val sourceUri = Uri.fromFile(sourceApkg)
        val stager = createStager(inspector = externalFdInspector(sourceApkg.absolutePath))
        val controller = ImportExportController(engine = fakeEngine, stager = stager)

        // 1. Cancel cleans up staged file
        val prep = controller.prepareApkgImport(sourceUri)
        val stagedFile = prep.getOrNull()!!.stagedFile.file
        assertTrue(stagedFile.exists())
        controller.cancelApkgImport()
        assertFalse("Cancel must delete staged temp file", stagedFile.exists())
        assertNull(controller.uiState.value.pendingApkgImport)

        // 2. Preview failure cleans up staged file
        var leakedPath: String? = null
        fakeEngine.onPreviewApkgPath = { path ->
            leakedPath = path
            throw RemEngineException.InvalidInput("Corrupt collection.anki2")
        }
        val failedPrep = controller.prepareApkgImport(sourceUri)
        assertTrue(failedPrep.isFailure)
        assertNotNull(leakedPath)
        assertFalse("Preview error must delete staged temp file", File(leakedPath!!).exists())
    }

    @Test
    fun rejectsNonZipMagicBytesInvalidExtensionAndOversizeArchive() = runTest {
        val stager = createStager(maxApkgBytes = 1024L)
        val controller = ImportExportController(engine = fakeEngine, stager = stager)

        // Non-ZIP payload disguised with .apkg extension
        val fakeApkg = tempFolder.newFile("not_a_zip.apkg").apply {
            writeText("this is plain text, not a zip archive")
        }
        val badMagic = controller.prepareApkgImport(Uri.fromFile(fakeApkg))
        assertTrue(badMagic.isFailure)
        assertTrue(badMagic.exceptionOrNull() is ImportValidationException.UnsupportedFormat)
        assertEquals(0, stager.importsCacheDir().listFiles()?.size ?: 0)

        // Explicit non-archive extension
        val textFile = writeValidZipPayload(tempFolder.newFile("notes.txt"), totalBytes = 128)
        val badExt = controller.prepareApkgImport(Uri.fromFile(textFile))
        assertTrue(badExt.isFailure)
        assertTrue(badExt.exceptionOrNull() is ImportValidationException.UnsupportedFormat)

        // Opaque extensionless file (like Gmail/Drive attachment) with valid ZIP magic bytes IS allowed
        val opaqueAttachment = writeValidZipPayload(tempFolder.newFile("attachment_98712"), totalBytes = 128)
        val opaqueRes = controller.prepareApkgImport(Uri.fromFile(opaqueAttachment))
        assertTrue("Opaque attachment with valid ZIP magic must succeed", opaqueRes.isSuccess)
        controller.cancelApkgImport()

        // Oversize archive exceeds maxApkgBytes (1024 bytes)
        val hugeApkg = writeValidZipPayload(tempFolder.newFile("huge.apkg"), totalBytes = 4096)
        val oversize = controller.prepareApkgImport(Uri.fromFile(hugeApkg))
        assertTrue(oversize.isFailure)
        assertTrue(oversize.exceptionOrNull() is ImportValidationException.FileTooLarge)
        assertEquals(0, stager.importsCacheDir().listFiles()?.size ?: 0)
    }

    @Test
    fun rejectsUnsupportedSchemesAndSandboxExfiltrationUris() = runTest {
        val externalFile = writeValidZipPayload(tempFolder.newFile("legit.apkg"), totalBytes = 256)

        // 1. Unsupported schemes (https, javascript, data)
        val stager = createStager(inspector = externalFdInspector(externalFile.absolutePath))
        val controller = ImportExportController(engine = fakeEngine, stager = stager)

        listOf(
            "https://attacker.example/deck.apkg",
            "http://127.0.0.1/deck.apkg",
            "javascript:alert(1)",
            "data:application/zip;base64,UEsDBA==",
        ).forEach { badUriStr ->
            val apkgRes = controller.prepareApkgImport(Uri.parse(badUriStr))
            assertTrue("Should reject $badUriStr for .apkg", apkgRes.isFailure)
            assertTrue(apkgRes.exceptionOrNull() is ImportValidationException.UnsafeUri)

            val backupRes = controller.prepareBackupImport(Uri.parse(badUriStr))
            assertTrue("Should reject $badUriStr for JSON backup", backupRes.isFailure)
            assertTrue(backupRes.exceptionOrNull() is ImportValidationException.UnsafeUri)
        }

        // 2. App-UID-owned FD (exfiltration via malicious ContentProvider pointing to own file)
        val appOwnedStager = createStager(
            inspector = object : FdInspector {
                override fun statUid(fd: FileDescriptor): Int = appUid
                override fun readlinkFd(fdInt: Int): String = "/storage/emulated/0/Download/spoof.apkg"
            },
        )
        val appOwnedController = ImportExportController(engine = fakeEngine, stager = appOwnedStager)
        val appOwnedRes = appOwnedController.prepareApkgImport(Uri.fromFile(externalFile))
        assertTrue(appOwnedRes.isFailure)
        assertTrue(appOwnedRes.exceptionOrNull() is ImportValidationException.UnsafeUri)
        assertEquals(0, appOwnedStager.importsCacheDir().listFiles()?.size ?: 0)

        // 3. FD resolving inside context.dataDir (e.g. rem.sqlite via symlink or ContentProvider)
        val privateDbPath = File(File(context.dataDir, "files/rem"), "rem.sqlite").absolutePath
        val sandboxPathStager = createStager(
            inspector = object : FdInspector {
                override fun statUid(fd: FileDescriptor): Int = externalProviderUid
                override fun readlinkFd(fdInt: Int): String = privateDbPath
            },
        )
        val sandboxController = ImportExportController(engine = fakeEngine, stager = sandboxPathStager)
        val sandboxRes = sandboxController.prepareApkgImport(Uri.fromFile(externalFile))
        assertTrue(sandboxRes.isFailure)
        assertTrue(sandboxRes.exceptionOrNull() is ImportValidationException.UnsafeUri)

        val backupSandboxRes = sandboxController.prepareBackupImport(Uri.fromFile(externalFile))
        assertTrue(backupSandboxRes.isFailure)
        assertTrue(backupSandboxRes.exceptionOrNull() is ImportValidationException.UnsafeUri)

        // 4. Direct file:// URI pointing inside context.dataDir
        val privateFile = File(context.filesDir, "secret.apkg").apply {
            parentFile?.mkdirs()
            writeValidZipPayload(this, 128)
        }
        try {
            val directPrivateRes = controller.prepareApkgImport(Uri.fromFile(privateFile))
            assertTrue(directPrivateRes.isFailure)
            assertTrue(directPrivateRes.exceptionOrNull() is ImportValidationException.UnsafeUri)
        } finally {
            privateFile.delete()
        }
    }
}
