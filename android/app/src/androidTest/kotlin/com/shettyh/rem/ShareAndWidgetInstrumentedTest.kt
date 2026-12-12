package com.shettyh.rem

import android.content.Context
import android.content.Intent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.share.ShareCaptureActivity
import com.shettyh.rem.widget.WidgetSnapshotStore
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * End-to-end instrumented test verifying the interactive Share Target -> Save -> Widget
 * snapshot update pipeline in the shared application process.
 */
@RunWith(AndroidJUnit4::class)
class ShareAndWidgetInstrumentedTest {

    @get:Rule
    val composeRule = createEmptyComposeRule()

    private lateinit var app: RemApplication
    private lateinit var fakeEngine: FakeRemEngine

    @Before
    fun setUp() {
        app = ApplicationProvider.getApplicationContext<Context>() as RemApplication
        fakeEngine = FakeRemEngine()
        app.setEngineForTesting(fakeEngine)
        WidgetSnapshotStore.clear(app)
    }

    @After
    fun tearDown() {
        app.setEngineForTesting(null)
    }

    @Test
    fun shareTextSavePersistsCardAndUpdatesWidgetSnapshot() {
        val shareIntent = Intent(app, ShareCaptureActivity::class.java).apply {
            action = Intent.ACTION_SEND
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, "Spaced repetition")
            putExtra(Intent.EXTRA_TEXT, "FSRS-7 schedules reviews based on stability and retrievability.")
        }

        ActivityScenario.launch<ShareCaptureActivity>(shareIntent).use {
            composeRule.waitForIdle()
            composeRule.waitUntil(timeoutMillis = 5_000L) {
                composeRule.onAllNodes(
                    hasTestTag("share_save_button") and isEnabled(),
                ).fetchSemanticsNodes().isNotEmpty()
            }
            composeRule.onNodeWithTag("share_capture_sheet").assertIsDisplayed()
            composeRule.onNodeWithTag("share_front_input").assertIsDisplayed()
            composeRule.onNodeWithTag("share_save_button").assertIsDisplayed()
            composeRule.onNodeWithTag("share_save_button").performClick()

            // Wait for Save + async widget snapshot update to flush.
            runBlocking {
                val deadline = System.currentTimeMillis() + 5_000L
                while (System.currentTimeMillis() < deadline) {
                    val cards = fakeEngine.listCards(deckId = null)
                    val snapshot = WidgetSnapshotStore.read(app)
                    if (cards.isNotEmpty() && (snapshot?.totalDue ?: 0) >= 1) {
                        break
                    }
                    delay(100L)
                }

                val savedCards = fakeEngine.listCards(deckId = null)
                assertTrue("Expected shared card to be saved to engine", savedCards.isNotEmpty())
                assertTrue(
                    "Expected shared card text to be preserved",
                    savedCards.any { it.front.contains("FSRS-7") || it.back.contains("FSRS-7") },
                )

                val snapshot = WidgetSnapshotStore.read(app)
                assertNotNull("Expected widget snapshot to be written after Share Save", snapshot)
                assertTrue(
                    "Expected widget snapshot due count >= 1 after saving shared card",
                    (snapshot?.totalDue ?: 0) >= 1,
                )
            }
        }
    }
}
