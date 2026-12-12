package com.shettyh.rem

import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.contracts.RemAppServicesProvider
import com.shettyh.rem.features.settings.LocalRemOAuthManager
import com.shettyh.rem.markdown.LocalRemImageLoader
import com.shettyh.rem.sync.OAuthManager
import com.shettyh.rem.ui.navigation.AppHardwareShortcut
import com.shettyh.rem.ui.navigation.DeepLinkRouter
import com.shettyh.rem.ui.navigation.RemNavHost
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.flow.MutableSharedFlow

/**
 * Single-top edge-to-edge host Activity for rem.
 *
 * Critical lifecycle ordering:
 * 1. [onCreate] and [onNewIntent] pass incoming intents to [OAuthManager.handleRedirectIntent]
 *    synchronously **before** [onResume] executes [OAuthManager.onHostActivityResumed], ensuring
 *    forwarded `rem://auth/callback` intents are never misclassified as Custom Tab dismissals.
 * 2. Non-OAuth intents (`rem://today`, `rem://review`, `.apkg`/`.colpkg` `ACTION_VIEW`) are
 *    parsed and queued safely through [DeepLinkRouter.enqueueFromIntent].
 * 3. Hardware keyboard shortcuts (`Ctrl+N`, `Ctrl+K`, `Ctrl+,`) are forwarded to [RemNavHost].
 */
class MainActivity : ComponentActivity() {

    private val hardwareShortcuts = MutableSharedFlow<AppHardwareShortcut>(extraBufferCapacity = 8)

    private val remApplication: RemApplication?
        get() = application as? RemApplication

    private val appServices: RemAppServices
        get() = (application as? RemAppServicesProvider)?.appServices
            ?: error("Application must implement RemAppServicesProvider")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        // Attach ProcessLifecycleOwner foreground sync/billing observers lazily once MainActivity boots.
        remApplication?.ensureForegroundCoordinatorsAttached()

        // Must run before onResume() invokes OAuthManager.onHostActivityResumed().
        consumeIncomingIntent(intent)

        val services = appServices
        val imageLoader = remApplication?.imageLoader
        val oauthManager = remApplication?.oauthManager

        setContent {
            val preferences by services.appPreferences.preferences.collectAsStateWithLifecycle()
            val darkTheme = when (preferences.appearance) {
                AppAppearance.System -> isSystemInDarkTheme()
                AppAppearance.Light -> false
                AppAppearance.Dark -> true
            }

            LaunchedEffect(darkTheme) {
                enableEdgeToEdge(
                    statusBarStyle = SystemBarStyle.auto(
                        lightScrim = Color.TRANSPARENT,
                        darkScrim = Color.TRANSPARENT,
                        detectDarkMode = { darkTheme },
                    ),
                    navigationBarStyle = SystemBarStyle.auto(
                        lightScrim = Color.TRANSPARENT,
                        darkScrim = Color.TRANSPARENT,
                        detectDarkMode = { darkTheme },
                    ),
                )
            }

            CompositionLocalProvider(
                LocalRemAppServices provides services,
                LocalRemImageLoader provides imageLoader,
                LocalRemOAuthManager provides oauthManager,
            ) {
                RemTheme(
                    appearance = preferences.appearance,
                    cardTextSize = preferences.cardTextSize,
                ) {
                    RemNavHost(
                        hardwareShortcuts = hardwareShortcuts,
                        services = services,
                        oauthManager = oauthManager,
                    )
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // Must run before onResume() invokes OAuthManager.onHostActivityResumed().
        consumeIncomingIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        remApplication?.oauthManager?.onHostActivityResumed()
    }

    override fun onKeyShortcut(keyCode: Int, event: KeyEvent): Boolean {
        if (dispatchHardwareShortcut(keyCode)) {
            return true
        }
        return super.onKeyShortcut(keyCode, event)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if ((event.isCtrlPressed || event.isMetaPressed) && dispatchHardwareShortcut(keyCode)) {
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun dispatchHardwareShortcut(keyCode: Int): Boolean {
        val shortcut = when (keyCode) {
            KeyEvent.KEYCODE_N -> AppHardwareShortcut.QuickCapture
            KeyEvent.KEYCODE_K -> AppHardwareShortcut.GlobalSearch
            KeyEvent.KEYCODE_COMMA -> AppHardwareShortcut.OpenSettings
            else -> null
        } ?: return false
        hardwareShortcuts.tryEmit(shortcut)
        return true
    }

    private fun consumeIncomingIntent(incoming: Intent?) {
        if (incoming == null) return
        val oauthHandled = remApplication?.oauthManager?.handleRedirectIntent(incoming) ?: false
        if (oauthHandled) return

        DeepLinkRouter.enqueueFromIntent(
            intent = incoming,
            queue = appServices.importHandoffQueue,
        )
    }
}
