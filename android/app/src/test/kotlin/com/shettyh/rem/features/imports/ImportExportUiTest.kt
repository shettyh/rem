package com.shettyh.rem.features.imports

import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.PendingExternalAction
import com.shettyh.rem.ffi.ApkgImportPreviewModel
import com.shettyh.rem.ffi.BackupPreviewModel
import com.shettyh.rem.ui.theme.RemTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

@RunWith(RobolectricTestRunner::class)
class ImportExportUiTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun backupConfirmationDialogDisplaysCountsAndDispatchesConfirm() {
        var confirmed = false
        var dismissed = false
        val pending = PendingBackupImport(
            json = "{}",
            displayName = "rem-backup-2026-04-15.json",
            preview = BackupPreviewModel(
                added = listOf("History"),
                replaced = listOf("Biology"),
                totalCards = 48u,
            ),
        )

        composeRule.setContent {
            RemTheme {
                BackupImportConfirmationDialog(
                    pending = pending,
                    isImporting = false,
                    onConfirm = { confirmed = true },
                    onDismiss = { dismissed = true },
                )
            }
        }

        composeRule.onNodeWithTag("imports.backupConfirmDialog").assertIsDisplayed()
        composeRule.onNodeWithText("Replace existing decks?").assertIsDisplayed()
        composeRule.onNodeWithText("Import & replace").assertIsDisplayed()

        composeRule.onNodeWithTag("imports.backupConfirmButton").performClick()
        assertTrue(confirmed)

        composeRule.onNodeWithTag("imports.backupCancelButton").performClick()
        assertTrue(dismissed)
    }

    @Test
    fun apkgConfirmationSheetDisplaysMetricsWarningsAndActions() {
        var confirmed = false
        val pending = PendingApkgImport(
            stagedFile = StagedApkgFile(
                file = File("/tmp/rem-import-test.apkg"),
                displayName = "Core2k.apkg",
                byteCount = 2048L,
            ),
            preview = ApkgImportPreviewModel(
                added = listOf("Japanese::Core2k"),
                replaced = emptyList(),
                totalCards = 2000u,
                mediaCount = 180u,
                reviewLogs = 350u,
                warnings = listOf("Skipped 2 unsupported note templates."),
            ),
        )

        composeRule.setContent {
            RemTheme {
                ApkgImportConfirmationContent(
                    pending = pending,
                    isImporting = false,
                    onConfirm = { confirmed = true },
                    onDismiss = {},
                )
            }
        }

        composeRule.onNodeWithTag("imports.apkgConfirmSheet").assertIsDisplayed()
        composeRule.onNodeWithText("Import Anki deck?").assertIsDisplayed()
        composeRule.onNodeWithText("Core2k.apkg").assertIsDisplayed()
        composeRule.onNodeWithText("2000").assertIsDisplayed()
        composeRule.onNodeWithText("180").assertIsDisplayed()
        composeRule.onNodeWithText("350").assertIsDisplayed()

        composeRule.onNodeWithTag("imports.apkgConfirmButton").performScrollTo().performClick()
        assertTrue(confirmed)
    }

    @Test
    fun handoffEffectQueuesUntilBlockingModalDismisses() {
        val queue = InMemoryImportHandoffQueue()
        val action = PendingExternalAction.ImportApkgUri(
            uri = Uri.parse("content://com.example.provider/deck/1"),
            displayName = "deck.apkg",
        )
        queue.enqueue(action)

        var blocked by mutableStateOf(true)
        val received = mutableListOf<PendingExternalAction.ImportApkgUri>()

        composeRule.setContent {
            RemTheme {
                ImportHandoffEffect(
                    handoffQueue = queue,
                    isBlockedByModal = blocked,
                    onImportApkgUri = { received.add(it) },
                )
            }
        }

        composeRule.waitForIdle()
        assertEquals(0, received.size)
        assertEquals(1, queue.pendingActions.value.size)

        blocked = false
        composeRule.waitForIdle()
        assertEquals(listOf(action), received)
        assertEquals(0, queue.pendingActions.value.size)
    }
}
