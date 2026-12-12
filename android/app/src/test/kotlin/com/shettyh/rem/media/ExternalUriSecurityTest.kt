package com.shettyh.rem.media

import android.net.Uri
import android.os.ParcelFileDescriptor
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File
import java.io.FileDescriptor

@RunWith(RobolectricTestRunner::class)
class ExternalUriSecurityTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun rejectsUnsupportedSchemes() {
        assertFalse(ExternalUriSecurity.validateScheme(Uri.parse("https://evil.example/deck.apkg")).isAllowed)
        assertFalse(ExternalUriSecurity.validateScheme(Uri.parse("javascript:alert(1)")).isAllowed)
        assertFalse(ExternalUriSecurity.validateScheme(Uri.parse("data:application/octet-stream;base64,AA==")).isAllowed)
        assertTrue(ExternalUriSecurity.validateScheme(Uri.parse("content://com.android.providers.downloads.documents/document/1")).isAllowed)
        assertTrue(ExternalUriSecurity.validateScheme(Uri.parse("file:///storage/emulated/0/Download/deck.apkg")).isAllowed)
    }

    @Test
    fun rejectsOpenedFdOwnedByAppUid() {
        val sampleFile = tempFolder.newFile("sample.apkg").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        val appDataDir = tempFolder.newFolder("data_dir")
        val pfd = ParcelFileDescriptor.open(sampleFile, ParcelFileDescriptor.MODE_READ_ONLY)

        pfd.use { opened ->
            val inspector = object : FdInspector {
                override fun statUid(fd: FileDescriptor): Int = 10234
                override fun readlinkFd(fdInt: Int): String = "/storage/emulated/0/Download/sample.apkg"
            }
            val result = ExternalUriSecurity.validateOpenedFileDescriptor(
                pfd = opened,
                myUid = 10234,
                privateRoots = listOf(appDataDir),
                inspector = inspector,
            )
            assertFalse("Files owned by app UID must be rejected", result.isAllowed)
        }
    }

    @Test
    fun rejectsOpenedFdResolvingInsideDataDirOrDeviceProtectedDir() {
        val sampleFile = tempFolder.newFile("sample2.apkg").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        val appDataDir = tempFolder.newFolder("app_data")
        val deviceProtectedDir = tempFolder.newFolder("app_de_data")
        val dbFile = File(File(appDataDir, "files/rem"), "rem.sqlite")
        val deFile = File(deviceProtectedDir, "shared_prefs/secret.xml")
        val pfd = ParcelFileDescriptor.open(sampleFile, ParcelFileDescriptor.MODE_READ_ONLY)

        pfd.use { opened ->
            val insideDataInspector = object : FdInspector {
                override fun statUid(fd: FileDescriptor): Int = 10001
                override fun readlinkFd(fdInt: Int): String = dbFile.absolutePath
            }
            val res1 = ExternalUriSecurity.validateOpenedFileDescriptor(
                pfd = opened,
                myUid = 10234,
                privateRoots = listOf(appDataDir, deviceProtectedDir),
                inspector = insideDataInspector,
            )
            assertFalse("FD resolving inside dataDir must be rejected", res1.isAllowed)

            val insideDeInspector = object : FdInspector {
                override fun statUid(fd: FileDescriptor): Int = 10001
                override fun readlinkFd(fdInt: Int): String = deFile.absolutePath
            }
            val res2 = ExternalUriSecurity.validateOpenedFileDescriptor(
                pfd = opened,
                myUid = 10234,
                privateRoots = listOf(appDataDir, deviceProtectedDir),
                inspector = insideDeInspector,
            )
            assertFalse("FD resolving inside deviceProtectedDataDir must be rejected", res2.isAllowed)

            // Traversal via ".." into dataDir must also be rejected via canonicalization
            val traversalInspector = object : FdInspector {
                override fun statUid(fd: FileDescriptor): Int = 10001
                override fun readlinkFd(fdInt: Int): String =
                    "${appDataDir.parentFile!!.absolutePath}/other/../${appDataDir.name}/files/rem/rem.sqlite"
            }
            val res3 = ExternalUriSecurity.validateOpenedFileDescriptor(
                pfd = opened,
                myUid = 10234,
                privateRoots = listOf(appDataDir, deviceProtectedDir),
                inspector = traversalInspector,
            )
            assertFalse("Path traversal into dataDir must be rejected", res3.isAllowed)

            // Unlinked file inside private storage with Linux " (deleted)" suffix must also be rejected
            val deletedInspector = object : FdInspector {
                override fun statUid(fd: FileDescriptor): Int = 10001
                override fun readlinkFd(fdInt: Int): String = "${dbFile.absolutePath} (deleted)"
            }
            val res4 = ExternalUriSecurity.validateOpenedFileDescriptor(
                pfd = opened,
                myUid = 10234,
                privateRoots = listOf(appDataDir, deviceProtectedDir),
                inspector = deletedInspector,
            )
            assertFalse("Deleted FD inside private storage must be rejected", res4.isAllowed)
        }
    }

    @Test
    fun allowsLegitimateExternalContentFd() {
        val sampleFile = tempFolder.newFile("external.apkg").apply { writeBytes(byteArrayOf(0x50, 0x4B, 0x03, 0x04)) }
        val appDataDir = tempFolder.newFolder("app_data_allowed")
        val pfd = ParcelFileDescriptor.open(sampleFile, ParcelFileDescriptor.MODE_READ_ONLY)

        pfd.use { opened ->
            val externalInspector = object : FdInspector {
                override fun statUid(fd: FileDescriptor): Int = 10199 // MediaProvider / Drive UID
                override fun readlinkFd(fdInt: Int): String = "/storage/emulated/0/Download/external.apkg"
            }
            val result = ExternalUriSecurity.validateOpenedFileDescriptor(
                pfd = opened,
                myUid = 10234,
                privateRoots = listOf(appDataDir),
                inspector = externalInspector,
            )
            assertTrue("External file with foreign UID outside private dirs must be allowed", result.isAllowed)
        }
    }
}
