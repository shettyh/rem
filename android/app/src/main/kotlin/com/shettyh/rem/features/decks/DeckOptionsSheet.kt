package com.shettyh.rem.features.decks

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.DeckFsrsStatusModel
import com.shettyh.rem.ffi.DeckIconPatch
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ffi.DeckSettingsPatch
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ffi.InsertionOrderModel
import com.shettyh.rem.ffi.LeechActionModel
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemSectionHeader
import com.shettyh.rem.ui.theme.RemDeckPalette
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * Full deck configuration sheet exposing deck identity (name, emoji icon via [DeckIconPatch], color),
 * every [DeckSettingsPatch] field, personalized FSRS-7 optimization (`getDeckFsrsStatus`,
 * `optimizeDeckFsrs`, `resetDeckFsrs`), and destructive deck/subtree deletion with confirmation.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun DeckOptionsSheet(
    deckId: String,
    allSummaries: List<DeckSummaryModel>,
    engine: RemEngine,
    syncCoordinator: SyncCoordinator,
    widgetRefreshTrigger: WidgetRefreshTrigger,
    onDismiss: () -> Unit,
    onSaved: (DeckModel) -> Unit,
    onDeleted: () -> Unit,
    clock: () -> Long = System::currentTimeMillis,
) {
    val colors = RemThemeTokens.colors
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var dismissLocked by remember { mutableStateOf(false) }

    ModalBottomSheet(
        onDismissRequest = { if (!dismissLocked) onDismiss() },
        sheetState = sheetState,
        containerColor = colors.surface,
    ) {
        DeckOptionsSheetContent(
            deckId = deckId,
            allSummaries = allSummaries,
            engine = engine,
            syncCoordinator = syncCoordinator,
            widgetRefreshTrigger = widgetRefreshTrigger,
            onDismiss = onDismiss,
            onSaved = onSaved,
            onDeleted = onDeleted,
            onBusyChanged = { dismissLocked = it },
            clock = clock,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun DeckOptionsSheetContent(
    deckId: String,
    allSummaries: List<DeckSummaryModel>,
    engine: RemEngine,
    syncCoordinator: SyncCoordinator,
    widgetRefreshTrigger: WidgetRefreshTrigger,
    onDismiss: () -> Unit,
    onSaved: (DeckModel) -> Unit,
    onDeleted: () -> Unit,
    onBusyChanged: (Boolean) -> Unit = {},
    clock: () -> Long = System::currentTimeMillis,
) {
    val colors = RemThemeTokens.colors
    val scope = rememberCoroutineScope()

    var isLoading by remember { mutableStateOf(true) }
    var isSaving by remember { mutableStateOf(false) }
    var isOptimizing by remember { mutableStateOf(false) }
    LaunchedEffect(isSaving, isOptimizing) {
        onBusyChanged(isSaving || isOptimizing)
    }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var statusBanner by remember { mutableStateOf<String?>(null) }
    var showDeleteConfirm by remember { mutableStateOf(false) }

    var loadedDeck by remember { mutableStateOf<DeckModel?>(null) }
    var fsrsStatus by remember { mutableStateOf<DeckFsrsStatusModel?>(null) }

    // General
    var name by remember { mutableStateOf("") }
    var color by remember { mutableStateOf(RemDeckPalette.hexColors.first()) }
    var icon by remember { mutableStateOf("") }

    // Scheduling & FSRS
    var desiredRetentionPercent by remember { mutableIntStateOf(90) }
    var maximumIntervalText by remember { mutableStateOf("36500") }

    // Daily Limits
    var newPerDayText by remember { mutableStateOf("20") }
    var maxReviewsText by remember { mutableStateOf("200") }

    // New Cards
    var learnSteps by remember { mutableStateOf("1m 10m") }
    var insertionOrder by remember { mutableStateOf(InsertionOrderModel.Sequential) }

    // Lapses
    var relearnSteps by remember { mutableStateOf("10m") }
    var minimumIntervalText by remember { mutableStateOf("1") }
    var leechThresholdText by remember { mutableStateOf("8") }
    var leechAction by remember { mutableStateOf(LeechActionModel.Tag) }

    // Study & Siblings
    var buryRelated by remember { mutableStateOf(true) }
    var showTimer by remember { mutableStateOf(false) }

    LaunchedEffect(deckId) {
        isLoading = true
        errorMessage = null
        runCatching {
            val deck = engine.getDeck(deckId) ?: error("Deck not found")
            val status = engine.getDeckFsrsStatus(deckId)
            deck to status
        }.onSuccess { (deck, status) ->
            loadedDeck = deck
            fsrsStatus = status
            name = deck.name
            color = deck.color
            icon = deck.icon ?: ""
            desiredRetentionPercent = (deck.settings.desiredRetention * 100.0).roundToInt().coerceIn(70, 99)
            maximumIntervalText = deck.settings.maximumInterval.toString()
            newPerDayText = deck.settings.newPerDay.toString()
            maxReviewsText = deck.settings.maxReviews.toString()
            learnSteps = deck.settings.learnSteps
            insertionOrder = deck.settings.insertionOrder
            relearnSteps = deck.settings.relearnSteps
            minimumIntervalText = deck.settings.minimumInterval.toString()
            leechThresholdText = deck.settings.leechThreshold.toString()
            leechAction = deck.settings.leechAction
            buryRelated = deck.settings.buryRelated
            showTimer = deck.settings.showTimer
            isLoading = false
        }.onFailure { err ->
            isLoading = false
            errorMessage = err.message ?: "Failed to load deck options"
        }
    }

    val deleteCopy = remember(deckId, loadedDeck?.name, allSummaries) {
        DeckTreeBuilder.describeDelete(
            deckId = deckId,
            deckName = loadedDeck?.name ?: name.ifBlank { "Deck" },
            allSummaries = allSummaries,
        )
    }

    fun validateAndBuildPatch(): DeckSettingsPatch? {
        val trimmedName = name.trim()
        if (trimmedName.isEmpty()) {
            errorMessage = "Deck name cannot be empty."
            return null
        }
        val newPerDay = newPerDayText.trim().toIntOrNull()?.takeIf { it in 0..9999 }
        if (newPerDay == null) {
            errorMessage = "New cards/day must be between 0 and 9999."
            return null
        }
        val maxReviews = maxReviewsText.trim().toIntOrNull()?.takeIf { it in 0..9999 }
        if (maxReviews == null) {
            errorMessage = "Max reviews/day must be between 0 and 9999."
            return null
        }
        val badLearn = DeckStepParser.invalidTokens(learnSteps)
        if (badLearn.isNotEmpty()) {
            errorMessage = "Invalid learning step(s): ${badLearn.joinToString(", ")}. Use e.g. 1m 10m."
            return null
        }
        val badRelearn = DeckStepParser.invalidTokens(relearnSteps)
        if (badRelearn.isNotEmpty()) {
            errorMessage = "Invalid relearning step(s): ${badRelearn.joinToString(", ")}. Use e.g. 10m."
            return null
        }
        val minInterval = minimumIntervalText.trim().toIntOrNull()?.takeIf { it in 1..365 }
        if (minInterval == null) {
            errorMessage = "Minimum interval must be between 1 and 365 days."
            return null
        }
        val maxInterval = maximumIntervalText.trim().toIntOrNull()?.takeIf { it in 1..36500 }
        if (maxInterval == null) {
            errorMessage = "Maximum interval must be between 1 and 36500 days."
            return null
        }
        val leechThreshold = leechThresholdText.trim().toIntOrNull()?.takeIf { it in 0..99 }
        if (leechThreshold == null) {
            errorMessage = "Leech threshold must be between 0 and 99."
            return null
        }
        return DeckSettingsPatch(
            newPerDay = newPerDay.toUInt(),
            maxReviews = maxReviews.toUInt(),
            learnSteps = learnSteps.trim(),
            insertionOrder = insertionOrder,
            relearnSteps = relearnSteps.trim(),
            minimumInterval = minInterval.toUInt(),
            leechThreshold = leechThreshold.toUInt(),
            leechAction = leechAction,
            buryRelated = buryRelated,
            showTimer = showTimer,
            desiredRetention = desiredRetentionPercent.coerceIn(70, 99) / 100.0,
            maximumInterval = maxInterval.toUInt(),
        )
    }

    if (isLoading) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(220.dp),
            contentAlignment = Alignment.Center,
        ) {
            CircularProgressIndicator(color = colors.accent)
        }
    } else {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
                // Header
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        RemDeckBadge(
                            colorHex = color,
                            icon = icon.takeIf { it.isNotBlank() },
                            size = 36.dp,
                        )
                        Text(
                            text = "Deck Options",
                            style = MaterialTheme.typography.titleLarge,
                            color = colors.text,
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        TextButton(
                            enabled = !isSaving && !isOptimizing,
                            onClick = onDismiss,
                        ) {
                            Text("Cancel", color = colors.muted)
                        }
                        Button(
                            enabled = !isSaving && !isOptimizing && name.trim().isNotEmpty(),
                            onClick = {
                                errorMessage = null
                                val patch = validateAndBuildPatch() ?: return@Button
                                isSaving = true
                                scope.launch {
                                    val trimmedIcon = icon.trim()
                                    val iconPatch = if (trimmedIcon.isEmpty()) {
                                        DeckIconPatch.Clear
                                    } else {
                                        DeckIconPatch.Set(trimmedIcon)
                                    }
                                    runCatching {
                                        engine.updateDeck(
                                            id = deckId,
                                            name = name.trim(),
                                            color = color,
                                            icon = iconPatch,
                                            settings = patch,
                                            nowMs = clock(),
                                        )
                                    }.onSuccess { updated ->
                                        isSaving = false
                                        syncCoordinator.notifyLocalMutation()
                                        syncCoordinator.scheduleDebouncedSync("deck_options")
                                        widgetRefreshTrigger.requestRefreshAsync()
                                        onSaved(updated)
                                        onDismiss()
                                    }.onFailure { err ->
                                        isSaving = false
                                        errorMessage = err.message ?: "Failed to save deck options."
                                    }
                                }
                            },
                            colors = ButtonDefaults.buttonColors(
                                containerColor = colors.accent,
                                contentColor = colors.onAccent,
                            ),
                            modifier = Modifier.testTag("deckOptions.saveButton"),
                        ) {
                            Text(if (isSaving) "Saving…" else "Save")
                        }
                    }
                }

                if (errorMessage != null) {
                    Surface(
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("deckOptions.errorBanner"),
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        color = colors.againBg,
                        border = BorderStroke(1.dp, colors.again.copy(alpha = 0.4f)),
                    ) {
                        Text(
                            text = errorMessage!!,
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.again,
                            modifier = Modifier.padding(12.dp),
                        )
                    }
                }

                if (statusBanner != null) {
                    Surface(
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("deckOptions.statusBanner"),
                        shape = RoundedCornerShape(RemLayout.radiusMd),
                        color = colors.goodBg,
                        border = BorderStroke(1.dp, colors.good.copy(alpha = 0.35f)),
                    ) {
                        Text(
                            text = statusBanner!!,
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.good,
                            modifier = Modifier.padding(12.dp),
                        )
                    }
                }

                // General Section
                RemSectionHeader("General")
                OutlinedTextField(
                    value = name,
                    onValueChange = {
                        name = it
                        errorMessage = null
                    },
                    label = { Text("Deck name") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("deckOptions.nameField"),
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    OutlinedTextField(
                        value = icon,
                        onValueChange = { icon = it.trim().take(8) },
                        label = { Text("Emoji icon") },
                        placeholder = { Text("Optional") },
                        singleLine = true,
                        modifier = Modifier
                            .weight(1f)
                            .testTag("deckOptions.iconField"),
                    )
                    if (icon.isNotBlank()) {
                        OutlinedButton(
                            onClick = { icon = "" },
                            modifier = Modifier.testTag("deckOptions.clearIconButton"),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Close,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp),
                            )
                            Spacer(modifier = Modifier.width(4.dp))
                            Text("Clear")
                        }
                    }
                }

                DeckColorSwatchRow(
                    selectedHex = color,
                    onSelect = { color = it },
                )

                HorizontalDivider(color = colors.border)

                // FSRS Scheduling
                RemSectionHeader("FSRS-7 Scheduling")
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = "Desired retention",
                            style = MaterialTheme.typography.titleSmall,
                            color = colors.text,
                        )
                        Text(
                            text = "$desiredRetentionPercent%",
                            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.accent,
                            modifier = Modifier.testTag("deckOptions.desiredRetentionValue"),
                        )
                    }
                    Slider(
                        value = desiredRetentionPercent.toFloat(),
                        onValueChange = { desiredRetentionPercent = it.roundToInt().coerceIn(70, 99) },
                        valueRange = 70f..99f,
                        steps = 28,
                        modifier = Modifier.testTag("deckOptions.desiredRetentionSlider"),
                    )
                    Text(
                        text = "Higher retention schedules more frequent reviews (70%–99%).",
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.muted,
                    )
                }

                OutlinedTextField(
                    value = maximumIntervalText,
                    onValueChange = { maximumIntervalText = it.filter { ch -> ch.isDigit() } },
                    label = { Text("Maximum interval (days, 1–36500)") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("deckOptions.maximumIntervalField"),
                )

                // Personalized FSRS optimization card
                val status = fsrsStatus
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("deckOptions.fsrsCard"),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    color = colors.surfaceInset,
                    border = BorderStroke(1.dp, colors.border),
                ) {
                    Column(
                        modifier = Modifier.padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        val hasWeights = status?.hasPersonalizedWeights == true
                        val reviewCount = status?.reviewCount?.toInt() ?: 0
                        val canOptimize = status?.canOptimize == true

                        Text(
                            text = "Personalized FSRS weights",
                            style = MaterialTheme.typography.titleSmall,
                            color = colors.text,
                        )
                        Text(
                            text = "${if (hasWeights) "Personalized" else "Default"} weights · $reviewCount recorded ${if (reviewCount == 1) "review" else "reviews"}",
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.muted,
                            modifier = Modifier.testTag("deckOptions.fsrsStatusText"),
                        )
                        if (!canOptimize) {
                            Text(
                                text = "Complete more reviews across multiple days to unlock personalized FSRS optimization.",
                                style = MaterialTheme.typography.bodySmall,
                                color = colors.faint,
                            )
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Button(
                                onClick = {
                                    isOptimizing = true
                                    errorMessage = null
                                    statusBanner = null
                                    scope.launch {
                                        runCatching {
                                            val updated = engine.optimizeDeckFsrs(deckId, clock())
                                            val nextStatus = engine.getDeckFsrsStatus(deckId)
                                            updated to nextStatus
                                        }.onSuccess { (updated, nextStatus) ->
                                            loadedDeck = updated
                                            fsrsStatus = nextStatus
                                            isOptimizing = false
                                            statusBanner = "FSRS weights optimized for this deck."
                                            syncCoordinator.notifyLocalMutation()
                                            syncCoordinator.scheduleDebouncedSync("optimize_fsrs")
                                        }.onFailure { err ->
                                            isOptimizing = false
                                            errorMessage = err.message ?: "Optimization failed."
                                        }
                                    }
                                },
                                enabled = canOptimize && !isOptimizing && !isSaving,
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = colors.accent,
                                    contentColor = colors.onAccent,
                                ),
                                modifier = Modifier.testTag("deckOptions.optimizeFsrsButton"),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.AutoAwesome,
                                    contentDescription = null,
                                    modifier = Modifier.size(16.dp),
                                )
                                Spacer(modifier = Modifier.width(6.dp))
                                Text(if (isOptimizing) "Optimizing…" else "Optimize")
                            }

                            if (hasWeights) {
                                OutlinedButton(
                                    onClick = {
                                        isOptimizing = true
                                        errorMessage = null
                                        statusBanner = null
                                        scope.launch {
                                            runCatching {
                                                val updated = engine.resetDeckFsrs(deckId, clock())
                                                val nextStatus = engine.getDeckFsrsStatus(deckId)
                                                updated to nextStatus
                                            }.onSuccess { (updated, nextStatus) ->
                                                loadedDeck = updated
                                                fsrsStatus = nextStatus
                                                isOptimizing = false
                                                statusBanner = "FSRS weights reset to defaults."
                                                syncCoordinator.notifyLocalMutation()
                                                syncCoordinator.scheduleDebouncedSync("reset_fsrs")
                                            }.onFailure { err ->
                                                isOptimizing = false
                                                errorMessage = err.message ?: "Could not reset weights."
                                            }
                                        }
                                    },
                                    enabled = !isOptimizing && !isSaving,
                                    modifier = Modifier.testTag("deckOptions.resetFsrsButton"),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Refresh,
                                        contentDescription = null,
                                        modifier = Modifier.size(16.dp),
                                    )
                                    Spacer(modifier = Modifier.width(6.dp))
                                    Text("Reset")
                                }
                            }
                        }
                    }
                }

                HorizontalDivider(color = colors.border)

                // Daily Limits
                RemSectionHeader("Daily Limits")
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    OutlinedTextField(
                        value = newPerDayText,
                        onValueChange = { newPerDayText = it.filter { ch -> ch.isDigit() } },
                        label = { Text("New cards / day") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        modifier = Modifier
                            .weight(1f)
                            .testTag("deckOptions.newPerDayField"),
                    )
                    OutlinedTextField(
                        value = maxReviewsText,
                        onValueChange = { maxReviewsText = it.filter { ch -> ch.isDigit() } },
                        label = { Text("Max reviews / day") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        modifier = Modifier
                            .weight(1f)
                            .testTag("deckOptions.maxReviewsField"),
                    )
                }

                HorizontalDivider(color = colors.border)

                // New Cards
                RemSectionHeader("New Cards")
                OutlinedTextField(
                    value = learnSteps,
                    onValueChange = { learnSteps = it },
                    label = { Text("Learning steps") },
                    placeholder = { Text("e.g., 1m 10m") },
                    supportingText = { Text("Space-separated intervals using s, m, h, or d (leave blank for FSRS-only).") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("deckOptions.learnStepsField"),
                )

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        text = "Insertion order",
                        style = MaterialTheme.typography.titleSmall,
                        color = colors.text,
                    )
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        InsertionOrderModel.entries.forEach { order ->
                            FilterChip(
                                selected = insertionOrder == order,
                                onClick = { insertionOrder = order },
                                label = {
                                    Text(
                                        when (order) {
                                            InsertionOrderModel.Sequential -> "Sequential"
                                            InsertionOrderModel.Random -> "Random"
                                        },
                                    )
                                },
                                modifier = Modifier.testTag("deckOptions.insertionOrder.${order.name}"),
                            )
                        }
                    }
                }

                HorizontalDivider(color = colors.border)

                // Lapses
                RemSectionHeader("Lapses & Leeches")
                OutlinedTextField(
                    value = relearnSteps,
                    onValueChange = { relearnSteps = it },
                    label = { Text("Relearning steps") },
                    placeholder = { Text("e.g., 10m") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("deckOptions.relearnStepsField"),
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    OutlinedTextField(
                        value = minimumIntervalText,
                        onValueChange = { minimumIntervalText = it.filter { ch -> ch.isDigit() } },
                        label = { Text("Min interval (1–365d)") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        modifier = Modifier
                            .weight(1f)
                            .testTag("deckOptions.minimumIntervalField"),
                    )
                    OutlinedTextField(
                        value = leechThresholdText,
                        onValueChange = { leechThresholdText = it.filter { ch -> ch.isDigit() } },
                        label = { Text("Leech threshold") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        modifier = Modifier
                            .weight(1f)
                            .testTag("deckOptions.leechThresholdField"),
                    )
                }

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        text = "Leech action",
                        style = MaterialTheme.typography.titleSmall,
                        color = colors.text,
                    )
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        LeechActionModel.entries.forEach { action ->
                            FilterChip(
                                selected = leechAction == action,
                                onClick = { leechAction = action },
                                label = {
                                    Text(
                                        when (action) {
                                            LeechActionModel.Tag -> "Tag only"
                                            LeechActionModel.Suspend -> "Suspend card"
                                        },
                                    )
                                },
                                modifier = Modifier.testTag("deckOptions.leechAction.${action.name}"),
                            )
                        }
                    }
                }

                HorizontalDivider(color = colors.border)

                // Study & Siblings
                RemSectionHeader("Study & Siblings")
                OptionSwitchRow(
                    title = "Bury related siblings",
                    subtitle = "Defer sibling cloze or occlusion cards until the next day.",
                    checked = buryRelated,
                    onCheckedChange = { buryRelated = it },
                    testTag = "deckOptions.buryRelatedSwitch",
                )
                OptionSwitchRow(
                    title = "Show answer timer",
                    subtitle = "Display an elapsed timer on each card during review.",
                    checked = showTimer,
                    onCheckedChange = { showTimer = it },
                    testTag = "deckOptions.showTimerSwitch",
                )

                HorizontalDivider(color = colors.border)

                // Danger Zone
                RemSectionHeader("Danger Zone")
                OutlinedButton(
                    onClick = { showDeleteConfirm = true },
                    enabled = !isSaving && !isOptimizing,
                    border = BorderStroke(1.dp, colors.danger.copy(alpha = 0.5f)),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.danger),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("deckOptions.deleteDeckButton"),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.DeleteOutline,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(deleteCopy.confirmLabel + " Deck")
                }
            }
        }

    if (showDeleteConfirm) {
        RemConfirmDialog(
            title = deleteCopy.title,
            message = deleteCopy.message,
            confirmLabel = deleteCopy.confirmLabel,
            destructive = true,
            onDismiss = { showDeleteConfirm = false },
            onConfirm = {
                showDeleteConfirm = false
                isSaving = true
                scope.launch {
                    val deckName = loadedDeck?.name ?: name
                    val hasDescendants = allSummaries.any {
                        it.id != deckId && DeckTreeBuilder.isStrictDescendant(it.name, deckName)
                    }
                    runCatching {
                        if (hasDescendants) {
                            engine.deleteDeckTree(deckName, clock())
                        } else {
                            engine.deleteDeck(deckId, clock())
                        }
                    }.onSuccess {
                        isSaving = false
                        syncCoordinator.notifyLocalMutation()
                        syncCoordinator.scheduleDebouncedSync("delete_deck")
                        widgetRefreshTrigger.requestRefreshAsync()
                        onDismiss()
                        onDeleted()
                    }.onFailure { err ->
                        isSaving = false
                        errorMessage = err.message ?: "Could not delete deck."
                    }
                }
            },
        )
    }
}

@Composable
private fun OptionSwitchRow(
    title: String,
    subtitle: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    testTag: String,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .padding(end = 12.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall,
                color = colors.text,
            )
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = colors.muted,
            )
        }
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            modifier = Modifier.testTag(testTag),
        )
    }
}
