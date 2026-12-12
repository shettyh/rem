package com.shettyh.rem.widget

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.LocalContext
import androidx.glance.LocalSize
import androidx.glance.action.Action
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.background
import androidx.glance.color.ColorProvider
import androidx.glance.currentState
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxHeight
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.state.PreferencesGlanceStateDefinition
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import com.shettyh.rem.contracts.RemAppServicesProvider
import com.shettyh.rem.ui.theme.RemDarkColors
import com.shettyh.rem.ui.theme.RemDeckPalette
import com.shettyh.rem.ui.theme.RemLightColors

enum class WidgetLayoutMode {
    Auto,
    Small,
    Medium,
}

/**
 * Quiet Paper Jetpack Glance Home Screen widget supporting both Compact/Small (due count + streak
 * -> `rem://review`) and Medium (due count + top 3 due decks -> `rem://review?deck=<id>`) sizes.
 */
open class GlanceDueWidget(
    private val layoutMode: WidgetLayoutMode = WidgetLayoutMode.Auto,
) : GlanceAppWidget() {

    override val stateDefinition = PreferencesGlanceStateDefinition

    override val sizeMode: SizeMode = SizeMode.Responsive(
        setOf(SMALL_SIZE, MEDIUM_SIZE),
    )

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val fallbackSnapshot = WidgetSnapshotStore.read(context)
        provideContent {
            val prefs = currentState<Preferences>()
            val snapshot = WidgetSnapshot.decode(prefs[SNAPSHOT_PREF_KEY]) ?: fallbackSnapshot
            val nowMs = System.currentTimeMillis()
            val displayState = WidgetDisplayState.resolve(snapshot, nowMs)
            val size = LocalSize.current
            val renderMedium = when (layoutMode) {
                WidgetLayoutMode.Small -> false
                WidgetLayoutMode.Medium -> true
                WidgetLayoutMode.Auto -> size.width >= MEDIUM_BREAKPOINT_WIDTH
            }

            if (renderMedium) {
                MediumDueWidgetContent(displayState)
            } else {
                SmallDueWidgetContent(displayState)
            }
        }
    }

    companion object {
        val SNAPSHOT_PREF_KEY = stringPreferencesKey("widget_snapshot_json")
        val SMALL_SIZE = DpSize(110.dp, 110.dp)
        val MEDIUM_SIZE = DpSize(250.dp, 110.dp)
        val MEDIUM_BREAKPOINT_WIDTH = 220.dp
    }
}

/**
 * Dedicated Medium Decks widget variant backed by `rem_decks_widget_info.xml`.
 */
class GlanceDecksWidget : GlanceDueWidget(WidgetLayoutMode.Medium)

/**
 * Receiver wired to `res/xml/rem_due_widget_info.xml` in `AndroidManifest.xml`.
 */
class GlanceDueWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = GlanceDueWidget(WidgetLayoutMode.Auto)

    override fun onEnabled(context: Context) {
        super.onEnabled(context)
        MidnightRolloverScheduler(context).scheduleNextMidnight()
        (context.applicationContext as? RemAppServicesProvider)
            ?.appServices
            ?.widgetRefreshTrigger
            ?.requestRefreshAsync()
    }
}

/**
 * Receiver wired to `res/xml/rem_decks_widget_info.xml` in `AndroidManifest.xml`.
 */
class GlanceDecksWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = GlanceDecksWidget()

    override fun onEnabled(context: Context) {
        super.onEnabled(context)
        MidnightRolloverScheduler(context).scheduleNextMidnight()
        (context.applicationContext as? RemAppServicesProvider)
            ?.appServices
            ?.widgetRefreshTrigger
            ?.requestRefreshAsync()
    }
}

private object WidgetColors {
    val bg = ColorProvider(day = RemLightColors.bg, night = RemDarkColors.bg)
    val bgInset = ColorProvider(day = RemLightColors.bgInset, night = RemDarkColors.surfaceInset)
    val border = ColorProvider(day = RemLightColors.border, night = RemDarkColors.border)
    val text = ColorProvider(day = RemLightColors.text, night = RemDarkColors.text)
    val muted = ColorProvider(day = RemLightColors.muted, night = RemDarkColors.muted)
    val faint = ColorProvider(day = RemLightColors.faint, night = RemDarkColors.faint)
    val accent = ColorProvider(day = RemLightColors.accent, night = RemDarkColors.accent)
    val onAccent = ColorProvider(day = RemLightColors.onAccent, night = RemDarkColors.onAccent)
    val accentTint = ColorProvider(day = RemLightColors.accentTint, night = RemDarkColors.accentTint)
    val good = ColorProvider(day = RemLightColors.good, night = RemDarkColors.good)
    val hard = ColorProvider(day = RemLightColors.hard, night = RemDarkColors.hard)
}

@Composable
private fun deepLinkAction(uri: Uri): Action {
    val context = LocalContext.current
    val intent = Intent(Intent.ACTION_VIEW, uri).apply {
        setPackage(context.packageName)
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
    }
    return actionStartActivity(intent)
}

@Composable
private fun SmallDueWidgetContent(state: WidgetDisplayState) {
    Column(
        modifier = GlanceModifier
            .fillMaxSize()
            .background(WidgetColors.bg)
            .cornerRadius(20.dp)
            .clickable(deepLinkAction(state.primaryUri))
            .padding(14.dp),
        verticalAlignment = Alignment.Top,
        horizontalAlignment = Alignment.Start,
    ) {
        Row(
            modifier = GlanceModifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "rem",
                style = TextStyle(
                    color = WidgetColors.text,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Bold,
                ),
            )
            Spacer(modifier = GlanceModifier.defaultWeight())
            if (state.streakDays > 0) {
                StreakBadge(streakDays = state.streakDays)
            }
        }

        Spacer(modifier = GlanceModifier.defaultWeight())

        when (state) {
            is WidgetDisplayState.StaleAcrossMidnight -> {
                Text(
                    text = "New day",
                    style = TextStyle(
                        color = WidgetColors.text,
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                    maxLines = 1,
                )
                Spacer(modifier = GlanceModifier.height(2.dp))
                Text(
                    text = "Tap to check due",
                    style = TextStyle(
                        color = WidgetColors.muted,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                    ),
                    maxLines = 1,
                )
            }

            is WidgetDisplayState.DueCards -> {
                Text(
                    text = state.totalDue.toString(),
                    style = TextStyle(
                        color = WidgetColors.text,
                        fontSize = 34.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                    maxLines = 1,
                )
                Text(
                    text = if (state.totalDue == 1) "card due" else "cards due",
                    style = TextStyle(
                        color = WidgetColors.muted,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                    ),
                    maxLines = 1,
                )
                Spacer(modifier = GlanceModifier.height(6.dp))
                val footer = if (state.newDue > 0) {
                    "~${state.estimatedMinutes}m · ${state.newDue} new"
                } else {
                    "~${state.estimatedMinutes}m · Review"
                }
                Text(
                    text = footer,
                    style = TextStyle(
                        color = WidgetColors.accent,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                    ),
                    maxLines = 1,
                )
            }

            is WidgetDisplayState.CaughtUp -> {
                Text(
                    text = "All caught up",
                    style = TextStyle(
                        color = WidgetColors.good,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                    maxLines = 1,
                )
                Spacer(modifier = GlanceModifier.height(2.dp))
                Text(
                    text = if (state.reviewedToday > 0) {
                        "${state.reviewedToday} reviewed today"
                    } else {
                        "Nothing due today"
                    },
                    style = TextStyle(
                        color = WidgetColors.muted,
                        fontSize = 11.sp,
                    ),
                    maxLines = 1,
                )
            }

            is WidgetDisplayState.EmptyCollection -> {
                Text(
                    text = "Quiet study",
                    style = TextStyle(
                        color = WidgetColors.text,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                    maxLines = 1,
                )
                Spacer(modifier = GlanceModifier.height(2.dp))
                Text(
                    text = "Open rem to add a deck",
                    style = TextStyle(
                        color = WidgetColors.muted,
                        fontSize = 11.sp,
                    ),
                    maxLines = 2,
                )
            }
        }
    }
}

@Composable
private fun MediumDueWidgetContent(state: WidgetDisplayState) {
    Row(
        modifier = GlanceModifier
            .fillMaxSize()
            .background(WidgetColors.bg)
            .cornerRadius(20.dp)
            .clickable(deepLinkAction(WidgetDeepLinks.todayUri()))
            .padding(14.dp),
        verticalAlignment = Alignment.Top,
    ) {
        // Left column: Summary + CTA
        Column(
            modifier = GlanceModifier
                .defaultWeight()
                .fillMaxHeight(),
            verticalAlignment = Alignment.Top,
            horizontalAlignment = Alignment.Start,
        ) {
            Row(
                modifier = GlanceModifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "rem",
                    style = TextStyle(
                        color = WidgetColors.text,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                )
                if (state.streakDays > 0) {
                    Spacer(modifier = GlanceModifier.width(6.dp))
                    StreakBadge(streakDays = state.streakDays)
                }
            }

            Spacer(modifier = GlanceModifier.defaultWeight())

            when (state) {
                is WidgetDisplayState.StaleAcrossMidnight -> {
                    Text(
                        text = "New day",
                        style = TextStyle(
                            color = WidgetColors.text,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                        maxLines = 1,
                    )
                    Text(
                        text = "Tap to check due",
                        style = TextStyle(
                            color = WidgetColors.muted,
                            fontSize = 11.sp,
                        ),
                        maxLines = 1,
                    )
                    Spacer(modifier = GlanceModifier.height(8.dp))
                    SecondaryPillButton(label = "Open rem", uri = WidgetDeepLinks.todayUri())
                }

                is WidgetDisplayState.DueCards -> {
                    Row(verticalAlignment = Alignment.Bottom) {
                        Text(
                            text = state.totalDue.toString(),
                            style = TextStyle(
                                color = WidgetColors.text,
                                fontSize = 32.sp,
                                fontWeight = FontWeight.Bold,
                            ),
                            maxLines = 1,
                        )
                        Spacer(modifier = GlanceModifier.width(4.dp))
                        Text(
                            text = "due",
                            style = TextStyle(
                                color = WidgetColors.muted,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Medium,
                            ),
                            maxLines = 1,
                        )
                    }
                    Text(
                        text = "~${state.estimatedMinutes} min · ${state.reviewedToday} done",
                        style = TextStyle(
                            color = WidgetColors.faint,
                            fontSize = 11.sp,
                        ),
                        maxLines = 1,
                    )
                    Spacer(modifier = GlanceModifier.height(8.dp))
                    PrimaryPillButton(label = "Review", uri = WidgetDeepLinks.reviewUri())
                }

                is WidgetDisplayState.CaughtUp -> {
                    Text(
                        text = "All caught up",
                        style = TextStyle(
                            color = WidgetColors.good,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                        maxLines = 1,
                    )
                    Text(
                        text = if (state.reviewedToday > 0) {
                            "${state.reviewedToday} reviewed today"
                        } else {
                            "Ready when you are"
                        },
                        style = TextStyle(
                            color = WidgetColors.muted,
                            fontSize = 11.sp,
                        ),
                        maxLines = 1,
                    )
                    Spacer(modifier = GlanceModifier.height(8.dp))
                    SecondaryPillButton(label = "Open Today", uri = WidgetDeepLinks.todayUri())
                }

                is WidgetDisplayState.EmptyCollection -> {
                    Text(
                        text = "No decks yet",
                        style = TextStyle(
                            color = WidgetColors.text,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                        maxLines = 1,
                    )
                    Text(
                        text = "Create or import a deck in rem.",
                        style = TextStyle(
                            color = WidgetColors.muted,
                            fontSize = 11.sp,
                        ),
                        maxLines = 2,
                    )
                }
            }
        }

        // Divider
        Box(
            modifier = GlanceModifier
                .padding(horizontal = 10.dp, vertical = 2.dp)
                .width(1.dp)
                .fillMaxHeight()
                .background(WidgetColors.border),
        ) {}

        // Right column: Top 3 due decks
        Column(
            modifier = GlanceModifier
                .defaultWeight()
                .fillMaxHeight(),
            verticalAlignment = Alignment.Top,
            horizontalAlignment = Alignment.Start,
        ) {
            Text(
                text = "DECKS",
                style = TextStyle(
                    color = WidgetColors.faint,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                ),
            )
            Spacer(modifier = GlanceModifier.height(6.dp))

            when (state) {
                is WidgetDisplayState.StaleAcrossMidnight -> {
                    Spacer(modifier = GlanceModifier.defaultWeight())
                    Text(
                        text = "Open rem to refresh today’s due counts.",
                        style = TextStyle(
                            color = WidgetColors.muted,
                            fontSize = 11.sp,
                        ),
                        maxLines = 3,
                    )
                    Spacer(modifier = GlanceModifier.defaultWeight())
                }

                is WidgetDisplayState.DueCards -> {
                    if (state.topDecks.isEmpty()) {
                        Text(
                            text = "Tap Review to start.",
                            style = TextStyle(
                                color = WidgetColors.muted,
                                fontSize = 11.sp,
                            ),
                            maxLines = 2,
                        )
                    } else {
                        state.topDecks.take(WidgetSnapshot.MEDIUM_MAX_DECKS).forEach { deck ->
                            DeckDueRow(deck = deck)
                            Spacer(modifier = GlanceModifier.height(4.dp))
                        }
                    }
                }

                is WidgetDisplayState.CaughtUp -> {
                    Spacer(modifier = GlanceModifier.defaultWeight())
                    Text(
                        text = "No cards due across ${state.totalDecks} ${if (state.totalDecks == 1) "deck" else "decks"}.",
                        style = TextStyle(
                            color = WidgetColors.muted,
                            fontSize = 11.sp,
                        ),
                        maxLines = 3,
                    )
                    Spacer(modifier = GlanceModifier.defaultWeight())
                }

                is WidgetDisplayState.EmptyCollection -> {
                    Spacer(modifier = GlanceModifier.defaultWeight())
                    Text(
                        text = "Your decks will appear here.",
                        style = TextStyle(
                            color = WidgetColors.muted,
                            fontSize = 11.sp,
                        ),
                        maxLines = 3,
                    )
                    Spacer(modifier = GlanceModifier.defaultWeight())
                }
            }
        }
    }
}

@Composable
private fun DeckDueRow(deck: WidgetDeckSummary) {
    val destination = if (deck.dueCount > 0) {
        WidgetDeepLinks.reviewUri(deck.id)
    } else {
        WidgetDeepLinks.todayUri()
    }
    val deckTint = RemDeckPalette.parseHexColor(deck.color)
    val dotProvider = ColorProvider(day = deckTint, night = deckTint)
    val emoji = deck.icon?.trim()?.takeIf { it.isNotEmpty() }

    Row(
        modifier = GlanceModifier
            .fillMaxWidth()
            .cornerRadius(8.dp)
            .clickable(deepLinkAction(destination))
            .padding(vertical = 3.dp, horizontal = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (emoji != null) {
            Text(
                text = emoji,
                style = TextStyle(fontSize = 12.sp),
                maxLines = 1,
            )
        } else {
            Box(
                modifier = GlanceModifier
                    .size(8.dp)
                    .cornerRadius(4.dp)
                    .background(dotProvider),
            ) {}
        }
        Spacer(modifier = GlanceModifier.width(6.dp))
        Text(
            text = WidgetSnapshot.formatDeckDisplayPath(deck.name),
            style = TextStyle(
                color = WidgetColors.text,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
            ),
            maxLines = 1,
            modifier = GlanceModifier.defaultWeight(),
        )
        Spacer(modifier = GlanceModifier.width(4.dp))
        Text(
            text = deck.dueCount.toString(),
            style = TextStyle(
                color = if (deck.dueCount > 0) WidgetColors.accent else WidgetColors.faint,
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
            ),
            maxLines = 1,
        )
    }
}

@Composable
private fun StreakBadge(streakDays: Int) {
    Box(
        modifier = GlanceModifier
            .background(WidgetColors.bgInset)
            .cornerRadius(10.dp)
            .padding(horizontal = 6.dp, vertical = 2.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = "${streakDays}d",
            style = TextStyle(
                color = WidgetColors.hard,
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
            ),
            maxLines = 1,
        )
    }
}

@Composable
private fun PrimaryPillButton(label: String, uri: Uri) {
    Box(
        modifier = GlanceModifier
            .background(WidgetColors.accent)
            .cornerRadius(14.dp)
            .clickable(deepLinkAction(uri))
            .padding(horizontal = 12.dp, vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            style = TextStyle(
                color = WidgetColors.onAccent,
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
            ),
            maxLines = 1,
        )
    }
}

@Composable
private fun SecondaryPillButton(label: String, uri: Uri) {
    Box(
        modifier = GlanceModifier
            .background(WidgetColors.accentTint)
            .cornerRadius(14.dp)
            .clickable(deepLinkAction(uri))
            .padding(horizontal = 11.dp, vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            style = TextStyle(
                color = WidgetColors.accent,
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
            ),
            maxLines = 1,
        )
    }
}
