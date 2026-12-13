package com.shettyh.rem.ui.theme

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.width
import com.shettyh.rem.ui.components.RemReadableContainer
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.math.abs

@RunWith(RobolectricTestRunner::class)
class RemReadableMeasureTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    @Config(qualifiers = "w1024dp-h768dp")
    fun readableContainerCapsAndCentersContentOnTabletViewport() {
        composeRule.setContent {
            RemTheme {
                RemReadableContainer(modifier = Modifier.fillMaxSize()) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(64.dp)
                            .testTag("readable.containerContent"),
                    )
                }
            }
        }

        composeRule.waitForIdle()

        val bounds = composeRule.onNodeWithTag("readable.containerContent")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()

        assertTrue(
            "Expected inner content width (${bounds.width}) <= ${RemLayout.contentMeasure}",
            bounds.width <= RemLayout.contentMeasure + 0.5.dp,
        )
        assertTrue(
            "Expected inner content width (${bounds.width}) to reach ${RemLayout.contentMeasure} on 1024.dp viewport",
            abs(bounds.width.value - RemLayout.contentMeasure.value) <= 1f,
        )
        val expectedLeft = (1024f - RemLayout.contentMeasure.value) / 2f
        assertTrue(
            "Expected content to be centered horizontally (left=${bounds.left}, expected≈${expectedLeft}dp)",
            abs(bounds.left.value - expectedLeft) <= 2f,
        )
    }

    @Test
    @Config(qualifiers = "w1024dp-h768dp")
    fun readableMeasureModifierCapsDefaultAndCustomWidthsOnTabletViewport() {
        val customMaxWidth = RemLayout.compactActionMaxWidth

        composeRule.setContent {
            RemTheme {
                Column(
                    modifier = Modifier.fillMaxSize(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Box(
                        modifier = Modifier
                            .remReadableMeasure()
                            .height(48.dp)
                            .testTag("readable.modifierDefault"),
                    )
                    Box(
                        modifier = Modifier
                            .remReadableMeasure(maxWidth = customMaxWidth)
                            .height(48.dp)
                            .testTag("readable.modifierCustom"),
                    )
                }
            }
        }

        composeRule.waitForIdle()

        val defaultBounds = composeRule.onNodeWithTag("readable.modifierDefault")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        assertTrue(
            "Expected default remReadableMeasure width (${defaultBounds.width}) <= ${RemLayout.contentMeasure}",
            defaultBounds.width <= RemLayout.contentMeasure + 0.5.dp,
        )
        assertTrue(
            "Expected default remReadableMeasure width (${defaultBounds.width}) to reach ${RemLayout.contentMeasure}",
            abs(defaultBounds.width.value - RemLayout.contentMeasure.value) <= 1f,
        )

        val customBounds = composeRule.onNodeWithTag("readable.modifierCustom")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        assertTrue(
            "Expected custom remReadableMeasure width (${customBounds.width}) <= $customMaxWidth",
            customBounds.width <= customMaxWidth + 0.5.dp,
        )
        assertTrue(
            "Expected custom remReadableMeasure width (${customBounds.width}) to reach $customMaxWidth",
            abs(customBounds.width.value - customMaxWidth.value) <= 1f,
        )
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp")
    fun readableContainerAndModifierFillCompactPhoneViewportWidth() {
        composeRule.setContent {
            RemTheme {
                Column(
                    modifier = Modifier.fillMaxSize(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    RemReadableContainer {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(48.dp)
                                .testTag("readable.compactContainerContent"),
                        )
                    }
                    Box(
                        modifier = Modifier
                            .remReadableMeasure()
                            .height(48.dp)
                            .testTag("readable.compactModifierContent"),
                    )
                }
            }
        }

        composeRule.waitForIdle()

        val containerBounds = composeRule.onNodeWithTag("readable.compactContainerContent")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        assertTrue(
            "Expected RemReadableContainer content width (${containerBounds.width}) to fill 360.dp compact viewport",
            abs(containerBounds.width.value - 360f) <= 1f,
        )

        val modifierBounds = composeRule.onNodeWithTag("readable.compactModifierContent")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        assertTrue(
            "Expected Modifier.remReadableMeasure content width (${modifierBounds.width}) to fill 360.dp compact viewport",
            abs(modifierBounds.width.value - 360f) <= 1f,
        )
    }
}
