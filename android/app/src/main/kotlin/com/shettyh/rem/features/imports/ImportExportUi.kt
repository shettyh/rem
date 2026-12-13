package com.shettyh.rem.features.imports

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.FileOpen
import androidx.compose.material.icons.outlined.Upload
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.ImportHandoffQueue
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.PendingExternalAction
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

object ImportMimeTypes {
    const val JSON = "application/json"

    val BACKUP_OPEN_MIMES: Array<String> = arrayOf(
        "application/json",
        "text/plain",
        "application/octet-stream",
    )

    val APKG_OPEN_MIMES: Array<String> = arrayOf(
        "application/apkg",
        "application/colpkg",
        "application/vnd.anki",
        "application/x-apkg",
        "application/x-colpkg",
        "application/zip",
        "application/octet-stream",
        "*/*",
    )
}

@Stable
class RemImportLaunchers(
    val launchExportBackup: () -> Unit,
    val launchImportBackup: () -> Unit,
    val launchImportApkg: () -> Unit,
)

/**
 * Registers Storage Access Framework (`CreateDocument` / `OpenDocument`) launchers wired to
 * [controller] for JSON backup export/import and streaming `.apkg`/`.colpkg` import.
 */
@Composable
fun rememberRemImportLaunchers(
    controller: ImportExportController,
    scope: CoroutineScope = rememberCoroutineScope(),
): RemImportLaunchers {
    val exportBackupLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument(ImportMimeTypes.JSON),
    ) { uri ->
        if (uri != null) {
            scope.launch { controller.exportBackupToUri(uri) }
        }
    }

    val importBackupLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            scope.launch { controller.prepareBackupImport(uri) }
        }
    }

    val importApkgLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            scope.launch { controller.prepareApkgImport(uri) }
        }
    }

    return remember(exportBackupLauncher, importBackupLauncher, importApkgLauncher) {
        RemImportLaunchers(
            launchExportBackup = {
                exportBackupLauncher.launch(ImportExportController.suggestedBackupFilename())
            },
            launchImportBackup = {
                importBackupLauncher.launch(ImportMimeTypes.BACKUP_OPEN_MIMES)
            },
            launchImportApkg = {
                importApkgLauncher.launch(ImportMimeTypes.APKG_OPEN_MIMES)
            },
        )
    }
}

/**
 * Observes [ImportHandoffQueue] and dispatches queued `.apkg`/`.colpkg` OS file handoffs once
 * no blocking modal is active.
 */
@Composable
fun ImportHandoffEffect(
    handoffQueue: ImportHandoffQueue,
    isBlockedByModal: Boolean,
    onImportApkgUri: (PendingExternalAction.ImportApkgUri) -> Unit,
) {
    val pendingActions by handoffQueue.pendingActions.collectAsStateWithLifecycle()
    val nextImport = pendingActions.filterIsInstance<PendingExternalAction.ImportApkgUri>().firstOrNull()

    LaunchedEffect(nextImport, isBlockedByModal) {
        if (nextImport != null && !isBlockedByModal) {
            handoffQueue.consume(nextImport)
            onImportApkgUri(nextImport)
        }
    }
}

/**
 * Renders active import/export progress and confirmation UI (JSON backup dialog & `.apkg`
 * bottom sheet) for any host screen (e.g. `RemNavHost`, `SettingsScreen`, or `ImportApkgScreen`).
 */
@Composable
fun ImportExportDialogs(
    uiState: ImportExportUiState,
    onConfirmBackup: () -> Unit,
    onCancelBackup: () -> Unit,
    onConfirmApkg: () -> Unit,
    onCancelApkg: () -> Unit,
) {
    val busyMessage = uiState.busyMessage
    if (uiState.isBusy && busyMessage != null) {
        ImportProgressDialog(message = busyMessage)
    }

    val pendingBackup = uiState.pendingBackupImport
    if (pendingBackup != null) {
        BackupImportConfirmationDialog(
            pending = pendingBackup,
            isImporting = uiState.isBusy,
            onConfirm = onConfirmBackup,
            onDismiss = onCancelBackup,
        )
    }

    val pendingApkg = uiState.pendingApkgImport
    if (pendingApkg != null) {
        ApkgImportConfirmationSheet(
            pending = pendingApkg,
            isImporting = uiState.isBusy,
            onConfirm = onConfirmApkg,
            onDismiss = onCancelApkg,
        )
    }
}

@Composable
fun ImportProgressDialog(message: String) {
    val colors = RemThemeTokens.colors
    Dialog(
        onDismissRequest = {},
        properties = DialogProperties(
            dismissOnBackPress = false,
            dismissOnClickOutside = false,
        ),
    ) {
        Surface(
            shape = RoundedCornerShape(RemLayout.radiusMd),
            color = colors.surface,
            border = BorderStroke(1.dp, colors.border),
            modifier = Modifier.testTag("imports.progressDialog"),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 18.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                CircularProgressIndicator(
                    color = colors.accent,
                    strokeWidth = 2.5.dp,
                    modifier = Modifier.size(22.dp),
                )
                Text(
                    text = message,
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.text,
                )
            }
        }
    }
}

@Composable
fun BackupImportConfirmationDialog(
    pending: PendingBackupImport,
    isImporting: Boolean,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val preview = pending.preview
    val hasReplacements = preview.replaced.isNotEmpty()
    val title = if (hasReplacements) "Replace existing decks?" else "Import JSON backup?"

    AlertDialog(
        modifier = Modifier.testTag("imports.backupConfirmDialog"),
        onDismissRequest = { if (!isImporting) onDismiss() },
        containerColor = colors.surface,
        title = {
            Text(
                text = title,
                style = MaterialTheme.typography.titleLarge,
                color = colors.text,
            )
        },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (!pending.displayName.isNullOrBlank()) {
                    Text(
                        text = pending.displayName,
                        style = MaterialTheme.typography.labelMedium,
                        color = colors.muted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Text(
                    text = ImportExportController.formatBackupPreviewSummary(preview),
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.text,
                )
                if (preview.added.isNotEmpty()) {
                    DeckNameListSection(
                        title = "New decks (${preview.added.size})",
                        names = preview.added,
                    )
                }
                if (preview.replaced.isNotEmpty()) {
                    DeckNameListSection(
                        title = "Will replace (${preview.replaced.size})",
                        names = preview.replaced,
                        isWarning = true,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = onConfirm,
                enabled = !isImporting,
                colors = ButtonDefaults.textButtonColors(
                    contentColor = if (hasReplacements) colors.danger else colors.accent,
                ),
                modifier = Modifier.testTag("imports.backupConfirmButton"),
            ) {
                Text(if (hasReplacements) "Import & replace" else "Import")
            }
        },
        dismissButton = {
            TextButton(
                onClick = onDismiss,
                enabled = !isImporting,
                modifier = Modifier.testTag("imports.backupCancelButton"),
            ) {
                Text("Cancel")
            }
        },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ApkgImportConfirmationSheet(
    pending: PendingApkgImport,
    isImporting: Boolean,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = { if (!isImporting) onDismiss() },
        sheetState = sheetState,
        containerColor = colors.surface,
    ) {
        ApkgImportConfirmationContent(
            pending = pending,
            isImporting = isImporting,
            onConfirm = onConfirm,
            onDismiss = onDismiss,
        )
    }
}

@Composable
fun ApkgImportConfirmationContent(
    pending: PendingApkgImport,
    isImporting: Boolean,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val preview = pending.preview
    val deckCount = preview.added.size + preview.replaced.size
    val hasReplacements = preview.replaced.isNotEmpty()

    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag("imports.apkgConfirmSheet")
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp)
            .padding(bottom = 20.dp)
            .navigationBarsPadding(),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                text = "Import Anki deck?",
                style = MaterialTheme.typography.headlineSmall,
                color = colors.text,
            )
            val name = pending.stagedFile.displayName
            if (!name.isNullOrBlank()) {
                Text(
                    text = name,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        // Summary metrics row
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            ImportStatPill(
                label = "Decks",
                value = deckCount.toString(),
                modifier = Modifier.weight(1f),
            )
            ImportStatPill(
                label = "Cards",
                value = preview.totalCards.toString(),
                modifier = Modifier.weight(1f),
            )
            ImportStatPill(
                label = "Media",
                value = preview.mediaCount.toString(),
                modifier = Modifier.weight(1f),
            )
            ImportStatPill(
                label = "Reviews",
                value = preview.reviewLogs.toString(),
                modifier = Modifier.weight(1f),
            )
        }

        if (preview.added.isNotEmpty()) {
            DeckNameListSection(
                title = "Decks to add (${preview.added.size})",
                names = preview.added,
            )
        }

        if (preview.replaced.isNotEmpty()) {
            DeckNameListSection(
                title = "Existing decks to replace (${preview.replaced.size})",
                names = preview.replaced,
                isWarning = true,
            )
        }

        if (preview.warnings.isNotEmpty()) {
            Surface(
                shape = RoundedCornerShape(RemLayout.radiusSm),
                color = colors.hardBg,
                border = BorderStroke(1.dp, colors.hard.copy(alpha = 0.35f)),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.WarningAmber,
                            contentDescription = null,
                            tint = colors.hard,
                            modifier = Modifier.size(16.dp),
                        )
                        Text(
                            text = "Import notes",
                            style = MaterialTheme.typography.labelMedium.copy(
                                fontWeight = FontWeight.SemiBold,
                            ),
                            color = colors.hard,
                        )
                    }
                    preview.warnings.take(4).forEach { warning ->
                        Text(
                            text = "• $warning",
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.text,
                        )
                    }
                }
            }
        }

        HorizontalDivider(color = colors.border)

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            OutlinedButton(
                onClick = onDismiss,
                enabled = !isImporting,
                modifier = Modifier
                    .weight(1f)
                    .testTag("imports.apkgCancelButton"),
            ) {
                Text("Cancel")
            }
            Button(
                onClick = onConfirm,
                enabled = !isImporting,
                colors = if (hasReplacements) {
                    ButtonDefaults.buttonColors(
                        containerColor = colors.danger,
                        contentColor = colors.onAccent,
                    )
                } else {
                    ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.onAccent,
                    )
                },
                modifier = Modifier
                    .weight(1f)
                    .testTag("imports.apkgConfirmButton"),
            ) {
                Text(if (hasReplacements) "Import & replace" else "Import")
            }
        }
    }
}

@Composable
private fun ImportStatPill(
    label: String,
    value: String,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(RemLayout.radiusSm),
        color = colors.surfaceInset,
        border = BorderStroke(1.dp, colors.border),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                text = value,
                style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.Bold),
                color = colors.text,
                maxLines = 1,
            )
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall,
                color = colors.muted,
                maxLines = 1,
            )
        }
    }
}

@Composable
private fun DeckNameListSection(
    title: String,
    names: List<String>,
    isWarning: Boolean = false,
) {
    val colors = RemThemeTokens.colors
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(
            text = title,
            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
            color = if (isWarning) colors.danger else colors.muted,
        )
        names.take(6).forEach { deckName ->
            Text(
                text = "• $deckName",
                style = MaterialTheme.typography.bodySmall,
                color = colors.text,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (names.size > 6) {
            Text(
                text = "+${names.size - 6} more",
                style = MaterialTheme.typography.labelSmall,
                color = colors.muted,
            )
        }
    }
}

/**
 * Dedicated screen for `RemRoutes.IMPORT_APKG`, providing Anki `.apkg`/`.colpkg` import
 * and JSON backup export/restore actions.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ImportApkgScreen(
    onNavigateBack: () -> Unit,
    modifier: Modifier = Modifier,
    onShowToast: ((String, Boolean) -> Unit)? = null,
    viewModel: ImportExportViewModel = createDefaultImportExportViewModel(),
) {
    val colors = RemThemeTokens.colors
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val launchers = rememberRemImportLaunchers(
        controller = viewModel.controller,
        scope = viewModel.viewModelScope,
    )

    LaunchedEffect(viewModel, onShowToast) {
        viewModel.events.collect { event ->
            if (event is ImportExportEvent.ShowMessage) {
                onShowToast?.invoke(event.text, event.isError)
            }
        }
    }

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("imports.screen"),
        containerColor = colors.groupedBg,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "Import & Backup",
                        style = MaterialTheme.typography.titleLarge,
                        color = colors.text,
                    )
                },
                navigationIcon = {
                    IconButton(onClick = onNavigateBack) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                            contentDescription = "Back",
                            tint = colors.text,
                        )
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.groupedBg,
                    titleContentColor = colors.text,
                ),
            )
        },
    ) { innerPadding ->
        RemReadableContainer(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                ImportActionCard(
                    title = "Import Anki Deck (.apkg / .colpkg)",
                    description = "Streams decks, cloze cards, media, and review history directly from disk without buffering large archives in memory.",
                    buttonLabel = "Choose Anki file",
                    icon = Icons.Outlined.FileOpen,
                    enabled = !uiState.isBusy,
                    onClick = launchers.launchImportApkg,
                    buttonTestTag = "imports.chooseApkgButton",
                )

                ImportActionCard(
                    title = "JSON Backup & Restore",
                    description = "Export your entire collection as a portable JSON backup or restore decks from an existing backup file.",
                    buttonLabel = "Export JSON backup",
                    icon = Icons.Outlined.Upload,
                    enabled = !uiState.isBusy,
                    onClick = launchers.launchExportBackup,
                    buttonTestTag = "imports.exportJsonButton",
                    secondaryButtonLabel = "Import JSON backup",
                    secondaryIcon = Icons.Outlined.Download,
                    onSecondaryClick = launchers.launchImportBackup,
                    secondaryTestTag = "imports.importJsonButton",
                )
            }
        }

        ImportExportDialogs(
            uiState = uiState,
            onConfirmBackup = viewModel::confirmBackupImport,
            onCancelBackup = viewModel::cancelBackupImport,
            onConfirmApkg = viewModel::confirmApkgImport,
            onCancelApkg = viewModel::cancelApkgImport,
        )
    }
}

@Composable
private fun ImportActionCard(
    title: String,
    description: String,
    buttonLabel: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    enabled: Boolean,
    onClick: () -> Unit,
    buttonTestTag: String,
    secondaryButtonLabel: String? = null,
    secondaryIcon: androidx.compose.ui.graphics.vector.ImageVector? = null,
    onSecondaryClick: (() -> Unit)? = null,
    secondaryTestTag: String? = null,
) {
    val colors = RemThemeTokens.colors
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surface,
        border = BorderStroke(1.dp, colors.border),
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                color = colors.text,
            )
            Text(
                text = description,
                style = MaterialTheme.typography.bodyMedium,
                color = colors.muted,
            )
            Spacer(modifier = Modifier.height(2.dp))
            Button(
                onClick = onClick,
                enabled = enabled,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag(buttonTestTag),
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(modifier = Modifier.width(8.dp))
                Text(buttonLabel)
            }
            if (secondaryButtonLabel != null && onSecondaryClick != null) {
                OutlinedButton(
                    onClick = onSecondaryClick,
                    enabled = enabled,
                    modifier = Modifier
                        .fillMaxWidth()
                        .then(
                            if (secondaryTestTag != null) Modifier.testTag(secondaryTestTag) else Modifier,
                        ),
                ) {
                    if (secondaryIcon != null) {
                        Icon(
                            imageVector = secondaryIcon,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                    }
                    Text(secondaryButtonLabel)
                }
            }
        }
    }
}

@Composable
private fun createDefaultImportExportViewModel(): ImportExportViewModel {
    val context = LocalContext.current
    val services = LocalRemAppServices.current
    return viewModel(
        factory = ImportExportViewModel.factory(
            context = context,
            services = services,
        ),
    )
}
