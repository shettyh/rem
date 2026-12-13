package com.shettyh.rem.ffi

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import androidx.datastore.core.DataStore
import androidx.datastore.core.handlers.ReplaceFileCorruptionHandler
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStoreFile
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import uniffi.rem_ffi.FfiCredentialStore
import uniffi.rem_ffi.RemFfiException
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

@Serializable
data class PendingOAuthState(
    val serverUrl: String,
    val state: String,
    val pkceVerifier: String,
    val expiresAtMs: Long,
)

interface PendingOAuthStore {
    fun savePendingOAuth(pending: PendingOAuthState)
    fun loadPendingOAuth(nowMs: Long = System.currentTimeMillis()): PendingOAuthState?
    fun clearPendingOAuth()
}

/**
 * Abstraction over AES-256-GCM key storage so production uses Android Keystore while
 * host JVM unit tests can exercise encryption, corruption recovery, and key rotation
 * deterministically.
 */
interface KeyCipher {
    fun encrypt(plaintext: ByteArray): ByteArray
    fun decrypt(ciphertext: ByteArray): ByteArray
    fun resetKey()
}

/**
 * Android Keystore AES-256-GCM cipher (12-byte IV prepended to ciphertext + 128-bit GCM tag).
 */
class AndroidKeyStoreCipher(
    private val keyAlias: String = DEFAULT_KEY_ALIAS,
) : KeyCipher {
    private val lock = Any()

    override fun encrypt(plaintext: ByteArray): ByteArray = synchronized(lock) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        try {
            cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecretKey())
        } catch (e: KeyPermanentlyInvalidatedException) {
            resetKeyLocked()
            cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecretKey())
        }
        val iv = cipher.iv
        val encrypted = cipher.doFinal(plaintext)
        ByteArray(1 + iv.size + encrypted.size).apply {
            this[0] = iv.size.toByte()
            System.arraycopy(iv, 0, this, 1, iv.size)
            System.arraycopy(encrypted, 0, this, 1 + iv.size, encrypted.size)
        }
    }

    override fun decrypt(ciphertext: ByteArray): ByteArray = synchronized(lock) {
        if (ciphertext.size < 1 + GCM_IV_LENGTH_BYTES + 16) {
            throw GeneralSecurityException("Truncated credential payload")
        }
        val ivLength = ciphertext[0].toInt() and 0xFF
        if (ivLength != GCM_IV_LENGTH_BYTES || ciphertext.size <= 1 + ivLength) {
            throw GeneralSecurityException("Invalid GCM IV length: $ivLength")
        }
        val iv = ciphertext.copyOfRange(1, 1 + ivLength)
        val body = ciphertext.copyOfRange(1 + ivLength, ciphertext.size)
        val key = getExistingSecretKey()
            ?: throw GeneralSecurityException("Credential master key missing")
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_LENGTH_BITS, iv))
        cipher.doFinal(body)
    }

    override fun resetKey() = synchronized(lock) {
        resetKeyLocked()
    }

    private fun loadKeyStore(): KeyStore =
        KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }

    private fun getExistingSecretKey(): SecretKey? {
        val keyStore = loadKeyStore()
        return (keyStore.getEntry(keyAlias, null) as? KeyStore.SecretKeyEntry)?.secretKey
    }

    private fun getOrCreateSecretKey(): SecretKey {
        getExistingSecretKey()?.let { return it }
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    private fun resetKeyLocked() {
        runCatching {
            val keyStore = loadKeyStore()
            if (keyStore.containsAlias(keyAlias)) {
                keyStore.deleteEntry(keyAlias)
            }
        }
    }

    companion object {
        const val DEFAULT_KEY_ALIAS = "com.shettyh.rem.credential_master_key"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_IV_LENGTH_BYTES = 12
        private const val GCM_TAG_LENGTH_BITS = 128
    }
}

/**
 * Software AES-256-GCM cipher intended for host-JVM unit tests where AndroidKeyStore is unavailable.
 */
class SoftwareAesGcmCipher(
    initialKey: ByteArray? = null,
) : KeyCipher {
    private val random = SecureRandom()
    private val lock = Any()
    private var secretKey: SecretKey = initialKey?.let { SecretKeySpec(it, "AES") } ?: generateKey()

    override fun encrypt(plaintext: ByteArray): ByteArray = synchronized(lock) {
        val iv = ByteArray(12).also { random.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey, GCMParameterSpec(128, iv))
        val encrypted = cipher.doFinal(plaintext)
        ByteArray(1 + iv.size + encrypted.size).apply {
            this[0] = iv.size.toByte()
            System.arraycopy(iv, 0, this, 1, iv.size)
            System.arraycopy(encrypted, 0, this, 1 + iv.size, encrypted.size)
        }
    }

    override fun decrypt(ciphertext: ByteArray): ByteArray = synchronized(lock) {
        if (ciphertext.size < 1 + 12 + 16) {
            throw GeneralSecurityException("Truncated credential payload")
        }
        val ivLength = ciphertext[0].toInt() and 0xFF
        if (ivLength != 12 || ciphertext.size <= 1 + ivLength) {
            throw GeneralSecurityException("Invalid GCM IV length: $ivLength")
        }
        val iv = ciphertext.copyOfRange(1, 1 + ivLength)
        val body = ciphertext.copyOfRange(1 + ivLength, ciphertext.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(128, iv))
        cipher.doFinal(body)
    }

    override fun resetKey() = synchronized(lock) {
        secretKey = generateKey()
    }

    private fun generateKey(): SecretKey {
        val bytes = ByteArray(32).also { random.nextBytes(it) }
        return SecretKeySpec(bytes, "AES")
    }
}

/**
 * Android Keystore + Jetpack DataStore implementation of [FfiCredentialStore] and
 * [PendingOAuthStore].
 *
 * Stored under `filesDir/datastore/rem_credentials.preferences_pb` so the non-glob
 * `domain="file" path="datastore"` exclusion in `backup_rules.xml` and
 * `data_extraction_rules.xml` keeps encrypted secrets out of cloud backup and device transfer.
 *
 * Corrupted ciphertexts or invalidated Keystore keys are purged gracefully (returning `null`
 * on load and regenerating the master key on save) so the user is cleanly prompted to sign in
 * rather than crashing.
 */
class AndroidCredentialStore private constructor(
    private val dataStore: DataStore<Preferences>,
    private val cipher: KeyCipher,
) : FfiCredentialStore, PendingOAuthStore {

    constructor(
        context: Context,
        cipher: KeyCipher = AndroidKeyStoreCipher(),
    ) : this(
        dataStore = createDataStore((context.applicationContext ?: context).preferencesDataStoreFile(DATASTORE_NAME)),
        cipher = cipher,
    )

    companion object {
        const val DATASTORE_NAME = "rem_credentials"
        const val DEFAULT_OAUTH_TTL_MS = 10L * 60L * 1000L
        private const val PENDING_OAUTH_KEY_NAME = "pending_oauth_pkce"

        private val json = Json {
            ignoreUnknownKeys = true
            encodeDefaults = true
        }

        fun createForFile(
            file: File,
            cipher: KeyCipher = SoftwareAesGcmCipher(),
        ): AndroidCredentialStore = AndroidCredentialStore(
            dataStore = createDataStore(file),
            cipher = cipher,
        )

        private fun createDataStore(file: File): DataStore<Preferences> =
            PreferenceDataStoreFactory.create(
                corruptionHandler = ReplaceFileCorruptionHandler { emptyPreferences() },
                produceFile = { file },
            )

        internal fun credentialPreferenceKey(serverUrl: String, accountId: String): Preferences.Key<String> {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest("$serverUrl\u0000$accountId".toByteArray(Charsets.UTF_8))
                .joinToString(separator = "") { "%02x".format(it) }
            return stringPreferencesKey("cred_$digest")
        }
    }

    override fun load(serverUrl: String, accountId: String): String? {
        val key = credentialPreferenceKey(serverUrl, accountId)
        return runBlocking { readDecrypted(key) }
    }

    override fun save(serverUrl: String, accountId: String, secretJson: String) {
        val key = credentialPreferenceKey(serverUrl, accountId)
        try {
            runBlocking { writeEncrypted(key, secretJson) }
        } catch (e: Exception) {
            throw RemFfiException.CredentialStore("Failed to persist credentials: ${e.message}")
        }
    }

    override fun delete(serverUrl: String, accountId: String) {
        val key = credentialPreferenceKey(serverUrl, accountId)
        runBlocking { removeKey(key) }
    }

    override fun savePendingOAuth(pending: PendingOAuthState) {
        val serialized = json.encodeToString(pending)
        runBlocking {
            writeEncrypted(stringPreferencesKey(PENDING_OAUTH_KEY_NAME), serialized)
        }
    }

    override fun loadPendingOAuth(nowMs: Long): PendingOAuthState? {
        val key = stringPreferencesKey(PENDING_OAUTH_KEY_NAME)
        val raw = runBlocking { readDecrypted(key) } ?: return null
        val parsed = runCatching { json.decodeFromString<PendingOAuthState>(raw) }.getOrNull()
        if (parsed == null || nowMs >= parsed.expiresAtMs) {
            runBlocking { removeKey(key) }
            return null
        }
        return parsed
    }

    override fun clearPendingOAuth() {
        runBlocking { removeKey(stringPreferencesKey(PENDING_OAUTH_KEY_NAME)) }
    }

    private suspend fun readDecrypted(key: Preferences.Key<String>): String? {
        val encoded = dataStore.data
            .catch { err ->
                if (err is IOException) emit(emptyPreferences()) else throw err
            }
            .first()[key] ?: return null

        return try {
            val rawBytes = Base64.getDecoder().decode(encoded)
            val plaintext = cipher.decrypt(rawBytes)
            plaintext.toString(Charsets.UTF_8)
        } catch (_: Exception) {
            // Corrupted ciphertext or invalidated Keystore key — purge entry and recover gracefully.
            removeKey(key)
            null
        }
    }

    private suspend fun writeEncrypted(key: Preferences.Key<String>, plaintext: String) {
        val bytes = plaintext.toByteArray(Charsets.UTF_8)
        val encrypted = try {
            cipher.encrypt(bytes)
        } catch (_: GeneralSecurityException) {
            cipher.resetKey()
            cipher.encrypt(bytes)
        }
        val encoded = Base64.getEncoder().encodeToString(encrypted)
        dataStore.edit { prefs ->
            prefs[key] = encoded
        }
    }

    private suspend fun removeKey(key: Preferences.Key<String>) {
        dataStore.edit { prefs ->
            prefs.remove(key)
        }
    }
}
