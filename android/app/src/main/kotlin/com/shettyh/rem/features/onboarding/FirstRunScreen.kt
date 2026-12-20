package com.shettyh.rem.features.onboarding

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CloudSync
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.Style
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.shettyh.rem.contracts.AppPreferencesStore
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ui.theme.RemDeckPalette
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.launch

private val EXPANDED_WIDTH_THRESHOLD = 600.dp
private val SHORT_VIEWPORT_HEIGHT_THRESHOLD = 720.dp
private val EXPANDED_COLUMN_MAX_WIDTH = 440.dp
private val EXPANDED_CTA_MAX_WIDTH = 320.dp
private val COMPACT_CONTENT_MAX_WIDTH = 520.dp

/**
 * Offline-first onboarding screen offering:
 * - Creating a first deck (either inline via [engine] or delegated via [onCreateFirstDeck]),
 * - Importing an Anki `.apkg` archive via [onImportApkg],
 * - Skipping straight to Today via [onSkipToToday],
 * - Optionally signing in to cloud sync via [onSignIn].
 */
@Composable
fun FirstRunScreen(
    onSkipToToday: () -> Unit,
    onImportApkg: () -> Unit,
    modifier: Modifier = Modifier,
    onCreateFirstDeck: (() -> Unit)? = null,
    onFirstDeckCreated: ((deckId: String) -> Unit)? = null,
    onSignIn: (() -> Unit)? = null,
    engine: RemEngine? = null,
    syncCoordinator: SyncCoordinator? = null,
    appPreferences: AppPreferencesStore? = null,
    widgetRefreshTrigger: WidgetRefreshTrigger? = null,
) {
    val colors = RemThemeTokens.colors
    val scope = rememberCoroutineScope()
    var showCreateDialog by rememberSaveable { mutableStateOf(false) }
    var newDeckName by rememberSaveable { mutableStateOf("") }
    var createError by remember { mutableStateOf<String?>(null) }
    var isCreating by remember { mutableStateOf(false) }

    fun markCompleteAnd(action: () -> Unit) {
        if (appPreferences != null) {
            scope.launch {
                appPreferences.setHasCompletedOnboarding(true)
                action()
            }
        } else {
            action()
        }
    }

    fun handleCreateFirstDeck() {
        if (onCreateFirstDeck != null) {
            markCompleteAnd(onCreateFirstDeck)
        } else if (engine != null) {
            createError = null
            newDeckName = ""
            showCreateDialog = true
        } else {
            markCompleteAnd(onSkipToToday)
        }
    }

    Surface(
        modifier = modifier.fillMaxSize(),
        color = colors.bg,
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding(),
        ) {
            val isExpanded = maxWidth >= EXPANDED_WIDTH_THRESHOLD
            val isShortViewport = maxHeight < SHORT_VIEWPORT_HEIGHT_THRESHOLD
            val viewportHeight = maxHeight

            if (isExpanded) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(rememberScrollState()),
                ) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = viewportHeight),
                        contentAlignment = Alignment.Center,
                    ) {
                        Column(
                            modifier = Modifier
                                .widthIn(max = EXPANDED_COLUMN_MAX_WIDTH)
                                .fillMaxWidth()
                                .padding(
                                    horizontal = 24.dp,
                                    vertical = if (isShortViewport) 20.dp else 32.dp,
                                ),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            RemMonogramBadge(size = if (isShortViewport) 44.dp else 56.dp)
                            Spacer(modifier = Modifier.height(if (isShortViewport) 12.dp else 18.dp))

                            Text(
                                text = "Welcome to rem.",
                                style = if (isShortViewport) {
                                    MaterialTheme.typography.headlineMedium
                                } else {
                                    MaterialTheme.typography.displaySmall
                                },
                                color = colors.text,
                                textAlign = TextAlign.Center,
                                modifier = Modifier.semantics { heading() },
                            )
                            Spacer(modifier = Modifier.height(if (isShortViewport) 6.dp else 10.dp))
                            Text(
                                text = "Calm, adaptive spaced repetition powered by FSRS-7. Study offline anytime — sync across devices whenever you want.",
                                style = MaterialTheme.typography.bodyLarge,
                                color = colors.muted,
                                textAlign = TextAlign.Center,
                            )

                            Spacer(modifier = Modifier.height(if (isShortViewport) 20.dp else 32.dp))

                            OnboardingFeatureList(
                                spacing = if (isShortViewport) 14.dp else 20.dp,
                            )

                            Spacer(modifier = Modifier.height(if (isShortViewport) 24.dp else 32.dp))

                            OnboardingActionButtons(
                                maxWidth = EXPANDED_CTA_MAX_WIDTH,
                                spacing = if (isShortViewport) 8.dp else 10.dp,
                                onCreateClick = ::handleCreateFirstDeck,
                                onImportClick = { markCompleteAnd(onImportApkg) },
                                onSkipClick = { markCompleteAnd(onSkipToToday) },
                                onSignInClick = onSignIn?.let { cb -> { markCompleteAnd(cb) } },
                            )
                        }
                    }
                }
            } else {
                Column(
                    modifier = Modifier.fillMaxSize(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .verticalScroll(rememberScrollState()),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Column(
                            modifier = Modifier
                                .widthIn(max = COMPACT_CONTENT_MAX_WIDTH)
                                .fillMaxWidth()
                                .padding(
                                    start = 24.dp,
                                    end = 24.dp,
                                    top = if (isShortViewport) 20.dp else 44.dp,
                                    bottom = if (isShortViewport) 16.dp else 24.dp,
                                ),
                        ) {
                            RemMonogramBadge(size = if (isShortViewport) 46.dp else 52.dp)
                            Spacer(modifier = Modifier.height(if (isShortViewport) 16.dp else 22.dp))

                            Text(
                                text = "Welcome to rem.",
                                style = MaterialTheme.typography.displaySmall,
                                color = colors.text,
                                modifier = Modifier.semantics { heading() },
                            )
                            Spacer(modifier = Modifier.height(if (isShortViewport) 8.dp else 10.dp))
                            Text(
                                text = "Calm, adaptive spaced repetition powered by FSRS-7. Study offline anytime — sync across devices whenever you want.",
                                style = MaterialTheme.typography.bodyLarge,
                                color = colors.muted,
                            )

                            Spacer(modifier = Modifier.height(if (isShortViewport) 20.dp else 30.dp))

                            OnboardingFeatureList(
                                spacing = if (isShortViewport) 14.dp else 20.dp,
                            )
                        }
                    }

                    Surface(
                        color = colors.bg,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .verticalScroll(rememberScrollState()),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            HorizontalDivider(
                                thickness = RemLayout.hairline,
                                color = colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f),
                            )
                            OnboardingActionButtons(
                                maxWidth = COMPACT_CONTENT_MAX_WIDTH,
                                spacing = if (isShortViewport) 8.dp else 10.dp,
                                onCreateClick = ::handleCreateFirstDeck,
                                onImportClick = { markCompleteAnd(onImportApkg) },
                                onSkipClick = { markCompleteAnd(onSkipToToday) },
                                onSignInClick = onSignIn?.let { cb -> { markCompleteAnd(cb) } },
                                modifier = Modifier.padding(
                                    start = 24.dp,
                                    end = 24.dp,
                                    top = 12.dp,
                                    bottom = if (isShortViewport) 12.dp else 20.dp,
                                ),
                            )
                        }
                    }
                }
            }
        }
    }

    if (showCreateDialog && engine != null) {
        AlertDialog(
            onDismissRequest = { if (!isCreating) showCreateDialog = false },
            containerColor = colors.surface,
            title = { Text("Create your first deck") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = "You can nest subdecks anytime using :: (for example, Languages::Japanese).",
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.muted,
                    )
                    OutlinedTextField(
                        value = newDeckName,
                        onValueChange = {
                            newDeckName = it
                            createError = null
                        },
                        label = { Text("Deck name") },
                        placeholder = { Text("e.g., Biology, Japanese::Vocab") },
                        singleLine = true,
                        isError = createError != null,
                        supportingText = createError?.let { msg -> { Text(msg) } },
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("onboarding.firstDeckNameField"),
                    )
                }
            },
            confirmButton = {
                TextButton(
                    enabled = !isCreating && newDeckName.trim().isNotEmpty(),
                    onClick = {
                        val trimmed = newDeckName.trim()
                        if (trimmed.isEmpty()) {
                            createError = "Enter a deck name."
                            return@TextButton
                        }
                        isCreating = true
                        scope.launch {
                            runCatching {
                                engine.createDeck(
                                    name = trimmed,
                                    color = RemDeckPalette.hexColors.first(),
                                    icon = null,
                                )
                            }.onSuccess { deck ->
                                syncCoordinator?.notifyLocalMutation()
                                syncCoordinator?.scheduleDebouncedSync("create_deck")
                                widgetRefreshTrigger?.requestRefreshAsync()
                                appPreferences?.setHasCompletedOnboarding(true)
                                isCreating = false
                                showCreateDialog = false
                                if (onFirstDeckCreated != null) {
                                    onFirstDeckCreated(deck.id)
                                } else {
                                    onSkipToToday()
                                }
                            }.onFailure { err ->
                                isCreating = false
                                createError = err.message ?: "Could not create deck."
                            }
                        }
                    },
                    modifier = Modifier.testTag("onboarding.confirmFirstDeck"),
                ) {
                    Text(if (isCreating) "Creating…" else "Create")
                }
            },
            dismissButton = {
                TextButton(
                    enabled = !isCreating,
                    onClick = { showCreateDialog = false },
                ) {
                    Text("Cancel")
                }
            },
        )
    }
}

@Composable
private fun OnboardingFeatureList(
    spacing: Dp,
) {
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(spacing),
    ) {
        OnboardingFeatureRow(
            icon = Icons.Outlined.Lock,
            title = "Private & offline by default",
            subtitle = "Your cards live in a local SQLite library on this device. No account required.",
        )
        OnboardingFeatureRow(
            icon = Icons.Outlined.Download,
            title = "Import Anki decks",
            subtitle = "Bring .apkg decks with Cloze, Image Occlusion, LaTeX math, audio, and review history.",
        )
        OnboardingFeatureRow(
            icon = Icons.Outlined.CloudSync,
            title = "Optional cloud sync",
            subtitle = "Keep decks, progress, and media in sync across Android, iOS, desktop, and CLI.",
        )
    }
}

@Composable
private fun OnboardingActionButtons(
    maxWidth: Dp,
    spacing: Dp,
    onCreateClick: () -> Unit,
    onImportClick: () -> Unit,
    onSkipClick: () -> Unit,
    onSignInClick: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    Column(
        modifier = modifier
            .widthIn(max = maxWidth)
            .fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(spacing),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Button(
            onClick = onCreateClick,
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 50.dp)
                .testTag("onboarding.createFirstDeck"),
            shape = CircleShape,
            colors = ButtonDefaults.buttonColors(
                containerColor = colors.accent,
                contentColor = colors.onAccent,
            ),
        ) {
            Icon(
                imageVector = Icons.Outlined.Style,
                contentDescription = null,
                modifier = Modifier.size(18.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = "Create First Deck",
                style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                textAlign = TextAlign.Center,
            )
        }

        OutlinedButton(
            onClick = onImportClick,
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .testTag("onboarding.importApkg"),
            shape = RoundedCornerShape(RemLayout.radiusMd),
            border = BorderStroke(RemLayout.hairline, colors.borderStrong),
        ) {
            Icon(
                imageVector = Icons.Outlined.Download,
                contentDescription = null,
                modifier = Modifier.size(18.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = "Import Anki Deck (.apkg)",
                style = MaterialTheme.typography.labelLarge,
                color = colors.text,
                textAlign = TextAlign.Center,
            )
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(
                onClick = onSkipClick,
                modifier = Modifier.testTag("onboarding.skipToToday"),
            ) {
                Text(
                    text = "Skip to Today",
                    style = MaterialTheme.typography.labelLarge,
                    color = colors.muted,
                )
            }

            if (onSignInClick != null) {
                Text(
                    text = "·",
                    color = colors.faint,
                    modifier = Modifier.padding(horizontal = 4.dp),
                )
                TextButton(
                    onClick = onSignInClick,
                    modifier = Modifier.testTag("onboarding.signIn"),
                ) {
                    Text(
                        text = "Sign in",
                        style = MaterialTheme.typography.labelLarge,
                        color = colors.accent,
                    )
                }
            }
        }
    }
}

@Composable
private fun RemMonogramBadge(
    size: Dp = 54.dp,
) {
    val colors = RemThemeTokens.colors
    val cornerRadius = (size.value * 0.28f).dp
    val fontSize = (size.value * 0.30f).sp
    Box(
        modifier = Modifier
            .size(size)
            .clip(RoundedCornerShape(cornerRadius))
            .background(colors.accent),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = "rem",
            style = MaterialTheme.typography.titleMedium.copy(
                fontWeight = FontWeight.Bold,
                fontSize = fontSize,
            ),
            color = colors.onAccent,
        )
    }
}

@Composable
private fun OnboardingFeatureRow(
    icon: ImageVector,
    title: String,
    subtitle: String,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.Top,
    ) {
        Box(
            modifier = Modifier
                .size(38.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(colors.accentTint),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = colors.accent,
                modifier = Modifier.size(20.dp),
            )
        }
        Spacer(modifier = Modifier.width(14.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                color = colors.text,
            )
            Spacer(modifier = Modifier.height(2.dp))
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodyMedium,
                color = colors.muted,
            )
        }
    }
}
