package com.shettyh.rem.features.settings

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.Logout
import androidx.compose.material.icons.automirrored.outlined.OpenInNew
import androidx.compose.material.icons.outlined.AccessTime
import androidx.compose.material.icons.outlined.CleaningServices
import androidx.compose.material.icons.outlined.DeleteForever
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.FileOpen
import androidx.compose.material.icons.outlined.Key
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Restore
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.outlined.Upload
import androidx.compose.material.icons.outlined.WorkspacePremium
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.BuildConfig
import com.shettyh.rem.RemApplication
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.features.imports.ImportExportDialogs
import com.shettyh.rem.features.imports.ImportExportEvent
import com.shettyh.rem.features.imports.ImportExportViewModel
import com.shettyh.rem.features.imports.rememberRemImportLaunchers
import com.shettyh.rem.ffi.EntitlementStateModel
import com.shettyh.rem.ffi.OAuthProviderModel
import com.shettyh.rem.sync.OAuthManager
import com.shettyh.rem.ui.components.GoogleLogoMark
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemGroupedDivider
import com.shettyh.rem.ui.components.RemGroupedSection
import com.shettyh.rem.ui.components.RemPillBadge
import com.shettyh.rem.ui.components.RemPillTone
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.components.RemToastHost
import com.shettyh.rem.ui.components.rememberRemToastState
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.CardTextSize
import com.shettyh.rem.ui.theme.RemDocs
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

val LocalRemOAuthManager = staticCompositionLocalOf<OAuthManager?> { null }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    oauthManager: OAuthManager? = null,
    viewModel: SettingsViewModel? = null,
    importExportViewModel: ImportExportViewModel? = null,
) {
    val context = LocalContext.current
    val services = LocalRemAppServices.current
    val resolvedOAuthManager = oauthManager
        ?: LocalRemOAuthManager.current
        ?: (context.applicationContext as? RemApplication)?.oauthManager
        ?: remember(services) { SettingsViewModel.fallbackOAuthManager(services) }

    val resolvedViewModel = viewModel ?: viewModel(
        factory = SettingsViewModel.factory(services = services, oauthManager = resolvedOAuthManager),
    )
    val resolvedImportViewModel = importExportViewModel ?: viewModel(
        factory = ImportExportViewModel.factory(context = context, services = services),
    )

    val uiState by resolvedViewModel.uiState.collectAsStateWithLifecycle()
    val importUiState by resolvedImportViewModel.uiState.collectAsStateWithLifecycle()
    val toastState = rememberRemToastState()
    val colors = RemThemeTokens.colors
    var showReminderTimePicker by rememberSaveable { mutableStateOf(false) }

    val importLaunchers = rememberRemImportLaunchers(
        controller = resolvedImportViewModel.controller,
        scope = resolvedImportViewModel.viewModelScope,
    )

    val notificationPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        resolvedViewModel.onNotificationPermissionResult(granted)
    }

    LaunchedEffect(resolvedViewModel) {
        resolvedViewModel.events.collect { event ->
            toastState.show(text = event.text, isError = event.isError)
        }
    }

    LaunchedEffect(resolvedImportViewModel) {
        resolvedImportViewModel.events.collect { event ->
            if (event is ImportExportEvent.ShowMessage) {
                toastState.show(text = event.text, isError = event.isError)
            }
        }
    }

    fun onToggleReminders(enabled: Boolean) {
        if (!enabled) {
            resolvedViewModel.setRemindersEnabled(false)
            return
        }
        val granted = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            resolvedViewModel.setRemindersEnabled(true)
        } else {
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    Box(modifier = modifier.fillMaxSize()) {
        Scaffold(
            modifier = Modifier
                .fillMaxSize()
                .testTag("settings.screen"),
            containerColor = colors.groupedBg,
            topBar = {
                TopAppBar(
                    navigationIcon = {
                        IconButton(
                            onClick = onBack,
                            modifier = Modifier.testTag("settings.backButton"),
                        ) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                                contentDescription = "Back",
                                tint = colors.text,
                            )
                        }
                    },
                    title = {
                        Text(
                            text = "Settings",
                            style = MaterialTheme.typography.titleLarge,
                            color = colors.text,
                        )
                    },
                    colors = TopAppBarDefaults.topAppBarColors(
                        containerColor = colors.groupedBg,
                        scrolledContainerColor = colors.chrome,
                        titleContentColor = colors.text,
                    ),
                )
            },
        ) { innerPadding ->
            RemReadableContainer(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding),
            ) {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxSize()
                        .testTag("settings.list"),
                    contentPadding = PaddingValues(
                        start = 16.dp,
                        end = 16.dp,
                        top = 8.dp,
                        bottom = 36.dp,
                    ),
                    verticalArrangement = Arrangement.spacedBy(18.dp),
                ) {
                    // 1. Appearance & Reading
                    item(key = "appearance") {
                        RemGroupedSection(title = "Appearance") {
                            Column(
                                modifier = Modifier.padding(16.dp),
                                verticalArrangement = Arrangement.spacedBy(16.dp),
                            ) {
                                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Text(
                                        text = "Theme Mode",
                                        style = MaterialTheme.typography.titleSmall,
                                        color = colors.text,
                                    )
                                    SingleChoiceSegmentedButtonRow(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .testTag("settings.themeSelector"),
                                    ) {
                                        AppAppearance.entries.forEachIndexed { index, mode ->
                                            SegmentedButton(
                                                selected = uiState.preferences.appearance == mode,
                                                onClick = { resolvedViewModel.setAppearance(mode) },
                                                shape = SegmentedButtonDefaults.itemShape(
                                                    index = index,
                                                    count = AppAppearance.entries.size,
                                                ),
                                                modifier = Modifier.testTag("settings.theme.${mode.key}"),
                                            ) {
                                                Text(mode.label, maxLines = 1)
                                            }
                                        }
                                    }
                                }

                                RemGroupedDivider(startIndent = 0.dp)

                                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Text(
                                        text = "Card Text Size",
                                        style = MaterialTheme.typography.titleSmall,
                                        color = colors.text,
                                    )
                                    SingleChoiceSegmentedButtonRow(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .testTag("settings.cardTextSizeSelector"),
                                    ) {
                                        CardTextSize.entries.forEachIndexed { index, size ->
                                            SegmentedButton(
                                                selected = uiState.preferences.cardTextSize == size,
                                                onClick = { resolvedViewModel.setCardTextSize(size) },
                                                shape = SegmentedButtonDefaults.itemShape(
                                                    index = index,
                                                    count = CardTextSize.entries.size,
                                                ),
                                                modifier = Modifier.testTag("settings.textSize.${size.key}"),
                                            ) {
                                                Text(size.menuLabel, maxLines = 1)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 2. Cloud Sync & Account
                    item(key = "account_sync") {
                        RemGroupedSection(title = "Cloud Sync & Account") {
                            if (uiState.isSignedIn) {
                                SignedInSyncCard(
                                    uiState = uiState,
                                    onSyncNow = resolvedViewModel::syncNow,
                                    onRefreshAccount = resolvedViewModel::refreshAccountAndBilling,
                                    onStartTrial = resolvedViewModel::startFreeTrial,
                                    onSubscribeGooglePlay = {
                                        val activity = context.findActivity()
                                        if (activity != null) {
                                            resolvedViewModel.launchGooglePlayPurchase(activity)
                                        } else {
                                            toastState.show(
                                                "Unable to launch Google Play billing from this context.",
                                                isError = true,
                                            )
                                        }
                                    },
                                    onRestorePurchases = resolvedViewModel::restoreGooglePlayPurchases,
                                    onManageGooglePlay = {
                                        resolvedViewModel.openManageGooglePlaySubscriptions(context)
                                    },
                                    onRequestSignOut = resolvedViewModel::requestSignOut,
                                    onRequestDeleteAccount = resolvedViewModel::startDeleteCloudAccount,
                                )
                            } else {
                                SignedOutAuthCard(
                                    uiState = uiState,
                                    onToggleCustomServer = resolvedViewModel::setUseCustomServer,
                                    onCustomServerUrlChanged = resolvedViewModel::updateCustomServerUrl,
                                    onCheckServer = { resolvedViewModel.checkServerProviders() },
                                    onSignInOAuth = { provider ->
                                        resolvedViewModel.signInWithOAuth(context, provider)
                                    },
                                    onDevTokenChanged = resolvedViewModel::updateDevTokenInput,
                                    onConnectDevToken = resolvedViewModel::connectWithDevToken,
                                    onOpenSelfHostingGuide = {
                                        openExternalUrl(context, RemDocs.SELF_HOSTING_GUIDE_URL)
                                    },
                                )
                            }
                        }
                    }

                    // 3. Daily Study Reminders
                    item(key = "reminders") {
                        RemGroupedSection(title = "Daily Reminders") {
                            Column(modifier = Modifier.fillMaxWidth()) {
                                Column(
                                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                    ) {
                                        Row(
                                            modifier = Modifier.weight(1f),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                                        ) {
                                            Icon(
                                                imageVector = Icons.Outlined.Notifications,
                                                contentDescription = null,
                                                tint = colors.accent,
                                                modifier = Modifier.size(20.dp),
                                            )
                                            Column {
                                                Text(
                                                    text = "Daily study reminder",
                                                    style = MaterialTheme.typography.titleSmall,
                                                    color = colors.text,
                                                )
                                                Text(
                                                    text = "Notifies you once a day only when cards are due.",
                                                    style = MaterialTheme.typography.bodySmall,
                                                    color = colors.muted,
                                                )
                                            }
                                        }
                                        Switch(
                                            checked = uiState.reminderPreferences.enabled,
                                            onCheckedChange = ::onToggleReminders,
                                            modifier = Modifier.testTag("settings.remindersToggle"),
                                        )
                                    }

                                    if (uiState.notificationPermissionDenied) {
                                        Text(
                                            text = "Notification permission was denied. Enable notifications for rem in Android Settings to receive daily reminders.",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = colors.danger,
                                            modifier = Modifier.testTag("settings.remindersPermissionNotice"),
                                        )
                                    }
                                }

                                RemGroupedDivider(startIndent = 16.dp)

                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable { showReminderTimePicker = true }
                                        .padding(horizontal = 16.dp, vertical = 14.dp)
                                        .testTag("settings.reminderTimeRow"),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Outlined.AccessTime,
                                            contentDescription = null,
                                            tint = colors.muted,
                                            modifier = Modifier.size(20.dp),
                                        )
                                        Text(
                                            text = "Reminder time",
                                            style = MaterialTheme.typography.bodyMedium,
                                            color = colors.text,
                                        )
                                    }
                                    Text(
                                        text = SettingsViewModel.formatReminderTime(
                                            hour = uiState.reminderPreferences.hour,
                                            minute = uiState.reminderPreferences.minute,
                                        ),
                                        style = MaterialTheme.typography.titleSmall
                                            .copy(fontWeight = FontWeight.SemiBold)
                                            .tabularNums(),
                                        color = if (colors.isDark) colors.easy else colors.accent,
                                        modifier = Modifier.testTag("settings.reminderTimeValue"),
                                    )
                                }
                            }
                        }
                    }

                    // 4. Backup & Import
                    item(key = "backup_import") {
                        RemGroupedSection(title = "Backup & Import") {
                            Column(
                                modifier = Modifier.padding(16.dp),
                                verticalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Text(
                                    text = "Export a portable JSON backup of your collection or import Anki .apkg / .colpkg decks.",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = colors.muted,
                                )
                                Button(
                                    onClick = importLaunchers.launchImportApkg,
                                    enabled = !importUiState.isBusy,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .testTag("settings.importApkgButton"),
                                    shape = RoundedCornerShape(RemLayout.radiusMd),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.FileOpen,
                                        contentDescription = null,
                                        modifier = Modifier.size(18.dp),
                                    )
                                    Spacer(modifier = Modifier.width(8.dp))
                                    Text("Import Anki Deck (.apkg / .colpkg)")
                                }
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    OutlinedButton(
                                        onClick = importLaunchers.launchExportBackup,
                                        enabled = !importUiState.isBusy,
                                        border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                                        modifier = Modifier
                                            .weight(1f)
                                            .testTag("settings.exportBackupButton"),
                                        shape = RoundedCornerShape(RemLayout.radiusMd),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Outlined.Upload,
                                            contentDescription = null,
                                            modifier = Modifier.size(16.dp),
                                        )
                                        Spacer(modifier = Modifier.width(6.dp))
                                        Text("Export JSON", maxLines = 1)
                                    }
                                    OutlinedButton(
                                        onClick = importLaunchers.launchImportBackup,
                                        enabled = !importUiState.isBusy,
                                        border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                                        modifier = Modifier
                                            .weight(1f)
                                            .testTag("settings.importBackupButton"),
                                        shape = RoundedCornerShape(RemLayout.radiusMd),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Outlined.Download,
                                            contentDescription = null,
                                            modifier = Modifier.size(16.dp),
                                        )
                                        Spacer(modifier = Modifier.width(6.dp))
                                        Text("Import JSON", maxLines = 1)
                                    }
                                }
                            }
                        }
                    }

                    // 5. Storage & Media Cleanup
                    item(key = "storage") {
                        RemGroupedSection(title = "Local Storage") {
                            Column(
                                modifier = Modifier.padding(16.dp),
                                verticalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                val storage = uiState.storageSummary
                                if (uiState.isLoadingStorage && storage == null) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                                    ) {
                                        CircularProgressIndicator(
                                            modifier = Modifier.size(18.dp),
                                            strokeWidth = 2.dp,
                                            color = colors.accent,
                                        )
                                        Text(
                                            text = "Calculating storage…",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = colors.muted,
                                        )
                                    }
                                } else if (storage != null) {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .testTag("settings.storageSummary"),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                    ) {
                                        StorageStatItem(label = "Decks", value = storage.totalDecks.toString())
                                        StorageStatItem(label = "Cards", value = storage.totalCards.toString())
                                        StorageStatItem(label = "Media", value = storage.assetCount.toString())
                                        StorageStatItem(
                                            label = "Size",
                                            value = SettingsViewModel.formatBytes(storage.assetBytes),
                                        )
                                    }
                                }

                                OutlinedButton(
                                    onClick = resolvedViewModel::sweepOrphanAssets,
                                    enabled = !uiState.isSweepingOrphans,
                                    border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .testTag("settings.sweepOrphansButton"),
                                    shape = RoundedCornerShape(RemLayout.radiusMd),
                                ) {
                                    if (uiState.isSweepingOrphans) {
                                        CircularProgressIndicator(
                                            modifier = Modifier.size(16.dp),
                                            strokeWidth = 2.dp,
                                        )
                                    } else {
                                        Icon(
                                            imageVector = Icons.Outlined.CleaningServices,
                                            contentDescription = null,
                                            modifier = Modifier.size(18.dp),
                                        )
                                    }
                                    Spacer(modifier = Modifier.width(8.dp))
                                    Text("Clean Up Unused Media")
                                }
                            }
                        }
                    }

                    // 6. About & Legal
                    item(key = "about") {
                        RemGroupedSection(title = "About") {
                            Column(modifier = Modifier.fillMaxWidth()) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 16.dp, vertical = 14.dp),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = "Version",
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = colors.text,
                                    )
                                    Text(
                                        text = "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                                        style = MaterialTheme.typography.bodyMedium.tabularNums(),
                                        color = colors.muted,
                                    )
                                }
                                RemGroupedDivider(startIndent = 16.dp)
                                ExternalLinkRow(
                                    label = "Privacy Policy",
                                    onClick = { openExternalUrl(context, RemDocs.PRIVACY_POLICY_URL) },
                                )
                                RemGroupedDivider(startIndent = 16.dp)
                                ExternalLinkRow(
                                    label = "Terms of Use",
                                    onClick = { openExternalUrl(context, RemDocs.TERMS_OF_USE_URL) },
                                )
                                RemGroupedDivider(startIndent = 16.dp)
                                ExternalLinkRow(
                                    label = "Support",
                                    onClick = { openExternalUrl(context, RemDocs.SUPPORT_URL) },
                                )
                            }
                        }
                    }
                }
            }
        }

        RemToastHost(
            state = toastState,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .navigationBarsPadding(),
        )
    }

    // Reminder Time Picker Dialog
    if (showReminderTimePicker) {
        val timePickerState = rememberTimePickerState(
            initialHour = uiState.reminderPreferences.hour,
            initialMinute = uiState.reminderPreferences.minute,
            is24Hour = false,
        )
        AlertDialog(
            onDismissRequest = { showReminderTimePicker = false },
            containerColor = colors.surface,
            title = { Text("Choose reminder time") },
            text = {
                Box(
                    modifier = Modifier.fillMaxWidth(),
                    contentAlignment = Alignment.Center,
                ) {
                    TimePicker(state = timePickerState)
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        resolvedViewModel.setReminderTime(
                            hour = timePickerState.hour,
                            minute = timePickerState.minute,
                        )
                        showReminderTimePicker = false
                    },
                    modifier = Modifier.testTag("settings.reminderTimeConfirm"),
                ) {
                    Text("Save")
                }
            },
            dismissButton = {
                TextButton(onClick = { showReminderTimePicker = false }) {
                    Text("Cancel")
                }
            },
        )
    }

    // Account Mismatch Confirmation Dialog
    val pendingSwitch = uiState.oauthState.pendingAccountSwitch
    if (pendingSwitch != null) {
        RemConfirmDialog(
            title = "Switch cloud account?",
            message = "This device's local library is bound to ${pendingSwitch.mismatch.boundAccountId} on " +
                "${pendingSwitch.mismatch.boundServerUrl}. Switching to ${pendingSwitch.mismatch.incomingAccountId} " +
                "will reset sync binding and upload your local decks to the new account.",
            confirmLabel = "Switch Account",
            destructive = true,
            onConfirm = { resolvedViewModel.confirmAccountSwitch(context) },
            onDismiss = resolvedViewModel::dismissAccountSwitch,
        )
    }

    // Sign Out Confirmation Dialog
    if (uiState.showSignOutDialog) {
        RemConfirmDialog(
            title = "Sign out of cloud sync?",
            message = "Your local decks and review history stay safely on this device, and you can sign back in anytime.",
            confirmLabel = "Sign Out",
            destructive = false,
            onConfirm = resolvedViewModel::confirmSignOut,
            onDismiss = resolvedViewModel::dismissSignOut,
        )
    }

    // Delete Cloud Account — Step 1: Warning
    if (uiState.deleteAccountStep == DeleteAccountStep.Warning) {
        val hasGooglePlay = uiState.canManageInGooglePlay
        val warningText = buildString {
            append("This permanently deletes your cloud account, synced decks, and cloud media backups. ")
            append("Your local library on this device will not be erased, but cloud sync will be disconnected.")
            if (hasGooglePlay) {
                append("\n\nWe will also cancel automatic renewals for your Google Play subscription, ")
                append("and you can verify cancellation anytime in Google Play Subscriptions.")
            }
        }
        RemConfirmDialog(
            title = "Delete cloud account?",
            message = warningText,
            confirmLabel = "Continue",
            destructive = true,
            onConfirm = resolvedViewModel::advanceDeleteCloudAccountToConfirm,
            onDismiss = resolvedViewModel::dismissDeleteCloudAccount,
        )
    }

    // Delete Cloud Account — Step 2: Explicit typed confirmation
    if (uiState.deleteAccountStep == DeleteAccountStep.ConfirmPhrase) {
        AlertDialog(
            onDismissRequest = resolvedViewModel::dismissDeleteCloudAccount,
            containerColor = colors.surface,
            modifier = Modifier.testTag("settings.deleteAccountConfirmDialog"),
            title = { Text("Confirm permanent deletion") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(
                        text = "Type ${SettingsUiState.DELETE_CONFIRM_KEYWORD} below to permanently delete your cloud account. This action cannot be undone.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.muted,
                    )
                    OutlinedTextField(
                        value = uiState.deleteConfirmInput,
                        onValueChange = resolvedViewModel::updateDeleteConfirmInput,
                        label = { Text("Type ${SettingsUiState.DELETE_CONFIRM_KEYWORD}") },
                        singleLine = true,
                        enabled = !uiState.isDeletingAccount,
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("settings.deleteConfirmInput"),
                    )
                }
            },
            confirmButton = {
                TextButton(
                    onClick = resolvedViewModel::confirmDeleteCloudAccount,
                    enabled = uiState.canConfirmAccountDeletion,
                    colors = ButtonDefaults.textButtonColors(contentColor = colors.danger),
                    modifier = Modifier.testTag("settings.deleteConfirmSubmit"),
                ) {
                    Text(if (uiState.isDeletingAccount) "Deleting…" else "Delete Forever")
                }
            },
            dismissButton = {
                TextButton(
                    onClick = resolvedViewModel::dismissDeleteCloudAccount,
                    enabled = !uiState.isDeletingAccount,
                ) {
                    Text("Cancel")
                }
            },
        )
    }

    // Backup & .apkg Import dialogs
    ImportExportDialogs(
        uiState = importUiState,
        onConfirmBackup = resolvedImportViewModel::confirmBackupImport,
        onCancelBackup = resolvedImportViewModel::cancelBackupImport,
        onConfirmApkg = resolvedImportViewModel::confirmApkgImport,
        onCancelApkg = resolvedImportViewModel::cancelApkgImport,
    )
}

@Composable
private fun SignedOutAuthCard(
    uiState: SettingsUiState,
    onToggleCustomServer: (Boolean) -> Unit,
    onCustomServerUrlChanged: (String) -> Unit,
    onCheckServer: () -> Unit,
    onSignInOAuth: (OAuthProviderModel) -> Unit,
    onDevTokenChanged: (String) -> Unit,
    onConnectDevToken: () -> Unit,
    onOpenSelfHostingGuide: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val providers = uiState.oauthState.providers
    val isBusy = uiState.oauthState.isAuthenticating || uiState.oauthState.isLoadingProviders

    Column(
        modifier = Modifier.padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = "Sync decks, FSRS reviews, and media across Android, iOS, desktop, and CLI.",
            style = MaterialTheme.typography.bodySmall,
            color = colors.muted,
        )

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = "Use self-hosted sync server",
                style = MaterialTheme.typography.bodyMedium,
                color = colors.text,
            )
            Switch(
                checked = uiState.useCustomServer,
                onCheckedChange = onToggleCustomServer,
                modifier = Modifier.testTag("settings.customServerToggle"),
            )
        }

        if (uiState.useCustomServer) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                OutlinedTextField(
                    value = uiState.customServerUrlInput,
                    onValueChange = onCustomServerUrlChanged,
                    label = { Text("Server URL") },
                    placeholder = { Text("https://sync.example.com") },
                    singleLine = true,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("settings.customServerInput"),
                )
                OutlinedButton(
                    onClick = onCheckServer,
                    enabled = !isBusy,
                    border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    modifier = Modifier.testTag("settings.checkServerButton"),
                ) {
                    Text("Check")
                }
            }
        } else if (uiState.oauthState.defaultServerUrl.isNotBlank()) {
            Text(
                text = "Server: ${uiState.oauthState.defaultServerUrl}",
                style = MaterialTheme.typography.labelSmall,
                color = colors.muted,
            )
        }

        if (uiState.oauthState.isLoadingProviders) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                CircularProgressIndicator(
                    modifier = Modifier.size(16.dp),
                    strokeWidth = 2.dp,
                    color = colors.accent,
                )
                Text(
                    text = "Checking available sign-in methods…",
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                )
            }
        }

        if (providers == null || providers.google) {
            OutlinedButton(
                onClick = { onSignInOAuth(OAuthProviderModel.Google) },
                enabled = !isBusy,
                modifier = Modifier
                    .widthIn(max = RemLayout.compactActionMaxWidth)
                    .fillMaxWidth()
                    .heightIn(min = 46.dp)
                    .testTag("settings.signInGoogleButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
                border = BorderStroke(RemLayout.hairline, colors.borderStrong),
            ) {
                GoogleLogoMark(size = 18.dp)
                Spacer(modifier = Modifier.width(10.dp))
                Text(
                    text = if (uiState.oauthState.isAuthenticating) "Signing in…" else "Continue with Google",
                    color = colors.text,
                )
            }
        }

        if (providers?.apple == true) {
            OutlinedButton(
                onClick = { onSignInOAuth(OAuthProviderModel.Apple) },
                enabled = !isBusy,
                modifier = Modifier
                    .widthIn(max = RemLayout.compactActionMaxWidth)
                    .fillMaxWidth()
                    .heightIn(min = 46.dp)
                    .testTag("settings.signInAppleButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
                border = BorderStroke(RemLayout.hairline, colors.borderStrong),
            ) {
                Text(
                    text = "Continue with Apple",
                    color = colors.text,
                )
            }
        }

        if (providers?.devToken == true) {
            RemGroupedDivider(startIndent = 0.dp)
            Text(
                text = "Self-hosted Dev Auth Token",
                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                color = colors.muted,
            )
            OutlinedTextField(
                value = uiState.devTokenInput,
                onValueChange = onDevTokenChanged,
                label = { Text("DEV_AUTH_TOKEN") },
                singleLine = true,
                visualTransformation = PasswordVisualTransformation(),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("settings.devTokenInput"),
            )
            Button(
                onClick = onConnectDevToken,
                enabled = !isBusy && uiState.devTokenInput.isNotBlank(),
                modifier = Modifier
                    .widthIn(max = RemLayout.compactActionMaxWidth)
                    .fillMaxWidth()
                    .testTag("settings.connectDevTokenButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
            ) {
                Icon(
                    imageVector = Icons.Outlined.Key,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(modifier = Modifier.width(8.dp))
                Text("Connect with Dev Token")
            }
        }

        uiState.oauthState.lastError?.takeIf { it.isNotBlank() }?.let { err ->
            Text(
                text = err,
                style = MaterialTheme.typography.bodySmall,
                color = colors.danger,
                modifier = Modifier.testTag("settings.authError"),
            )
        }

        TextButton(
            onClick = onOpenSelfHostingGuide,
            contentPadding = PaddingValues(0.dp),
        ) {
            Text("Self-hosting guide", style = MaterialTheme.typography.labelMedium)
            Spacer(modifier = Modifier.width(4.dp))
            Icon(
                imageVector = Icons.AutoMirrored.Outlined.OpenInNew,
                contentDescription = null,
                modifier = Modifier.size(14.dp),
            )
        }
    }
}

@Composable
private fun SignedInSyncCard(
    uiState: SettingsUiState,
    onSyncNow: () -> Unit,
    onRefreshAccount: () -> Unit,
    onStartTrial: () -> Unit,
    onSubscribeGooglePlay: () -> Unit,
    onRestorePurchases: () -> Unit,
    onManageGooglePlay: () -> Unit,
    onRequestSignOut: () -> Unit,
    onRequestDeleteAccount: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    val syncState = uiState.syncState
    val status = syncState.status
    val account = syncState.account
    val entitlement = uiState.entitlement
    val billingState = uiState.billingState

    val (syncLabel, syncTone) = when {
        syncState.isSyncing -> "Syncing…" to RemPillTone.Accent
        syncState.subscriptionRequired -> "Subscription required" to RemPillTone.Hard
        syncState.lastError != null -> "Sync error" to RemPillTone.Again
        syncState.isOffline -> "Offline" to RemPillTone.Neutral
        (status?.pendingOutboxCount ?: 0uL) > 0uL ->
            "${status?.pendingOutboxCount} pending" to RemPillTone.Hard

        else -> "Synced" to RemPillTone.Good
    }

    Column(
        modifier = Modifier.padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Account identity + sync pill
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = account?.email ?: status?.email ?: status?.accountId ?: "Signed in",
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.testTag("settings.accountEmail"),
                )
                status?.serverUrl?.takeIf { it.isNotBlank() }?.let { server ->
                    Text(
                        text = server,
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.muted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            RemPillBadge(
                text = syncLabel,
                tone = syncTone,
                modifier = Modifier.testTag("settings.syncStatusLabel"),
            )
        }

        syncState.lastError?.takeIf { it.isNotBlank() }?.let { errorMsg ->
            Text(
                text = errorMsg,
                style = MaterialTheme.typography.bodySmall,
                color = colors.danger,
            )
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Button(
                onClick = onSyncNow,
                enabled = !syncState.isSyncing && !syncState.subscriptionRequired,
                modifier = Modifier
                    .weight(1f)
                    .testTag("settings.syncNowButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
            ) {
                Icon(
                    imageVector = Icons.Outlined.Sync,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(modifier = Modifier.width(6.dp))
                Text(if (syncState.isSyncing) "Syncing…" else "Sync Now")
            }
            OutlinedButton(
                onClick = onRefreshAccount,
                enabled = !syncState.isSyncing,
                border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                shape = RoundedCornerShape(RemLayout.radiusMd),
            ) {
                Icon(
                    imageVector = Icons.Outlined.Refresh,
                    contentDescription = "Refresh account status",
                    modifier = Modifier.size(18.dp),
                )
            }
        }

        RemGroupedDivider(startIndent = 0.dp)

        // Play Payments-compliant subscription / paywall section
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.testTag("settings.billingSection"),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Icons.Outlined.WorkspacePremium,
                    contentDescription = null,
                    tint = colors.accent,
                    modifier = Modifier.size(20.dp),
                )
                Text(
                    text = "rem Cloud Sync Plan",
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                )
            }

            if (entitlement != null) {
                val statusSummary = buildString {
                    append(entitlementStateLabel(entitlement.state))
                    uiState.providerDisplayLabel?.let { label ->
                        append(" · ")
                        append(label)
                    }
                    entitlement.expiresAt?.let { expiresMs ->
                        val date = formatShortDate(expiresMs)
                        if (date != null) {
                            append(if (entitlement.cancelAtPeriodEnd) " · Ends $date" else " · Renews $date")
                        }
                    }
                }
                Text(
                    text = statusSummary,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                    modifier = Modifier.testTag("settings.entitlementSummary"),
                )
            }

            // Plain non-linked notice for cross-platform Polar / Apple subscriptions (Play Payments policy)
            uiState.externalBillingNotice?.let { notice ->
                Surface(
                    shape = RoundedCornerShape(RemLayout.radiusSm),
                    color = colors.surfaceInset,
                    border = BorderStroke(RemLayout.hairline, colors.border),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("settings.externalBillingNotice"),
                ) {
                    Text(
                        text = notice,
                        style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
                        color = colors.text,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                }
            }

            if (billingState.isPendingPurchase) {
                Surface(
                    shape = RoundedCornerShape(RemLayout.radiusSm),
                    color = colors.hardBg,
                    border = BorderStroke(RemLayout.hairline, colors.hard.copy(alpha = 0.35f)),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("settings.pendingPurchaseBanner"),
                ) {
                    Text(
                        text = "Your Google Play purchase is pending confirmation. Cloud sync will unlock automatically once Google Play completes payment.",
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.hard,
                        modifier = Modifier.padding(10.dp),
                    )
                }
            }

            if (uiState.canStartTrial) {
                val trialDays = entitlement?.trialDays ?: 30u
                Button(
                    onClick = onStartTrial,
                    enabled = !uiState.isStartingTrial,
                    modifier = Modifier
                        .widthIn(max = RemLayout.compactActionMaxWidth)
                        .fillMaxWidth()
                        .testTag("settings.startTrialButton"),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                ) {
                    Text(
                        if (uiState.isStartingTrial) "Starting trial…"
                        else "Start $trialDays-Day Free Trial (No Card)",
                    )
                }
            }

            if (uiState.canPurchaseInGooglePlay) {
                val priceLabel = billingState.product?.let {
                    "${it.formattedPrice} / ${it.billingPeriodLabel}"
                } ?: entitlement?.priceDisplay?.takeIf { it.isNotBlank() } ?: "$4.99/year"
                Button(
                    onClick = onSubscribeGooglePlay,
                    enabled = !billingState.isPurchasing,
                    modifier = Modifier
                        .widthIn(max = RemLayout.compactActionMaxWidth)
                        .fillMaxWidth()
                        .testTag("settings.subscribeGooglePlayButton"),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.onAccent,
                    ),
                ) {
                    Text(
                        if (billingState.isPurchasing) "Opening Google Play…"
                        else "Subscribe with Google Play ($priceLabel)",
                    )
                }
            }

            if (uiState.canManageInGooglePlay) {
                OutlinedButton(
                    onClick = onManageGooglePlay,
                    border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                    modifier = Modifier
                        .widthIn(max = RemLayout.compactActionMaxWidth)
                        .fillMaxWidth()
                        .testTag("settings.manageGooglePlayButton"),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                ) {
                    Text("Manage Subscription in Google Play")
                    Spacer(modifier = Modifier.width(6.dp))
                    Icon(
                        imageVector = Icons.AutoMirrored.Outlined.OpenInNew,
                        contentDescription = null,
                        modifier = Modifier.size(15.dp),
                    )
                }
            }

            if (entitlement?.state != EntitlementStateModel.SelfHosted) {
                OutlinedButton(
                    onClick = onRestorePurchases,
                    enabled = !uiState.isRestoringPurchases,
                    border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                    modifier = Modifier
                        .widthIn(max = RemLayout.compactActionMaxWidth)
                        .fillMaxWidth()
                        .testTag("settings.restorePurchasesButton"),
                    shape = RoundedCornerShape(RemLayout.radiusMd),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Restore,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(
                        if (uiState.isRestoringPurchases) "Restoring…"
                        else "Restore Google Play Purchases",
                    )
                }
            }

            billingState.lastError?.takeIf { it.isNotBlank() }?.let { err ->
                Text(
                    text = err,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.danger,
                )
            }
        }

        RemGroupedDivider(startIndent = 0.dp)

        // Sign Out & Delete Cloud Account
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            OutlinedButton(
                onClick = onRequestSignOut,
                enabled = !uiState.isSigningOut && !uiState.isDeletingAccount,
                border = BorderStroke(RemLayout.hairline, colors.borderStrong),
                modifier = Modifier
                    .weight(1f)
                    .testTag("settings.signOutButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
            ) {
                Icon(
                    imageVector = Icons.AutoMirrored.Outlined.Logout,
                    contentDescription = null,
                    modifier = Modifier.size(16.dp),
                )
                Spacer(modifier = Modifier.width(6.dp))
                Text("Sign Out")
            }

            OutlinedButton(
                onClick = onRequestDeleteAccount,
                enabled = !uiState.isSigningOut && !uiState.isDeletingAccount,
                colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.danger),
                border = BorderStroke(RemLayout.hairline, colors.danger.copy(alpha = 0.45f)),
                modifier = Modifier
                    .weight(1f)
                    .testTag("settings.deleteAccountButton"),
                shape = RoundedCornerShape(RemLayout.radiusMd),
            ) {
                Icon(
                    imageVector = Icons.Outlined.DeleteForever,
                    contentDescription = null,
                    modifier = Modifier.size(16.dp),
                )
                Spacer(modifier = Modifier.width(6.dp))
                Text("Delete Account", maxLines = 1)
            }
        }
    }
}

@Composable
private fun StorageStatItem(
    label: String,
    value: String,
) {
    val colors = RemThemeTokens.colors
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            text = value,
            style = MaterialTheme.typography.titleMedium
                .copy(fontWeight = FontWeight.SemiBold)
                .tabularNums(),
            color = colors.text,
        )
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = colors.muted,
        )
    }
}

@Composable
private fun ExternalLinkRow(
    label: String,
    onClick: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 14.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodyMedium,
            color = colors.text,
        )
        Icon(
            imageVector = Icons.AutoMirrored.Outlined.OpenInNew,
            contentDescription = null,
            tint = colors.faint,
            modifier = Modifier.size(16.dp),
        )
    }
}

private fun entitlementStateLabel(state: EntitlementStateModel): String = when (state) {
    EntitlementStateModel.SelfHosted -> "Self-hosted"
    EntitlementStateModel.None -> "Free local mode"
    EntitlementStateModel.Trialing -> "Free Trial"
    EntitlementStateModel.Active -> "Active"
    EntitlementStateModel.PastDue -> "Past Due"
    EntitlementStateModel.Expired -> "Expired"
}

private fun formatShortDate(epochMs: Long): String? = runCatching {
    Instant.ofEpochMilli(epochMs)
        .atZone(ZoneId.systemDefault())
        .toLocalDate()
        .format(DateTimeFormatter.ofPattern("MMM d, yyyy", Locale.US))
}.getOrNull()

private fun openExternalUrl(context: Context, url: String) {
    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
        addCategory(Intent.CATEGORY_BROWSABLE)
        if (context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
    runCatching { context.startActivity(intent) }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}
