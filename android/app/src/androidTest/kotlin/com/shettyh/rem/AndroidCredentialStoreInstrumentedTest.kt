package com.shettyh.rem

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.shettyh.rem.ffi.AndroidCredentialStore
import com.shettyh.rem.ffi.AndroidKeyStoreCipher
import com.shettyh.rem.ffi.PendingOAuthState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID

/**
 * On-device / API 35 emulator instrumented tests verifying real Android Keystore
 * (`AndroidKeyStoreCipher`) encryption, DataStore persistence, and graceful recovery from
 * Keystore key invalidation or corrupted DataStore bytes.
 */
@RunWith(AndroidJUnit4::class)
class AndroidCredentialStoreInstrumentedTest {

    @Test
    fun androidKeyStoreRoundTripAndKeyInvalidationRecovery() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val tempDir = File(context.cacheDir, "rem-cred-test-${UUID.randomUUID()}").apply { mkdirs() }
        val prefsFile = File(tempDir, "rem_credentials.preferences_pb")
        val keyAlias = "com.shettyh.rem.test_master_key_${UUID.randomUUID()}"
        val cipher = AndroidKeyStoreCipher(keyAlias = keyAlias)

        try {
            val store = AndroidCredentialStore.createForFile(file = prefsFile, cipher = cipher)
            val serverUrl = "https://rem-sync.shettyh.fyi"
            val accountId = "usr_keystore_test"
            val secretJson = """{"access_token":"at_123","refresh_token":"rt_456"}"""

            store.save(serverUrl, accountId, secretJson)
            assertEquals(secretJson, store.load(serverUrl, accountId))

            val pending = PendingOAuthState(
                serverUrl = serverUrl,
                state = "st_123",
                pkceVerifier = "verifier_abc",
                expiresAtMs = System.currentTimeMillis() + 60_000L,
            )
            store.savePendingOAuth(pending)
            val loadedPending = store.loadPendingOAuth()
            assertNotNull(loadedPending)
            assertEquals("st_123", loadedPending?.state)

            // Simulate Keystore master key invalidation / deletion (e.g., after restore or wipe).
            cipher.resetKey()

            // Must recover gracefully by purging the undecryptable entry and returning null.
            assertNull(store.load(serverUrl, accountId))
            assertNull(store.loadPendingOAuth())

            // Subsequent writes must transparently regenerate a fresh Keystore key and succeed.
            val recoveredJson = """{"access_token":"at_recovered"}"""
            store.save(serverUrl, accountId, recoveredJson)
            assertEquals(recoveredJson, store.load(serverUrl, accountId))

            store.delete(serverUrl, accountId)
            assertNull(store.load(serverUrl, accountId))
        } finally {
            cipher.resetKey()
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun corruptedDataStoreFileRecoversWithoutCrashing() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val tempDir = File(context.cacheDir, "rem-cred-corrupt-${UUID.randomUUID()}").apply { mkdirs() }
        val prefsFile = File(tempDir, "rem_credentials.preferences_pb")
        val keyAlias = "com.shettyh.rem.test_corrupt_key_${UUID.randomUUID()}"
        val cipher = AndroidKeyStoreCipher(keyAlias = keyAlias)

        try {
            // Write garbage protobuf bytes prior to opening DataStore.
            prefsFile.writeBytes(byteArrayOf(0xFF.toByte(), 0x00, 0xFE.toByte(), 0x7F, 0x42))

            val store = AndroidCredentialStore.createForFile(file = prefsFile, cipher = cipher)
            assertNull(store.load("https://rem-sync.shettyh.fyi", "usr_corrupt"))

            val secretJson = """{"access_token":"at_after_corruption"}"""
            store.save("https://rem-sync.shettyh.fyi", "usr_corrupt", secretJson)
            assertEquals(secretJson, store.load("https://rem-sync.shettyh.fyi", "usr_corrupt"))
        } finally {
            cipher.resetKey()
            tempDir.deleteRecursively()
        }
    }
}
