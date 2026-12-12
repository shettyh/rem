package com.shettyh.rem.sync

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import com.shettyh.rem.ui.navigation.RemRoutes

/**
 * Dedicated OAuth redirect trampoline (`exported="true"`, `noHistory="true"`, `launchMode="singleTop"`).
 *
 * Strictly owns `rem://auth/callback` and `rem://auth/callback/` — cleanly partitioned from
 * `MainActivity`'s `rem://today` and `rem://review` deep-link filters. Forwards valid OAuth
 * callbacks back to `MainActivity` with `FLAG_ACTIVITY_CLEAR_TOP | FLAG_ACTIVITY_SINGLE_TOP`
 * so Chrome Custom Tabs closes cleanly and `MainActivity.onCreate`/`onNewIntent` consumes the
 * callback before `ON_RESUME` dismissal reset runs.
 */
class OAuthRedirectActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)
        finish()
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        handleIncomingIntent(intent)
        finish()
    }

    private fun handleIncomingIntent(incoming: Intent?) {
        val callbackUri = incoming?.data?.takeIf { isValidCallbackUri(it) } ?: return
        val forward = buildForwardIntent(this, callbackUri)
        try {
            startActivity(forward)
        } catch (_: ActivityNotFoundException) {
            val fallback = packageManager.getLaunchIntentForPackage(packageName)?.apply {
                action = ACTION_OAUTH_CALLBACK
                data = callbackUri
                putExtra(EXTRA_OAUTH_CALLBACK_URI, callbackUri.toString())
                addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            if (fallback != null) {
                runCatching { startActivity(fallback) }
            }
        }
    }

    companion object {
        const val ACTION_OAUTH_CALLBACK = "com.shettyh.rem.action.OAUTH_CALLBACK"
        const val EXTRA_OAUTH_CALLBACK_URI = "com.shettyh.rem.extra.OAUTH_CALLBACK_URI"
        const val MAIN_ACTIVITY_CLASS_NAME = "com.shettyh.rem.MainActivity"

        fun isValidCallbackUri(uri: Uri?): Boolean {
            if (uri == null) return false
            val scheme = uri.scheme?.lowercase() ?: return false
            val host = uri.host?.lowercase() ?: return false
            val path = uri.path ?: return false
            return scheme == RemRoutes.DEEP_LINK_SCHEME &&
                host == RemRoutes.DEEP_LINK_HOST_AUTH &&
                (path == RemRoutes.DEEP_LINK_PATH_AUTH_CALLBACK ||
                    path == "${RemRoutes.DEEP_LINK_PATH_AUTH_CALLBACK}/")
        }

        fun buildForwardIntent(context: Context, callbackUri: Uri): Intent =
            Intent(ACTION_OAUTH_CALLBACK).apply {
                setClassName(context, MAIN_ACTIVITY_CLASS_NAME)
                data = callbackUri
                putExtra(EXTRA_OAUTH_CALLBACK_URI, callbackUri.toString())
                addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }

        /**
         * Extract a validated `rem://auth/callback` URI from an intent forwarded to `MainActivity`.
         */
        fun extractCallbackUri(intent: Intent?): Uri? {
            if (intent == null) return null
            val fromExtra = intent.getStringExtra(EXTRA_OAUTH_CALLBACK_URI)
                ?.takeIf { it.isNotBlank() }
                ?.let { runCatching { Uri.parse(it) }.getOrNull() }
                ?.takeIf { isValidCallbackUri(it) }
            if (fromExtra != null) return fromExtra

            val fromData = intent.data?.takeIf { isValidCallbackUri(it) }
            if (fromData != null) return fromData
            return null
        }

        /**
         * Scrub the OAuth callback from `MainActivity`'s intent once consumed so activity
         * recreation on configuration change never replays a stale callback.
         */
        fun clearCallbackFromIntent(intent: Intent?) {
            if (intent == null) return
            intent.removeExtra(EXTRA_OAUTH_CALLBACK_URI)
            if (isValidCallbackUri(intent.data)) {
                intent.data = null
            }
            if (intent.action == ACTION_OAUTH_CALLBACK) {
                intent.action = Intent.ACTION_MAIN
            }
        }
    }
}
