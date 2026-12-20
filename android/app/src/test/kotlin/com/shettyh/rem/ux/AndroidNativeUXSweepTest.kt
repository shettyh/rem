package com.shettyh.rem.ux

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Style
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.unit.width
import androidx.lifecycle.SavedStateHandle
import com.shettyh.rem.TestRemAppServices
import com.shettyh.rem.contracts.AppPreferences
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.NoOpBillingCoordinator
import com.shettyh.rem.contracts.NoOpReminderCoordinator
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.PlainTextCardContentRenderer
import com.shettyh.rem.features.capture.CardEditorViewModel
import com.shettyh.rem.features.capture.QuickCaptureScreen
import com.shettyh.rem.features.decks.DeckTreeBuilder
import com.shettyh.rem.features.onboarding.FirstRunScreen
import com.shettyh.rem.features.review.ReviewScreen
import com.shettyh.rem.features.review.ReviewViewModel
import com.shettyh.rem.features.settings.SettingsScreen
import com.shettyh.rem.features.settings.SettingsViewModel
import com.shettyh.rem.ffi.AuthProvidersModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.PendingOAuthState
import com.shettyh.rem.ffi.PendingOAuthStore
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.sync.OAuthManager
import com.shettyh.rem.sync.SyncController
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.navigation.RemNavHost
import com.shettyh.rem.ui.navigation.RemRoutes
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.CardTextSize
import com.shettyh.rem.ui.theme.RemColors
import com.shettyh.rem.ui.theme.RemDarkColors
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemLightColors
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * Android counterpart to `ios/RemAppTests/NativeUXSweepTests.swift`.
 *
 * Enforces Quiet Paper design language invariants across WCAG AA color contrast,
 * cross-platform token contracts, multi-viewport phone/foldable/tablet layouts in Light & Dark
 * modes, large accessibility font scales (`1.5f` & `1.8f`), Review toast vs dock non-overlap,
 * Settings auth CTA width caps, and `DeckTreeBuilder.displayPath` consistency.
 */
@RunWith(RobolectricTestRunner::class)
class AndroidNativeUXSweepTest {

    @get:Rule
    val composeRule = createComposeRule()

    private class InMemoryPendingOAuthStore : PendingOAuthStore {
        private var pending: PendingOAuthState? = null
        override fun savePendingOAuth(pending: PendingOAuthState) {
            this.pending = pending
        }

        override fun loadPendingOAuth(nowMs: Long): PendingOAuthState? = pending
        override fun clearPendingOAuth() {
            pending = null
        }
    }

    // MARK: - WCAG Contrast Math Helpers

    private fun linearizeChannel(channel: Float): Double {
        val c = channel.coerceIn(0f, 1f).toDouble()
        return if (c <= 0.04045) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
    }

    private fun relativeLuminance(color: Color): Double =
        0.2126 * linearizeChannel(color.red) +
            0.7152 * linearizeChannel(color.green) +
            0.0722 * linearizeChannel(color.blue)

    private fun compositeOver(foreground: Color, background: Color): Color {
        val alpha = foreground.alpha.coerceIn(0f, 1f)
        val inv = 1f - alpha
        return Color(
            red = foreground.red * alpha + background.red * inv,
            green = foreground.green * alpha + background.green * inv,
            blue = foreground.blue * alpha + background.blue * inv,
            alpha = 1f,
        )
    }

    private fun contrastRatio(foreground: Color, background: Color): Double {
        val resolvedBg = if (background.alpha < 1f) compositeOver(background, Color.Black) else background
        val resolvedFg = if (foreground.alpha < 1f) compositeOver(foreground, resolvedBg) else foreground
        val l1 = relativeLuminance(resolvedFg)
        val l2 = relativeLuminance(resolvedBg)
        val lighter = max(l1, l2)
        val darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    // MARK: - Fixture & Layout Assertion Helpers

    private fun createPopulatedServices(
        engine: FakeRemEngine = FakeRemEngine(),
        appearance: AppAppearance = AppAppearance.Light,
    ): Pair<String, TestRemAppServices> {
        val now = 1_700_000_000_000L
        val rustDeckId = runBlocking {
            val rust = engine.createDeck("Systems::Rust", "#5a47e8", "🦀", now - 300)
            val cardio = engine.createDeck("Medicine::Cardiology", "#dc2a2f", "🩺", now - 250)
            engine.createCardOrCloze(
                rust.id,
                "What does `Pin<P>` guarantee in Rust?",
                "The pointee cannot move in memory unless it implements `Unpin`.",
                listOf("rust", "async"),
                now - 200,
            )
            engine.createCardOrCloze(
                rust.id,
                "How does `Send` differ from `Sync`?",
                "`Send` allows transferring ownership across threads; `Sync` allows sharing `&T` across threads.",
                listOf("rust", "concurrency"),
                now - 150,
            )
            engine.createCardOrCloze(
                cardio.id,
                "What is the primary pacemaker of the heart?",
                "The sinoatrial (SA) node.",
                listOf("cardiology"),
                now - 100,
            )
            // Record one review so Stats renders populated charts & KPI cards.
            val session = engine.startStudySession(cardio.id, nowMs = now - 50)
            session.reveal(now - 40)
            session.grade(GradeModel.Good, now - 30)
            session.close()
            rust.id
        }
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = NoOpSyncCoordinator(),
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = InMemoryAppPreferencesStore(
                AppPreferences(
                    hasCompletedOnboarding = true,
                    appearance = appearance,
                ),
            ),
        )
        return rustDeckId to services
    }

    private fun assertNoHorizontalClippingInViewport(
        viewportWidthDp: Dp,
        viewportHeightDp: Dp,
        contextLabel: String,
    ) {
        val widthPx = with(composeRule.density) { viewportWidthDp.toPx() }
        val heightPx = with(composeRule.density) { viewportHeightDp.toPx() }
        val rootNodes = composeRule.onAllNodes(isRoot(), useUnmergedTree = true).fetchSemanticsNodes()
        assertTrue("$contextLabel: expected at least one semantics root", rootNodes.isNotEmpty())

        fun walk(node: SemanticsNode, insideHorizontalScroll: Boolean) {
            val isHorizScroll = insideHorizontalScroll ||
                node.config.contains(SemanticsProperties.HorizontalScrollAxisRange)
            val bounds = node.boundsInRoot
            val isTaggedOrInteractive = node.config.contains(SemanticsProperties.TestTag) ||
                node.config.contains(SemanticsProperties.Role)
            if (!isHorizScroll && isTaggedOrInteractive && bounds.width > 4f && bounds.height > 4f) {
                // Only inspect nodes currently visible inside the vertical viewport band.
                if (bounds.bottom > 0f && bounds.top < heightPx) {
                    val tag = if (node.config.contains(SemanticsProperties.TestTag)) {
                        node.config[SemanticsProperties.TestTag]
                    } else {
                        "role=${node.config[SemanticsProperties.Role]}"
                    }
                    assertTrue(
                        "$contextLabel: node '$tag' clipped on left (left=${bounds.left}px)",
                        bounds.left >= -2f,
                    )
                    assertTrue(
                        "$contextLabel: node '$tag' clipped on right (right=${bounds.right}px > ${widthPx}px)",
                        bounds.right <= widthPx + 2f,
                    )
                }
            }
            for (child in node.children) {
                walk(child, isHorizScroll)
            }
        }

        for (root in rootNodes) {
            walk(root, insideHorizontalScroll = false)
        }
    }

    private fun runViewportLightAndDarkSweep(
        viewportName: String,
        widthDp: Dp,
        heightDp: Dp,
        expectRail: Boolean,
    ) {
        val (_, services) = createPopulatedServices()
        var appearance by mutableStateOf(AppAppearance.Light)

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme(appearance = appearance) {
                    RemNavHost(services = services)
                }
            }
        }

        for (mode in listOf(AppAppearance.Light, AppAppearance.Dark)) {
            appearance = mode
            composeRule.waitForIdle()
            val prefix = "$viewportName/${mode.key}"

            // Verify adaptive nav chrome
            if (expectRail) {
                composeRule.onNodeWithTag("nav.rail").assertIsDisplayed()
                composeRule.onNodeWithTag("nav.railSettings").assertIsDisplayed()
                composeRule.onNodeWithTag("nav.bottomBar").assertDoesNotExist()
            } else {
                composeRule.onNodeWithTag("nav.bottomBar").assertIsDisplayed()
                composeRule.onNodeWithTag("nav.rail").assertDoesNotExist()
            }

            // 1. Today tab
            composeRule.onNodeWithTag("nav.tab.${RemRoutes.TODAY}").performClick()
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("today.heroCard").assertIsDisplayed()
            if (expectRail) {
                composeRule.onNodeWithTag("today.settingsButton").assertDoesNotExist()
            } else {
                composeRule.onNodeWithTag("today.settingsButton").assertIsDisplayed()
            }
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/Today")

            // 2. Decks tab
            composeRule.onNodeWithTag("nav.tab.${RemRoutes.DECKS}").performClick()
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("decks.scaffold").assertIsDisplayed()
            if (expectRail) {
                composeRule.onNodeWithTag("decks.settingsButton").assertDoesNotExist()
            } else {
                composeRule.onNodeWithTag("decks.settingsButton").assertIsDisplayed()
            }
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/Decks")

            // 3. Stats tab
            composeRule.onNodeWithTag("nav.tab.${RemRoutes.STATS}").performClick()
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("stats.screen").assertIsDisplayed()
            if (expectRail) {
                composeRule.onNodeWithTag("stats.settingsButton").assertDoesNotExist()
            } else {
                composeRule.onNodeWithTag("stats.settingsButton").assertIsDisplayed()
            }
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/Stats")

            // 4. Search tab
            composeRule.onNodeWithTag("nav.tab.${RemRoutes.SEARCH}").performClick()
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("search.screen").assertIsDisplayed()
            if (expectRail) {
                composeRule.onNodeWithTag("search.settingsButton").assertDoesNotExist()
            } else {
                composeRule.onNodeWithTag("search.settingsButton").assertIsDisplayed()
            }
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/Search")

            // Return to Today cleanly for next mode pass
            composeRule.onNodeWithTag("nav.tab.${RemRoutes.TODAY}").performClick()
            composeRule.waitForIdle()
        }
    }

    // MARK: - 1. WCAG AA Contrast & Palette Invariants

    @Test
    fun remColorContrastAndLightDarkPolarityInvariants() {
        val palettes: List<Pair<String, RemColors>> = listOf(
            "light" to RemLightColors,
            "dark" to RemDarkColors,
        )

        for ((mode, colors) in palettes) {
            // Primary text over bg, groupedBg, surface >= 4.5:1 (and AAA >= 7.0:1)
            for ((surfaceName, surfaceColor) in listOf(
                "bg" to colors.bg,
                "groupedBg" to colors.groupedBg,
                "surface" to colors.surface,
            )) {
                val textContrast = contrastRatio(colors.text, surfaceColor)
                assertTrue(
                    "$mode: text on $surfaceName contrast $textContrast < 4.5 (WCAG AA)",
                    textContrast >= 4.5,
                )
                assertTrue(
                    "$mode: text on $surfaceName contrast $textContrast < 7.0 (WCAG AAA)",
                    textContrast >= 7.0,
                )

                val mutedContrast = contrastRatio(colors.muted, surfaceColor)
                assertTrue(
                    "$mode: muted on $surfaceName contrast $mutedContrast < 4.5 (WCAG AA)",
                    mutedContrast >= 4.5,
                )
            }

            // onAccent over accent >= 4.5:1
            val accentContrast = contrastRatio(colors.onAccent, colors.accent)
            assertTrue(
                "$mode: onAccent on accent contrast $accentContrast < 4.5 (WCAG AA)",
                accentContrast >= 4.5,
            )

            // Grade colors over surface and composited over their *Bg on surface >= 4.5:1
            val grades = listOf(
                Triple("again", colors.again, colors.againBg),
                Triple("hard", colors.hard, colors.hardBg),
                Triple("good", colors.good, colors.goodBg),
                Triple("easy", colors.easy, colors.easyBg),
            )
            for ((gradeName, fg, tintBg) in grades) {
                val onSurface = contrastRatio(fg, colors.surface)
                assertTrue(
                    "$mode: $gradeName on surface contrast $onSurface < 4.5 (WCAG AA)",
                    onSurface >= 4.5,
                )
                val compositedTintBg = compositeOver(tintBg, colors.surface)
                val onTintedSurface = contrastRatio(fg, compositedTintBg)
                assertTrue(
                    "$mode: $gradeName over ${gradeName}Bg@surface contrast $onTintedSurface < 4.5 (WCAG AA)",
                    onTintedSurface >= 4.5,
                )
            }

            // searchHighlightText composited over accentTint on surface >= 4.5:1
            val highlightBg = compositeOver(colors.accentTint, colors.surface)
            val highlightContrast = contrastRatio(colors.searchHighlightText, highlightBg)
            assertTrue(
                "$mode: searchHighlightText over accentTint@surface contrast $highlightContrast < 4.5 (WCAG AA)",
                highlightContrast >= 4.5,
            )
        }

        // Light vs dark background polarity and dark surface elevation separation
        assertTrue(
            "Light bg luminance must be clearly lighter than Dark bg luminance",
            relativeLuminance(RemLightColors.bg) > relativeLuminance(RemDarkColors.bg) + 0.5,
        )
        assertTrue(
            "Dark surface must elevate above dark groupedBg",
            relativeLuminance(RemDarkColors.surface) > relativeLuminance(RemDarkColors.groupedBg),
        )
    }

    // MARK: - 2. Cross-Platform CardTextSize, AppAppearance & Layout Contracts

    @Test
    fun cardTextSizeAppearanceAndLayoutCrossPlatformContracts() {
        // Matches ios/RemApp/Theme/RemTokens.swift verbatim
        assertEquals(listOf("compact", "default", "large"), CardTextSize.entries.map { it.key })
        assertEquals(listOf("S", "M", "L"), CardTextSize.entries.map { it.shortLabel })
        assertEquals(listOf("Small", "Medium", "Large"), CardTextSize.entries.map { it.menuLabel })
        assertEquals(
            listOf(19.sp, 22.sp, 26.sp),
            CardTextSize.entries.map { it.questionSizeSp },
        )
        assertEquals(
            listOf(15.sp, 17.sp, 19.sp),
            CardTextSize.entries.map { it.revealedQuestionSizeSp },
        )
        assertEquals(
            listOf(15.sp, 17.sp, 19.sp),
            CardTextSize.entries.map { it.answerSizeSp },
        )
        assertEquals(
            listOf(12.sp, 13.sp, 14.5.sp),
            CardTextSize.entries.map { it.codeSizeSp },
        )
        assertTrue(CardTextSize.Compact.questionSizeSp.value < CardTextSize.Default.questionSizeSp.value)
        assertTrue(CardTextSize.Default.questionSizeSp.value < CardTextSize.Large.questionSizeSp.value)
        assertTrue(CardTextSize.Compact.answerSizeSp.value < CardTextSize.Default.answerSizeSp.value)
        assertTrue(CardTextSize.Default.answerSizeSp.value < CardTextSize.Large.answerSizeSp.value)
        assertEquals(CardTextSize.Compact, CardTextSize.fromKey("compact"))
        assertEquals(CardTextSize.Default, CardTextSize.fromKey("default"))
        assertEquals(CardTextSize.Large, CardTextSize.fromKey("large"))
        assertEquals(CardTextSize.Default, CardTextSize.fromKey("unknown"))

        assertEquals(listOf("system", "light", "dark"), AppAppearance.entries.map { it.key })
        assertEquals(listOf("System", "Light", "Dark"), AppAppearance.entries.map { it.label })
        assertEquals(AppAppearance.System, AppAppearance.fromKey("system"))
        assertEquals(AppAppearance.Light, AppAppearance.fromKey("light"))
        assertEquals(AppAppearance.Dark, AppAppearance.fromKey("dark"))
        assertEquals(AppAppearance.System, AppAppearance.fromKey(null))

        assertEquals(760.dp, RemLayout.contentMeasure)
        assertEquals(760.dp, RemLayout.readingMeasure)
        assertEquals(380.dp, RemLayout.compactActionMaxWidth)
        assertEquals(0.5.dp, RemLayout.hairline)
        assertEquals(8.dp, RemLayout.radiusSm)
        assertEquals(12.dp, RemLayout.radiusMd)
        assertEquals(20.dp, RemLayout.radiusLg)
    }

    // MARK: - 3. Cross-Screen DeckTreeBuilder.displayPath Consistency

    @Test
    fun deckTreeBuilderDisplayPathConsistency() {
        assertEquals("Systems / Distributed", DeckTreeBuilder.displayPath("Systems::Distributed"))
        assertEquals("Anatomy / Unit 01 / Cells", DeckTreeBuilder.displayPath("Anatomy::Unit 01::Cells"))
        assertEquals("Japanese", DeckTreeBuilder.displayPath("Japanese"))
        assertEquals("Languages / Japanese / Kanji", DeckTreeBuilder.displayPath("Languages :: Japanese :: Kanji"))
        assertEquals("Cardiology", DeckTreeBuilder.leafName("Medicine::Cardiology"))
        assertEquals(
            listOf("Anatomy", "Anatomy::Unit 01"),
            DeckTreeBuilder.ancestorPaths("Anatomy::Unit 01::Cells"),
        )
    }

    // MARK: - 4. Multi-Viewport Layout Matrix (Light & Dark)

    @Test
    @Config(qualifiers = "w393dp-h852dp")
    fun phoneViewport393x852LightAndDarkLayoutSweep() {
        runViewportLightAndDarkSweep(
            viewportName = "phone-393x852",
            widthDp = 393.dp,
            heightDp = 852.dp,
            expectRail = false,
        )
    }

    @Test
    @Config(qualifiers = "w507dp-h852dp")
    fun foldableSplitViewport507x852LightAndDarkLayoutSweep() {
        runViewportLightAndDarkSweep(
            viewportName = "foldable-split-507x852",
            widthDp = 507.dp,
            heightDp = 852.dp,
            expectRail = false,
        )
    }

    @Test
    @Config(qualifiers = "w834dp-h1194dp")
    fun tabletPortraitViewport834x1194LightAndDarkLayoutSweep() {
        runViewportLightAndDarkSweep(
            viewportName = "tablet-portrait-834x1194",
            widthDp = 834.dp,
            heightDp = 1194.dp,
            expectRail = true,
        )
    }

    @Test
    @Config(qualifiers = "w1280dp-h800dp")
    fun tabletLandscapeViewport1280x800LightAndDarkLayoutSweep() {
        runViewportLightAndDarkSweep(
            viewportName = "tablet-landscape-1280x800",
            widthDp = 1280.dp,
            heightDp = 800.dp,
            expectRail = true,
        )
    }

    // MARK: - 5. Large Font Scale (1.5f & 1.8f) No-Clipping Invariants

    private fun runLargeFontScaleSweep(
        viewportName: String,
        widthDp: Dp,
        heightDp: Dp,
    ) {
        val (deckId, services) = createPopulatedServices()
        val reviewVm = ReviewViewModel(
            savedStateHandle = SavedStateHandle(mapOf(RemRoutes.REVIEW_ARG_DECK_ID to deckId)),
            engine = services.engine,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
        )
        val captureVm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = services.engine,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            appPreferences = services.appPreferences,
            initialDeckId = deckId,
        )

        var fontScale by mutableStateOf(1.5f)
        var screenMode by mutableStateOf("nav")

        composeRule.setContent {
            val baseDensity = LocalDensity.current
            CompositionLocalProvider(
                LocalDensity provides Density(density = baseDensity.density, fontScale = fontScale),
                LocalRemAppServices provides services,
            ) {
                RemTheme(appearance = AppAppearance.Light) {
                    when (screenMode) {
                        "nav" -> RemNavHost(services = services)
                        "review" -> ReviewScreen(
                            onClose = {},
                            onEditCard = { _, _ -> },
                            deckId = deckId,
                            services = services,
                            viewModel = reviewVm,
                        )
                        "capture" -> QuickCaptureScreen(
                            initialDeckId = deckId,
                            onDismiss = {},
                            viewModel = captureVm,
                        )
                        "onboarding" -> FirstRunScreen(
                            onSkipToToday = {},
                            onImportApkg = {},
                            onCreateFirstDeck = {},
                        )
                        "empty" -> Box(modifier = Modifier.fillMaxSize()) {
                            RemEmptyState(
                                icon = Icons.Outlined.Style,
                                title = "No decks in your library yet",
                                subtitle = "Create a deck or import an existing Anki package to start studying.",
                                primaryActionLabel = "Create First Deck",
                                onPrimaryAction = {},
                                secondaryActionLabel = "Import .apkg Package",
                                onSecondaryAction = {},
                            )
                        }
                    }
                }
            }
        }

        for (scale in listOf(1.5f, 1.8f)) {
            fontScale = scale
            val prefix = "$viewportName/fontScale=${scale}f"

            // 1. Root Nav + Today
            screenMode = "nav"
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("today.heroCard").assertIsDisplayed()
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/Today")

            // 2. ReviewScreen: verify non-overlapping header & dock
            screenMode = "review"
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("review.root").assertIsDisplayed()
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/Review")
            val closeBounds = composeRule.onNodeWithTag("review.closeButton").getUnclippedBoundsInRoot()
            val showAnswerBounds = composeRule.onNodeWithTag("review.showAnswerButton").getUnclippedBoundsInRoot()
            assertTrue(
                "$prefix/Review: Show Answer button overlapped top bar (top=${showAnswerBounds.top}, closeBottom=${closeBounds.bottom})",
                showAnswerBounds.top >= closeBounds.bottom,
            )

            // 3. QuickCaptureScreen
            screenMode = "capture"
            composeRule.waitForIdle()
            composeRule.onNodeWithTag("capture.screen").assertIsDisplayed()
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/QuickCapture")

            // 4. FirstRunScreen
            screenMode = "onboarding"
            composeRule.waitForIdle()
            composeRule.onNodeWithText("Welcome to rem.").assertIsDisplayed()
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/FirstRun")

            // 5. RemEmptyState: primary & secondary CTAs stack vertically without horizontal overlap
            screenMode = "empty"
            composeRule.waitForIdle()
            val primaryBounds = composeRule.onNodeWithText("Create First Deck")
                .assertIsDisplayed()
                .getUnclippedBoundsInRoot()
            val secondaryBounds = composeRule.onNodeWithText("Import .apkg Package")
                .assertIsDisplayed()
                .getUnclippedBoundsInRoot()
            assertTrue(
                "$prefix/RemEmptyState: secondary CTA should stack cleanly below primary CTA " +
                    "(primaryBottom=${primaryBounds.bottom}, secondaryTop=${secondaryBounds.top})",
                secondaryBounds.top >= primaryBounds.bottom - 1.dp,
            )
            assertNoHorizontalClippingInViewport(widthDp, heightDp, "$prefix/RemEmptyState")
        }
    }

    @Test
    @Config(qualifiers = "w393dp-h852dp")
    fun largeFontScale15And18CompactPhoneNoClipping() {
        runLargeFontScaleSweep(
            viewportName = "phone-393x852",
            widthDp = 393.dp,
            heightDp = 852.dp,
        )
    }

    @Test
    @Config(qualifiers = "w834dp-h1194dp")
    fun largeFontScale15And18TabletPortraitNoClipping() {
        runLargeFontScaleSweep(
            viewportName = "tablet-834x1194",
            widthDp = 834.dp,
            heightDp = 1194.dp,
        )
    }

    // MARK: - 6. Review Toast vs Bottom Dock Non-Overlap

    @Test
    @Config(qualifiers = "w393dp-h852dp")
    fun reviewToastNeverOverlapsBottomDockInUnrevealedAndRevealedStates() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = runBlocking {
            val deck = engine.createDeck("Physics", "#5a47e8", "⚛️", now)
            engine.createCardOrCloze(deck.id, "Speed of light?", "299,792,458 m/s", emptyList(), now)
            engine.createCardOrCloze(deck.id, "Planck constant symbol?", "h", emptyList(), now)
            engine.createCardOrCloze(deck.id, "Unit of force?", "Newton", emptyList(), now)
            deck.id
        }
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = NoOpSyncCoordinator(),
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = InMemoryAppPreferencesStore(),
        )
        val viewModel = ReviewViewModel(
            savedStateHandle = SavedStateHandle(mapOf(RemRoutes.REVIEW_ARG_DECK_ID to deckId)),
            engine = engine,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            clock = { now },
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme(appearance = AppAppearance.Light) {
                    ReviewScreen(
                        onClose = {},
                        onEditCard = { _, _ -> },
                        deckId = deckId,
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.waitForIdle()

        // 1. Unrevealed state: suspend card 1 -> emits "Card suspended" toast while card 2 shows Show Answer dock
        composeRule.onNodeWithTag("review.menuButton").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.menu.suspendCard").performClick()
        composeRule.waitForIdle()

        val suspendToastBounds = composeRule.onNodeWithText("Card suspended")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        val showAnswerBounds = composeRule.onNodeWithTag("review.showAnswerButton")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        assertTrue(
            "Unrevealed Review toast (bottom=${suspendToastBounds.bottom}) must stay above " +
                "Show Answer dock (top=${showAnswerBounds.top})",
            suspendToastBounds.bottom <= showAnswerBounds.top,
        )

        // 2. Revealed state: reveal card 2, grade Good -> card 3, tap Undo -> restores card 2 revealed
        // with "Restored previous card" toast above the 4-button grade bar
        composeRule.onNodeWithTag("review.cardSurface").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.grade.Good").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.undoButton").performClick()
        composeRule.waitForIdle()

        val undoToastBounds = composeRule.onNodeWithText("Restored previous card")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        val gradeBarBounds = composeRule.onNodeWithTag("review.gradeBar")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        assertTrue(
            "Revealed Review toast (bottom=${undoToastBounds.bottom}) must stay above " +
                "grade bar dock (top=${gradeBarBounds.top})",
            undoToastBounds.bottom <= gradeBarBounds.top,
        )
    }

    // MARK: - 7. Settings Auth Button & Review Dock Width Cap on Wide Screens

    @Test
    @Config(qualifiers = "w1280dp-h800dp")
    fun settingsAuthButtonsRespectCompactActionWidthCapOnTabletLandscape() {
        val backing = FakeRemEngine()
        val engine = object : RemEngine by backing {
            override suspend fun fetchAuthProviders(serverUrl: String): AuthProvidersModel =
                AuthProvidersModel(
                    google = true,
                    apple = true,
                    devToken = true,
                    subscriptionRequired = false,
                    upgradeUrl = null,
                )
        }
        val prefs = InMemoryAppPreferencesStore()
        val syncController = SyncController(engine = engine)
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = syncController,
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = prefs,
        )
        val oauthManager = OAuthManager(
            engine = engine,
            pendingOAuthStore = InMemoryPendingOAuthStore(),
            syncController = syncController,
        )
        val vm = SettingsViewModel(
            engine = engine,
            appPreferences = prefs,
            syncCoordinator = syncController,
            billingCoordinator = services.billingCoordinator,
            reminderCoordinator = services.reminderCoordinator,
            oauthManager = oauthManager,
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme(appearance = AppAppearance.Light) {
                    SettingsScreen(
                        onBack = {},
                        oauthManager = oauthManager,
                        viewModel = vm,
                    )
                }
            }
        }

        composeRule.waitUntil(timeoutMillis = 3_000L) {
            vm.uiState.value.oauthState.providers != null
        }
        composeRule.waitForIdle()

        val maxAllowed = RemLayout.compactActionMaxWidth + 1.dp
        for (buttonTag in listOf(
            "settings.signInGoogleButton",
            "settings.signInAppleButton",
            "settings.connectDevTokenButton",
        )) {
            composeRule.onNodeWithTag("settings.list")
                .performScrollToNode(hasTestTag(buttonTag))
            val width = composeRule.onNodeWithTag(buttonTag)
                .assertIsDisplayed()
                .getUnclippedBoundsInRoot()
                .width
            assertTrue(
                "Expected $buttonTag width ($width) <= ${RemLayout.compactActionMaxWidth}",
                width <= maxAllowed,
            )
            assertTrue("Expected $buttonTag width ($width) > 0.dp", width > 0.dp)
        }
    }
}
