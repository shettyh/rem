package com.shettyh.rem

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.shettyh.rem.ffi.AndroidCredentialStore
import com.shettyh.rem.ffi.AndroidTlsInit
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.NativeRemEngine
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID

/**
 * On-device / API 35 emulator instrumented tests verifying:
 * 1. Real UniFFI `RemClient.open()` SQLite persistence across engine close/reopen.
 * 2. Live HTTPS TLS certificate verification via `rustls-platform-verifier` + `AndroidTlsInit`.
 */
@RunWith(AndroidJUnit4::class)
class RemEngineInstrumentedTest {

    @Test
    fun remClientOpenPersistsDecksCardsAndReviewsAcrossRestart() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val dbDir = File(context.cacheDir, "rem-engine-test-${UUID.randomUUID()}").apply { mkdirs() }
        val dbFile = File(dbDir, "rem.sqlite")
        val credFile = File(dbDir, "creds.preferences_pb")
        val credStore = AndroidCredentialStore.createForFile(credFile)

        try {
            val engine1 = NativeRemEngine(
                context = context,
                credentialStore = credStore,
                dbFile = dbFile,
            )
            val deck = engine1.createDeck(
                name = "Languages::Japanese",
                color = "#5a47e8",
                icon = "🇯🇵",
            )
            val created = engine1.createCardOrCloze(
                deckId = deck.id,
                front = "{{c1::猫}} means cat",
                back = "neko",
                tags = listOf("vocab", "n5"),
            )
            assertEquals(1, created.size)
            assertTrue(AndroidTlsInit.isInitialized)

            val session = engine1.startStudySession(deckId = deck.id)
            try {
                val revealed = session.reveal()
                assertNotNull(revealed.current)
                val outcome = session.grade(GradeModel.Good)
                assertEquals(1u, outcome.view.reviewed)
            } finally {
                session.close()
            }
            engine1.closeAsync()

            // Reopen the exact same SQLite database file and verify durable persistence.
            val engine2 = NativeRemEngine(
                context = context,
                credentialStore = credStore,
                dbFile = dbFile,
            )
            try {
                val reloadedDecks = engine2.listDecks()
                assertEquals(1, reloadedDecks.size)
                assertEquals("Languages::Japanese", reloadedDecks.first().name)

                val reloadedCards = engine2.listCards(deck.id)
                assertEquals(1, reloadedCards.size)
                assertEquals(1u, reloadedCards.first().reps)
                assertEquals(listOf("vocab", "n5"), reloadedCards.first().tags)

                val summary = engine2.getTodaySummary()
                assertEquals(1u, summary.reviewedToday)
            } finally {
                engine2.closeAsync()
            }
        } finally {
            dbDir.deleteRecursively()
        }
    }

    @Test
    fun liveHttpsRequestVerifiesCertificatesViaRustlsPlatformVerifier() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        assumeTrue("Device/emulator has no active internet connection", hasActiveNetwork(context))

        val dbDir = File(context.cacheDir, "rem-tls-test-${UUID.randomUUID()}").apply { mkdirs() }
        val dbFile = File(dbDir, "rem.sqlite")
        val credStore = AndroidCredentialStore.createForFile(File(dbDir, "creds.preferences_pb"))
        val engine = NativeRemEngine(
            context = context,
            credentialStore = credStore,
            dbFile = dbFile,
        )

        try {
            val defaultUrl = engine.defaultCloudServerUrl()
            assertTrue(defaultUrl.startsWith("https://"))

            val providers = engine.fetchAuthProviders(defaultUrl)
            assertTrue(AndroidTlsInit.isInitialized)
            assertTrue(
                "Expected hosted sync server to advertise at least one OAuth provider",
                providers.google || providers.apple || providers.devToken,
            )
        } finally {
            engine.closeAsync()
            dbDir.deleteRecursively()
        }
    }

    private fun hasActiveNetwork(context: Context): Boolean {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return false
        val active = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(active) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }
}
