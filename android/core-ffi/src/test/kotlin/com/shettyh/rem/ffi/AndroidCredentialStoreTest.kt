package com.shettyh.rem.ffi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.GeneralSecurityException

class AndroidCredentialStoreTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun saveLoadDeleteRoundTripEncryptsOnDisk() {
        val file = File(tempFolder.newFolder("ds1"), "rem_credentials.preferences_pb")
        val cipher = SoftwareAesGcmCipher()
        val store = AndroidCredentialStore.createForFile(file, cipher)

        val secret = """{"access_token":"top-secret-token-123","refresh_token":"refresh-456"}"""
        store.save("https://rem-sync.shettyh.fyi", "acct_1", secret)

        val loaded = store.load("https://rem-sync.shettyh.fyi", "acct_1")
        assertEquals(secret, loaded)

        val rawBytes = file.readBytes().toString(Charsets.ISO_8859_1)
        assertFalse("Secret must be encrypted on disk", rawBytes.contains("top-secret-token-123"))

        store.delete("https://rem-sync.shettyh.fyi", "acct_1")
        assertNull(store.load("https://rem-sync.shettyh.fyi", "acct_1"))
    }

    @Test
    fun keyInvalidationRecoversGracefullyOnLoadAndSave() {
        val file = File(tempFolder.newFolder("ds2"), "rem_credentials.preferences_pb")
        val cipher = SoftwareAesGcmCipher()
        val store = AndroidCredentialStore.createForFile(file, cipher)

        store.save("https://rem-sync.shettyh.fyi", "acct_2", """{"access_token":"old"}""")
        // Simulate Android Keystore key invalidation (e.g., lock screen change or backup restore).
        cipher.resetKey()

        assertNull("Invalidated ciphertext must return null without crashing", store.load("https://rem-sync.shettyh.fyi", "acct_2"))

        // Subsequent save with fresh key must succeed.
        store.save("https://rem-sync.shettyh.fyi", "acct_2", """{"access_token":"new"}""")
        assertEquals("""{"access_token":"new"}""", store.load("https://rem-sync.shettyh.fyi", "acct_2"))
    }

    @Test
    fun corruptedCiphertextRecoversGracefully() {
        val file = File(tempFolder.newFolder("ds3"), "rem_credentials.preferences_pb")
        val failingCipher = object : KeyCipher {
            private val delegate = SoftwareAesGcmCipher()
            var failNextDecrypt = false

            override fun encrypt(plaintext: ByteArray): ByteArray = delegate.encrypt(plaintext)
            override fun decrypt(ciphertext: ByteArray): ByteArray {
                if (failNextDecrypt) {
                    failNextDecrypt = false
                    throw GeneralSecurityException("AEADBadTagException simulated")
                }
                return delegate.decrypt(ciphertext)
            }

            override fun resetKey() = delegate.resetKey()
        }

        val store = AndroidCredentialStore.createForFile(file, failingCipher)
        store.save("https://example.com", "acct_3", """{"token":"abc"}""")
        failingCipher.failNextDecrypt = true

        assertNull(store.load("https://example.com", "acct_3"))
        // Entry was purged so even without failure it stays absent until re-saved.
        assertNull(store.load("https://example.com", "acct_3"))
    }

    @Test
    fun pendingOAuthStatePersistsAndRespectsTtl() {
        val file = File(tempFolder.newFolder("ds4"), "rem_credentials.preferences_pb")
        val store = AndroidCredentialStore.createForFile(file, SoftwareAesGcmCipher())

        val now = 1_700_000_000_000L
        val pending = PendingOAuthState(
            serverUrl = "https://rem-sync.shettyh.fyi",
            state = "csrf-state-123",
            pkceVerifier = "pkce-verifier-xyz",
            expiresAtMs = now + AndroidCredentialStore.DEFAULT_OAUTH_TTL_MS,
        )
        store.savePendingOAuth(pending)

        val valid = store.loadPendingOAuth(nowMs = now + 60_000L)
        assertNotNull(valid)
        assertEquals(pending, valid)

        // Expired after 10 minutes
        val expired = store.loadPendingOAuth(nowMs = now + AndroidCredentialStore.DEFAULT_OAUTH_TTL_MS + 1L)
        assertNull(expired)
        // Purged after expiration check
        assertNull(store.loadPendingOAuth(nowMs = now))

        store.savePendingOAuth(pending)
        store.clearPendingOAuth()
        assertNull(store.loadPendingOAuth(nowMs = now))
    }

    @Test
    fun encryptRetriesOnceAfterKeystoreSecurityException() {
        val file = File(tempFolder.newFolder("ds5"), "rem_credentials.preferences_pb")
        var resetCalls = 0
        val flakyCipher = object : KeyCipher {
            private val delegate = SoftwareAesGcmCipher()
            private var failedOnce = false

            override fun encrypt(plaintext: ByteArray): ByteArray {
                if (!failedOnce) {
                    failedOnce = true
                    throw GeneralSecurityException("KeyPermanentlyInvalidatedException simulated")
                }
                return delegate.encrypt(plaintext)
            }

            override fun decrypt(ciphertext: ByteArray): ByteArray = delegate.decrypt(ciphertext)
            override fun resetKey() {
                resetCalls++
                delegate.resetKey()
            }
        }

        val store = AndroidCredentialStore.createForFile(file, flakyCipher)
        store.save("https://rem-sync.shettyh.fyi", "acct_5", """{"ok":true}""")
        assertTrue(resetCalls == 1)
        assertEquals("""{"ok":true}""", store.load("https://rem-sync.shettyh.fyi", "acct_5"))
    }

    @Test
    fun corruptedDataStoreFileRecoversGracefully() {
        val file = File(tempFolder.newFolder("ds6"), "rem_credentials.preferences_pb")
        // Write invalid protobuf garbage directly to disk to simulate torn write / file corruption.
        file.writeBytes(byteArrayOf(0xFF.toByte(), 0x00, 0xFE.toByte(), 0x13, 0x37))

        val store = AndroidCredentialStore.createForFile(file, SoftwareAesGcmCipher())
        assertNull("Corrupted DataStore file must recover to null", store.load("https://rem-sync.shettyh.fyi", "acct_6"))

        store.save("https://rem-sync.shettyh.fyi", "acct_6", """{"recovered":true}""")
        assertEquals("""{"recovered":true}""", store.load("https://rem-sync.shettyh.fyi", "acct_6"))
    }
}
