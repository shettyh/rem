package com.shettyh.rem.ui.navigation

import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BarChart
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Style
import androidx.compose.material.icons.filled.Today
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Style
import androidx.compose.material.icons.outlined.Today
import androidx.compose.material3.Badge
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.shettyh.rem.RemApplication
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.PendingExternalAction
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.features.capture.QuickCaptureScreen
import com.shettyh.rem.features.decks.DeckDetailScreen
import com.shettyh.rem.features.decks.DecksScreen
import com.shettyh.rem.features.imports.ImportApkgScreen
import com.shettyh.rem.features.imports.ImportExportDialogs
import com.shettyh.rem.features.imports.ImportExportEvent
import com.shettyh.rem.features.imports.ImportExportViewModel
import com.shettyh.rem.features.onboarding.FirstRunScreen
import com.shettyh.rem.features.review.ReviewScreen
import com.shettyh.rem.features.search.SearchScreen
import com.shettyh.rem.features.settings.LocalRemOAuthManager
import com.shettyh.rem.features.settings.SettingsScreen
import com.shettyh.rem.features.settings.SettingsViewModel
import com.shettyh.rem.features.stats.StatsScreen
import com.shettyh.rem.features.today.TodayScreen
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.markdown.LocalRemImageLoader
import com.shettyh.rem.markdown.RemImageLightboxDialog
import com.shettyh.rem.markdown.RemImageLoaderFactory
import com.shettyh.rem.sync.OAuthManager
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemToastHost
import com.shettyh.rem.ui.components.rememberRemToastState
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.launch

enum class AppHardwareShortcut {
    QuickCapture,
    GlobalSearch,
    OpenSettings,
}

private val RAIL_BREAKPOINT = 600.dp

private val TOP_LEVEL_ROUTES: Set<String> = RemTopLevelDestination.entries
    .map { it.route }
    .toSet()

private val MODAL_OR_IMMERSIVE_ROUTE_PREFIXES: Set<String> = setOf(
    RemRoutes.ONBOARDING,
    "review",
    "capture",
    RemRoutes.IMPORT_APKG,
)

/**
 * Adaptive root navigation shell for rem:
 * - Compact widths (`< 600.dp`): bottom Material 3 [NavigationBar] for the 4 top-level tabs
 *   (`Today` with `99+`-capped due badge, `Decks`, `Stats`, `Search`).
 * - Medium / Expanded widths (`>= 600.dp`): leading Material 3 [NavigationRail] with Settings gear
 *   anchor while keeping each screen's readable `760.dp` content measure.
 * - Routes queued deep links and `.apkg`/`.colpkg` OS file handoffs via [DeepLinkRouter] with
 *   modal-collision protection and `"All caught up"` toast on 0-due queues.
 */
@Composable
fun RemNavHost(
    modifier: Modifier = Modifier,
    navController: NavHostController = rememberNavController(),
    hardwareShortcuts: SharedFlow<AppHardwareShortcut>? = null,
    services: RemAppServices = LocalRemAppServices.current,
    oauthManager: OAuthManager? = null,
    importExportViewModel: ImportExportViewModel? = null,
) {
    val context = LocalContext.current
    val colors = RemThemeTokens.colors
    val scope = rememberCoroutineScope()
    val toastState = rememberRemToastState()

    val resolvedOAuthManager = oauthManager
        ?: LocalRemOAuthManager.current
        ?: (context.applicationContext as? RemApplication)?.oauthManager
        ?: remember(services) { SettingsViewModel.fallbackOAuthManager(services) }

    val resolvedImportViewModel = importExportViewModel ?: viewModel(
        factory = ImportExportViewModel.factory(context = context, services = services),
    )

    val localImageLoader = LocalRemImageLoader.current
    val resolvedImageLoader = localImageLoader
        ?: remember(context, services.engine) { RemImageLoaderFactory.create(context, services.engine) }

    val preferences by services.appPreferences.preferences.collectAsStateWithLifecycle()
    val dataVersion by services.syncCoordinator.dataVersion.collectAsStateWithLifecycle()
    val pendingExternalActions by services.importHandoffQueue.pendingActions.collectAsStateWithLifecycle()
    val importUiState by resolvedImportViewModel.uiState.collectAsStateWithLifecycle()
    val oauthUiState by resolvedOAuthManager.state.collectAsStateWithLifecycle()

    var totalDueCount by remember { mutableStateOf(0u) }
    var reviewReloadToken by rememberSaveable { mutableIntStateOf(0) }
    var openNewDeckOnDecksTab by rememberSaveable { mutableStateOf(false) }

    val navBackStackEntry by navController.currentBackStackEntryAsState()
    val currentRoute = navBackStackEntry?.destination?.route
    val currentRouteBase = currentRoute?.substringBefore('?')?.substringBefore('/')
    val showTopLevelChrome = currentRoute in TOP_LEVEL_ROUTES
    val isInReviewOrCapture = currentRouteBase == "review" || currentRouteBase == "capture"
    val isBlockedByModal = importUiState.hasActiveConfirmation ||
        importUiState.isBusy ||
        currentRouteBase == null ||
        currentRouteBase in MODAL_OR_IMMERSIVE_ROUTE_PREFIXES ||
        oauthUiState.pendingAccountSwitch != null

    val startDestination = remember {
        if (preferences.hasCompletedOnboarding) RemRoutes.TODAY else RemRoutes.ONBOARDING
    }

    // Redirect off ONBOARDING as soon as persisted preferences report onboarding completed.
    // Handles DataStore's async cold-start emission (initialValue=false -> true) for returning users
    // (including users with 0 decks) so FirstRunScreen never traps them or blocks queued deep links.
    LaunchedEffect(preferences.hasCompletedOnboarding, currentRoute) {
        if (preferences.hasCompletedOnboarding && currentRoute == RemRoutes.ONBOARDING) {
            navController.navigate(RemRoutes.TODAY) {
                popUpTo(RemRoutes.ONBOARDING) { inclusive = true }
                launchSingleTop = true
            }
        }
    }

    // Refresh Today due badge count on startup and whenever data mutates / sync applies ops.
    LaunchedEffect(dataVersion, currentRoute) {
        val summary = runCatching { services.engine.getTodaySummary() }.getOrNull()
        if (summary != null) {
            totalDueCount = summary.totalDue
            // If the user already has decks on disk (e.g., restored or seeded), skip onboarding.
            if (summary.decks.isNotEmpty() && currentRoute == RemRoutes.ONBOARDING) {
                if (!preferences.hasCompletedOnboarding) {
                    services.appPreferences.setHasCompletedOnboarding(true)
                }
                navController.navigate(RemRoutes.TODAY) {
                    popUpTo(RemRoutes.ONBOARDING) { inclusive = true }
                    launchSingleTop = true
                }
            }
        }
    }

    // Bridge root-level import/export events to global toast host.
    LaunchedEffect(resolvedImportViewModel) {
        resolvedImportViewModel.events.collect { event ->
            if (event is ImportExportEvent.ShowMessage) {
                toastState.show(text = event.text, isError = event.isError)
            }
        }
    }

    fun navigateTopLevel(route: String) {
        if (navController.currentDestination?.route == route) return
        if (route == RemRoutes.TODAY) {
            if (!navController.popBackStack(RemRoutes.TODAY, inclusive = false, saveState = true)) {
                navController.navigate(RemRoutes.TODAY) {
                    popUpTo(navController.graph.id) {
                        inclusive = false
                        saveState = true
                    }
                    launchSingleTop = true
                    restoreState = true
                }
            }
            return
        }
        navController.navigate(route) {
            popUpTo(RemRoutes.TODAY) {
                saveState = true
            }
            launchSingleTop = true
            restoreState = true
        }
    }

    fun openTodayRoot() {
        if (navController.currentDestination?.route == RemRoutes.TODAY) return
        if (!navController.popBackStack(RemRoutes.TODAY, inclusive = false)) {
            navController.navigate(RemRoutes.TODAY) {
                popUpTo(navController.graph.id) { inclusive = false }
                launchSingleTop = true
            }
        }
    }

    fun completeOnboardingAndNavigate(targetRoute: String? = null) {
        scope.launch {
            services.appPreferences.setHasCompletedOnboarding(true)
        }
        navController.navigate(RemRoutes.TODAY) {
            popUpTo(RemRoutes.ONBOARDING) { inclusive = true }
            launchSingleTop = true
        }
        if (targetRoute != null) {
            navController.navigate(targetRoute) { launchSingleTop = true }
        }
    }

    fun dispatchShortcut(shortcut: AppHardwareShortcut) {
        if (isInReviewOrCapture || currentRoute == RemRoutes.ONBOARDING) return
        when (shortcut) {
            AppHardwareShortcut.QuickCapture -> {
                navController.navigate(RemRoutes.capture()) { launchSingleTop = true }
            }

            AppHardwareShortcut.GlobalSearch -> {
                navigateTopLevel(RemRoutes.SEARCH)
            }

            AppHardwareShortcut.OpenSettings -> {
                if (currentRoute != RemRoutes.SETTINGS) {
                    navController.navigate(RemRoutes.SETTINGS) { launchSingleTop = true }
                }
            }
        }
    }

    // Consume hardware keyboard shortcuts dispatched from MainActivity.
    LaunchedEffect(hardwareShortcuts) {
        hardwareShortcuts?.collect { shortcut ->
            dispatchShortcut(shortcut)
        }
    }

    // Consume queued deep links & .apkg handoffs once no blocking modal/screen is active.
    val nextAction = DeepLinkRouter.nextDispatchableAction(
        pendingActions = pendingExternalActions,
        isBlockedByModal = isBlockedByModal,
    )
    LaunchedEffect(nextAction) {
        val action = nextAction ?: return@LaunchedEffect
        services.importHandoffQueue.consume(action)
        when (action) {
            PendingExternalAction.OpenToday -> {
                openTodayRoot()
            }

            is PendingExternalAction.OpenReview -> {
                val resolution = runCatching {
                    DeepLinkRouter.resolveReviewDestination(
                        engine = services.engine,
                        deckId = action.deckId,
                    )
                }.getOrElse {
                    ReviewDeepLinkResolution.StartReview(deckId = action.deckId)
                }
                when (resolution) {
                    is ReviewDeepLinkResolution.StartReview -> {
                        navController.navigate(RemRoutes.review(deckId = resolution.deckId)) {
                            launchSingleTop = true
                        }
                    }

                    is ReviewDeepLinkResolution.AllCaughtUp -> {
                        openTodayRoot()
                        val msg = if (resolution.deckName != null) {
                            "All caught up in ${resolution.deckName}"
                        } else {
                            "All caught up"
                        }
                        toastState.show(msg)
                    }

                    ReviewDeepLinkResolution.DeckNotFound -> {
                        openTodayRoot()
                        toastState.show("Deck not found", isError = true)
                    }
                }
            }

            is PendingExternalAction.ImportApkgUri -> {
                resolvedImportViewModel.handleExternalApkgAction(action)
            }
        }
    }

    val dueBadgeText = DeepLinkRouter.formatDueBadge(totalDueCount)

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .onPreviewKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                if (!(event.isCtrlPressed || event.isMetaPressed)) return@onPreviewKeyEvent false
                if (isInReviewOrCapture || currentRoute == RemRoutes.ONBOARDING) return@onPreviewKeyEvent false
                when (event.key) {
                    Key.N -> {
                        dispatchShortcut(AppHardwareShortcut.QuickCapture)
                        true
                    }

                    Key.K -> {
                        dispatchShortcut(AppHardwareShortcut.GlobalSearch)
                        true
                    }

                    Key.Comma -> {
                        dispatchShortcut(AppHardwareShortcut.OpenSettings)
                        true
                    }

                    else -> false
                }
            }
            .testTag("nav.root"),
    ) {
        val useNavigationRail = maxWidth >= RAIL_BREAKPOINT
        val dividerColor = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f)

        CompositionLocalProvider(LocalShowRailNavigation provides useNavigationRail) {
            Box(modifier = Modifier.fillMaxSize()) {
                if (useNavigationRail) {
                    Row(modifier = Modifier.fillMaxSize()) {
                        if (showTopLevelChrome) {
                            RemNavigationRail(
                                currentRoute = currentRoute,
                                dueBadgeText = dueBadgeText,
                                onSelectDestination = { navigateTopLevel(it.route) },
                                onOpenSettings = {
                                    navController.navigate(RemRoutes.SETTINGS) { launchSingleTop = true }
                                },
                            )
                            VerticalDivider(
                                modifier = Modifier.fillMaxHeight(),
                                thickness = RemLayout.hairline,
                                color = dividerColor,
                            )
                        }
                        Box(modifier = Modifier.weight(1f).fillMaxHeight()) {
                            RemAppNavGraph(
                                navController = navController,
                                startDestination = startDestination,
                                services = services,
                                oauthManager = resolvedOAuthManager,
                                imageLoader = resolvedImageLoader,
                                reviewReloadToken = reviewReloadToken,
                                openNewDeckOnDecksTab = openNewDeckOnDecksTab,
                                onConsumeOpenNewDeck = { openNewDeckOnDecksTab = false },
                                onRequestCreateDeckFromOutside = {
                                    openNewDeckOnDecksTab = true
                                    navigateTopLevel(RemRoutes.DECKS)
                                },
                                onCardSaved = {
                                    reviewReloadToken += 1
                                },
                                onCompleteOnboarding = ::completeOnboardingAndNavigate,
                                onShowToast = { text, isError ->
                                    toastState.show(text = text, isError = isError)
                                },
                            )
                        }
                    }
                } else {
                    Scaffold(
                        containerColor = colors.groupedBg,
                        bottomBar = {
                            if (showTopLevelChrome) {
                                RemNavigationBar(
                                    currentRoute = currentRoute,
                                    dueBadgeText = dueBadgeText,
                                    onSelectDestination = { navigateTopLevel(it.route) },
                                )
                            }
                        },
                    ) { innerPadding ->
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .padding(bottom = innerPadding.calculateBottomPadding()),
                        ) {
                            RemAppNavGraph(
                                navController = navController,
                                startDestination = startDestination,
                                services = services,
                                oauthManager = resolvedOAuthManager,
                                imageLoader = resolvedImageLoader,
                                reviewReloadToken = reviewReloadToken,
                                openNewDeckOnDecksTab = openNewDeckOnDecksTab,
                                onConsumeOpenNewDeck = { openNewDeckOnDecksTab = false },
                                onRequestCreateDeckFromOutside = {
                                    openNewDeckOnDecksTab = true
                                    navigateTopLevel(RemRoutes.DECKS)
                                },
                                onCardSaved = {
                                    reviewReloadToken += 1
                                },
                                onCompleteOnboarding = ::completeOnboardingAndNavigate,
                                onShowToast = { text, isError ->
                                    toastState.show(text = text, isError = isError)
                                },
                            )
                        }
                    }
                }

                RemToastHost(
                    state = toastState,
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .padding(bottom = if (showTopLevelChrome && !useNavigationRail) 76.dp else 16.dp)
                        .testTag("nav.toastHost"),
                )
            }
        }
    }

    // Root-level dialogs for OS .apkg file handoffs
    ImportExportDialogs(
        uiState = importUiState,
        onConfirmBackup = resolvedImportViewModel::confirmBackupImport,
        onCancelBackup = resolvedImportViewModel::cancelBackupImport,
        onConfirmApkg = resolvedImportViewModel::confirmApkgImport,
        onCancelApkg = resolvedImportViewModel::cancelApkgImport,
    )

    // Root-level AccountMismatch dialog if OAuth callback returned while not on SettingsScreen
    val pendingSwitch = oauthUiState.pendingAccountSwitch
    if (pendingSwitch != null && currentRoute != RemRoutes.SETTINGS) {
        RemConfirmDialog(
            title = "Switch cloud account?",
            message = "This device's local library is bound to ${pendingSwitch.mismatch.boundAccountId} on " +
                "${pendingSwitch.mismatch.boundServerUrl}. Switching to ${pendingSwitch.mismatch.incomingAccountId} " +
                "will reset sync binding and upload your local decks to the new account.",
            confirmLabel = "Switch Account",
            destructive = true,
            onConfirm = {
                scope.launch {
                    resolvedOAuthManager.confirmAccountSwitch(context)
                        .onFailure { err ->
                            toastState.show(err.message ?: "Could not switch account.", isError = true)
                        }
                }
            },
            onDismiss = resolvedOAuthManager::dismissAccountSwitch,
        )
    }
}

@Composable
private fun RemAppNavGraph(
    navController: NavHostController,
    startDestination: String,
    services: RemAppServices,
    oauthManager: OAuthManager,
    imageLoader: coil3.ImageLoader,
    reviewReloadToken: Int,
    openNewDeckOnDecksTab: Boolean,
    onConsumeOpenNewDeck: () -> Unit,
    onRequestCreateDeckFromOutside: () -> Unit,
    onCardSaved: () -> Unit,
    onCompleteOnboarding: (targetRoute: String?) -> Unit,
    onShowToast: (String, Boolean) -> Unit,
) {
    NavHost(
        navController = navController,
        startDestination = startDestination,
        modifier = Modifier.fillMaxSize(),
    ) {
        composable(RemRoutes.ONBOARDING) {
            FirstRunScreen(
                onSkipToToday = {
                    onCompleteOnboarding(null)
                },
                onImportApkg = {
                    onCompleteOnboarding(RemRoutes.IMPORT_APKG)
                },
                onFirstDeckCreated = { deckId ->
                    onCompleteOnboarding(RemRoutes.deckDetail(deckId))
                },
                onSignIn = {
                    onCompleteOnboarding(RemRoutes.SETTINGS)
                },
                engine = services.engine,
                syncCoordinator = services.syncCoordinator,
                appPreferences = null,
                widgetRefreshTrigger = services.widgetRefreshTrigger,
            )
        }

        composable(RemRoutes.TODAY) {
            TodayScreen(
                onStartStudy = { deckId ->
                    navController.navigate(RemRoutes.review(deckId = deckId)) {
                        launchSingleTop = true
                    }
                },
                onOpenDeck = { deckId ->
                    navController.navigate(RemRoutes.deckDetail(deckId)) {
                        launchSingleTop = true
                    }
                },
                onQuickCapture = { deckId ->
                    navController.navigate(RemRoutes.capture(deckId = deckId)) {
                        launchSingleTop = true
                    }
                },
                onOpenSettings = {
                    navController.navigate(RemRoutes.SETTINGS) { launchSingleTop = true }
                },
                onCreateDeck = onRequestCreateDeckFromOutside,
                onImportApkg = {
                    navController.navigate(RemRoutes.IMPORT_APKG) { launchSingleTop = true }
                },
            )
        }

        composable(RemRoutes.DECKS) {
            val initialOpenNew = openNewDeckOnDecksTab
            LaunchedEffect(initialOpenNew) {
                if (initialOpenNew) onConsumeOpenNewDeck()
            }
            DecksScreen(
                onStartStudy = { deckId, customMode, customValue ->
                    navController.navigate(
                        RemRoutes.review(
                            deckId = deckId,
                            customMode = customMode,
                            customValue = customValue,
                        ),
                    ) {
                        launchSingleTop = true
                    }
                },
                onAddCard = { deckId ->
                    navController.navigate(RemRoutes.capture(deckId = deckId)) {
                        launchSingleTop = true
                    }
                },
                onEditCard = { deckId, cardId ->
                    navController.navigate(RemRoutes.capture(deckId = deckId, cardId = cardId)) {
                        launchSingleTop = true
                    }
                },
                onImportApkg = {
                    navController.navigate(RemRoutes.IMPORT_APKG) { launchSingleTop = true }
                },
                onOpenSettings = {
                    navController.navigate(RemRoutes.SETTINGS) { launchSingleTop = true }
                },
                initialOpenNewDeck = initialOpenNew,
                services = services,
            )
        }

        composable(
            route = RemRoutes.DECK_DETAIL,
            arguments = listOf(
                navArgument(RemRoutes.DECK_DETAIL_ARG_ID) { type = NavType.StringType },
            ),
        ) { backStackEntry ->
            val encodedDeckId = backStackEntry.arguments?.getString(RemRoutes.DECK_DETAIL_ARG_ID)
                ?: return@composable
            val deckId = Uri.decode(encodedDeckId)
            DeckDetailScreen(
                deckId = deckId,
                onBack = { navController.popBackStack() },
                onStartStudy = { id, customMode, customValue ->
                    navController.navigate(
                        RemRoutes.review(
                            deckId = id,
                            customMode = customMode,
                            customValue = customValue,
                        ),
                    ) {
                        launchSingleTop = true
                    }
                },
                onOpenSubdeck = { subId ->
                    navController.navigate(RemRoutes.deckDetail(subId))
                },
                onAddCard = { id ->
                    navController.navigate(RemRoutes.capture(deckId = id)) {
                        launchSingleTop = true
                    }
                },
                onEditCard = { id, cardId ->
                    navController.navigate(RemRoutes.capture(deckId = id, cardId = cardId)) {
                        launchSingleTop = true
                    }
                },
                services = services,
            )
        }

        composable(RemRoutes.STATS) {
            StatsScreen(
                onOpenSettings = {
                    navController.navigate(RemRoutes.SETTINGS) { launchSingleTop = true }
                },
            )
        }

        composable(RemRoutes.SEARCH) {
            SearchScreen(
                onOpenDeck = { deckId ->
                    navController.navigate(RemRoutes.deckDetail(deckId)) {
                        launchSingleTop = true
                    }
                },
                onEditCard = { cardId ->
                    navController.navigate(RemRoutes.capture(cardId = cardId)) {
                        launchSingleTop = true
                    }
                },
                onOpenSettings = {
                    navController.navigate(RemRoutes.SETTINGS) { launchSingleTop = true }
                },
                onCreateDeck = onRequestCreateDeckFromOutside,
            )
        }

        composable(RemRoutes.SETTINGS) {
            SettingsScreen(
                onBack = { navController.popBackStack() },
                oauthManager = oauthManager,
            )
        }

        composable(
            route = RemRoutes.REVIEW,
            arguments = listOf(
                navArgument(RemRoutes.REVIEW_ARG_DECK_ID) {
                    type = NavType.StringType
                    nullable = true
                    defaultValue = null
                },
                navArgument(RemRoutes.REVIEW_ARG_CUSTOM_MODE) {
                    type = NavType.StringType
                    nullable = true
                    defaultValue = null
                },
                navArgument(RemRoutes.REVIEW_ARG_CUSTOM_VALUE) {
                    type = NavType.StringType
                    nullable = true
                    defaultValue = null
                },
            ),
        ) { backStackEntry ->
            val rawDeckId = backStackEntry.arguments?.getString(RemRoutes.REVIEW_ARG_DECK_ID)
            val deckId = rawDeckId?.let { Uri.decode(it) }?.takeIf { it.isNotBlank() }
            val customMode = backStackEntry.arguments
                ?.getString(RemRoutes.REVIEW_ARG_CUSTOM_MODE)
                ?.let { name -> runCatching { CustomStudyModeModel.valueOf(name) }.getOrNull() }
            val customValue = backStackEntry.arguments
                ?.getString(RemRoutes.REVIEW_ARG_CUSTOM_VALUE)
                ?.toUIntOrNull()

            ReviewScreen(
                onClose = { navController.popBackStack() },
                onEditCard = { cardDeckId, cardId ->
                    navController.navigate(RemRoutes.capture(deckId = cardDeckId, cardId = cardId)) {
                        launchSingleTop = true
                    }
                },
                deckId = deckId,
                customMode = customMode,
                customValue = customValue,
                reloadToken = reviewReloadToken,
                onRenderLightbox = { request, onDismiss ->
                    RemImageLightboxDialog(
                        assetHash = request.assetHash,
                        occlusionJson = request.occlusionJson,
                        isRevealed = request.isRevealed,
                        clozeIndex = null,
                        imageLoader = imageLoader,
                        onDismiss = onDismiss,
                    )
                },
                services = services,
            )
        }

        composable(
            route = RemRoutes.CAPTURE,
            arguments = listOf(
                navArgument(RemRoutes.CAPTURE_ARG_DECK_ID) {
                    type = NavType.StringType
                    nullable = true
                    defaultValue = null
                },
                navArgument(RemRoutes.CAPTURE_ARG_CARD_ID) {
                    type = NavType.StringType
                    nullable = true
                    defaultValue = null
                },
            ),
        ) { backStackEntry ->
            val deckId = backStackEntry.arguments
                ?.getString(RemRoutes.CAPTURE_ARG_DECK_ID)
                ?.let { Uri.decode(it) }
                ?.takeIf { it.isNotBlank() }
            val cardId = backStackEntry.arguments
                ?.getString(RemRoutes.CAPTURE_ARG_CARD_ID)
                ?.let { Uri.decode(it) }
                ?.takeIf { it.isNotBlank() }

            QuickCaptureScreen(
                initialDeckId = deckId,
                editingCardId = cardId,
                onDismiss = { navController.popBackStack() },
                onCardSaved = onCardSaved,
            )
        }

        composable(RemRoutes.IMPORT_APKG) {
            ImportApkgScreen(
                onNavigateBack = { navController.popBackStack() },
                onShowToast = onShowToast,
            )
        }
    }
}

@Composable
private fun RemNavigationBar(
    currentRoute: String?,
    dueBadgeText: String?,
    onSelectDestination: (RemTopLevelDestination) -> Unit,
) {
    val colors = RemThemeTokens.colors
    val dividerColor = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f)
    Column(modifier = Modifier.fillMaxWidth()) {
        HorizontalDivider(
            thickness = RemLayout.hairline,
            color = dividerColor,
        )
        NavigationBar(
            containerColor = colors.chrome,
            contentColor = colors.text,
            tonalElevation = 0.dp,
            modifier = Modifier.testTag("nav.bottomBar"),
        ) {
            RemTopLevelDestination.entries.forEach { destination ->
                val selected = currentRoute == destination.route
                NavigationBarItem(
                    selected = selected,
                    onClick = { onSelectDestination(destination) },
                    icon = {
                        NavDestinationIcon(
                            destination = destination,
                            selected = selected,
                            dueBadgeText = if (destination == RemTopLevelDestination.Today) dueBadgeText else null,
                        )
                    },
                    label = { NavDestinationLabel(destination.label, selected) },
                    colors = NavigationBarItemDefaults.colors(
                        selectedIconColor = MaterialTheme.colorScheme.onPrimaryContainer,
                        selectedTextColor = MaterialTheme.colorScheme.onPrimaryContainer,
                        indicatorColor = colors.accentTint,
                        unselectedIconColor = colors.muted,
                        unselectedTextColor = colors.muted,
                    ),
                    modifier = Modifier.testTag("nav.tab.${destination.route}"),
                )
            }
        }
    }
}

@Composable
private fun RemNavigationRail(
    currentRoute: String?,
    dueBadgeText: String?,
    onSelectDestination: (RemTopLevelDestination) -> Unit,
    onOpenSettings: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    NavigationRail(
        containerColor = colors.chrome,
        contentColor = colors.text,
        modifier = Modifier
            .fillMaxHeight()
            .testTag("nav.rail"),
    ) {
        Spacer(modifier = Modifier.padding(top = 12.dp))
        RemTopLevelDestination.entries.forEach { destination ->
            val selected = currentRoute == destination.route
            NavigationRailItem(
                selected = selected,
                onClick = { onSelectDestination(destination) },
                icon = {
                    NavDestinationIcon(
                        destination = destination,
                        selected = selected,
                        dueBadgeText = if (destination == RemTopLevelDestination.Today) dueBadgeText else null,
                    )
                },
                label = { NavDestinationLabel(destination.label, selected) },
                colors = NavigationRailItemDefaults.colors(
                    selectedIconColor = MaterialTheme.colorScheme.onPrimaryContainer,
                    selectedTextColor = MaterialTheme.colorScheme.onPrimaryContainer,
                    indicatorColor = colors.accentTint,
                    unselectedIconColor = colors.muted,
                    unselectedTextColor = colors.muted,
                ),
                modifier = Modifier.testTag("nav.tab.${destination.route}"),
            )
        }
        Spacer(modifier = Modifier.weight(1f))
        IconButton(
            onClick = onOpenSettings,
            modifier = Modifier
                .padding(bottom = 12.dp)
                .navigationBarsPadding()
                .testTag("nav.railSettings"),
        ) {
            Icon(
                imageVector = Icons.Outlined.Settings,
                contentDescription = "Settings",
                tint = colors.text,
            )
        }
    }
}

@Composable
private fun NavDestinationLabel(label: String, selected: Boolean) {
    Text(
        text = label,
        fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
        maxLines = 1,
    )
}

@Composable
private fun NavDestinationIcon(
    destination: RemTopLevelDestination,
    selected: Boolean,
    dueBadgeText: String?,
) {
    val colors = RemThemeTokens.colors
    val icon: ImageVector = when (destination) {
        RemTopLevelDestination.Today -> if (selected) Icons.Filled.Today else Icons.Outlined.Today
        RemTopLevelDestination.Decks -> if (selected) Icons.Filled.Style else Icons.Outlined.Style
        RemTopLevelDestination.Stats -> if (selected) Icons.Filled.BarChart else Icons.Outlined.BarChart
        RemTopLevelDestination.Search -> if (selected) Icons.Filled.Search else Icons.Outlined.Search
    }

    // Material adds horizontal padding to the measured icon slot for its indicator.
    // Keep the pill inside an 80dp tab while letting the centered badge grow with text.
    val slot = if (dueBadgeText == null) Modifier else Modifier.width(32.dp).wrapContentWidth(unbounded = true)
    Row(
        modifier = slot,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Icon(imageVector = icon, contentDescription = destination.label)
        if (dueBadgeText != null) {
            Badge(
                containerColor = colors.accent,
                contentColor = colors.onAccent,
                modifier = Modifier.testTag("nav.todayDueBadge"),
            ) {
                Text(
                    text = dueBadgeText,
                    style = MaterialTheme.typography.labelSmall.tabularNums(),
                    maxLines = 1,
                )
            }
        }
    }
}
