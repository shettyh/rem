package com.shettyh.rem.share

import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import com.shettyh.rem.ui.theme.RemTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class ShareCaptureSheetTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun shareCaptureSheet_showsInboxWhenDecksEmptyAndHandlesSaveAndCancel() {
        var frontValue = "Mitochondria"
        var saved = false
        var cancelled = false

        composeRule.setContent {
            RemTheme {
                ShareCaptureSheet(
                    state = ShareCaptureUiState(
                        decks = emptyList(),
                        selectedDeckId = null,
                        front = frontValue,
                        back = "",
                        isLoading = false,
                    ),
                    onSelectDeck = {},
                    onFrontChange = { frontValue = it },
                    onBackChange = {},
                    onPlacementChange = {},
                    onRemoveImage = {},
                    onDismissSourceLink = {},
                    onCancel = { cancelled = true },
                    onSave = { saved = true },
                )
            }
        }

        composeRule.onNodeWithText("Inbox").assertExists()
        composeRule.onNodeWithTag("share_save_button").assertIsEnabled()
        composeRule.onNodeWithTag("share_save_button").performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitForIdle()
        assertTrue(saved)
        assertFalse(cancelled)

        composeRule.onNodeWithTag("share_cancel_button").performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitForIdle()
        assertTrue(cancelled)
    }

    @Test
    fun shareCaptureSheet_disablesSaveWhenEmptyAndUpdatesBackField() {
        var backValue = ""

        composeRule.setContent {
            RemTheme {
                ShareCaptureSheet(
                    state = ShareCaptureUiState(
                        decks = emptyList(),
                        front = "",
                        back = backValue,
                        isLoading = false,
                    ),
                    onSelectDeck = {},
                    onFrontChange = {},
                    onBackChange = { backValue = it },
                    onPlacementChange = {},
                    onRemoveImage = {},
                    onDismissSourceLink = {},
                    onCancel = {},
                    onSave = {},
                )
            }
        }

        composeRule.onNodeWithTag("share_save_button").assertIsNotEnabled()
        composeRule.onNodeWithTag("share_back_input").performTextInput("Powerhouse of the cell")
        assertEquals("Powerhouse of the cell", backValue)
    }
}
