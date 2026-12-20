package com.shettyh.rem.widget

import android.content.Context
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.glance.state.PreferencesGlanceStateDefinition
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.RemEngine
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.ZoneId

/**
 * Refreshes [GlanceDueWidget] and [GlanceDecksWidget] instances from [RemEngine.getTodaySummary],
 * persists the atomic [WidgetSnapshot] (with `calendarDay`), and schedules the next inexact
 * midnight rollover alarm (`startOfTomorrow + 5s`).
 */
class GlanceWidgetUpdater(
    private val context: Context,
    private val engineProvider: () -> RemEngine,
    private val rolloverScheduler: MidnightRolloverScheduler = MidnightRolloverScheduler(context),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + ioDispatcher),
    private val clock: () -> Long = { System.currentTimeMillis() },
    private val zoneIdProvider: () -> ZoneId = { ZoneId.systemDefault() },
    private val widgetPushHandler: (suspend (Context, WidgetSnapshot) -> Unit)? = null,
) : WidgetRefreshTrigger {

    private val appContext = context.applicationContext

    override suspend fun refreshWidgets() {
        withContext(ioDispatcher) {
            val nowMs = clock()
            val zoneId = zoneIdProvider()
            val summary = engineProvider().getTodaySummary(nowMs)
            val snapshot = WidgetSnapshot.fromTodaySummary(summary, nowMs, zoneId)
            WidgetSnapshotStore.write(appContext, snapshot)

            val pusher = widgetPushHandler ?: ::pushSnapshotToGlanceWidgets
            runCatching { pusher(appContext, snapshot) }

            runCatching { rolloverScheduler.scheduleNextMidnight(nowMs, zoneId) }
        }
    }

    override fun requestRefreshAsync() {
        scope.launch {
            runCatching { refreshWidgets() }
        }
    }

    private suspend fun pushSnapshotToGlanceWidgets(context: Context, snapshot: WidgetSnapshot) {
        val encoded = WidgetSnapshot.encode(snapshot)
        updateWidgetsOfClass(context, GlanceDueWidget(), GlanceDueWidget::class.java, encoded)
        updateWidgetsOfClass(context, GlanceDecksWidget(), GlanceDecksWidget::class.java, encoded)
    }

    private suspend fun <T : GlanceAppWidget> updateWidgetsOfClass(
        context: Context,
        widget: T,
        widgetClass: Class<T>,
        encodedSnapshot: String,
    ) {
        val manager = GlanceAppWidgetManager(context)
        val glanceIds = manager.getGlanceIds(widgetClass)
        for (glanceId in glanceIds) {
            updateAppWidgetState(context, PreferencesGlanceStateDefinition, glanceId) { prefs ->
                prefs.toMutablePreferences().apply {
                    this[GlanceDueWidget.SNAPSHOT_PREF_KEY] = encodedSnapshot
                }
            }
            widget.update(context, glanceId)
        }
    }
}
