import AuthenticationServices
import CoreHaptics
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var appState: AppState
    var showsDoneButton: Bool? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented

    @State private var useCustomServer: Bool = false
    @State private var customServerUrl: String = ""
    @State private var pendingAppleNonce: String = ""
    @State private var showPremiumPaywall: Bool = false

    private var primaryActionMaxWidth: CGFloat {
        360
    }

    private static var deviceSupportsHaptics: Bool {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return false
        }
        #if targetEnvironment(simulator)
        return true
        #else
        return CHHapticEngine.capabilitiesForHardware().supportsHaptics
        #endif
    }

    var body: some View {
        NavigationStack {
            Form {
                cloudSyncSection
                readingAndHabitSection
                yourDataSection
            }
            .remReadableListMargins()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDoneButton ?? isPresented {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            dismiss()
                        }
                        .fontWeight(.semibold)
                        .keyboardShortcut(.escape, modifiers: [])
                        .accessibilityIdentifier("settings.doneButton")
                    }
                }
            }
            .onAppear {
                if appState.expandCustomServerInSettings {
                    useCustomServer = true
                    appState.expandCustomServerInSettings = false
                }
                if CloudSyncFormatter.isCustomServer(
                    serverUrl: appState.syncStatus?.serverUrl,
                    defaultServerUrl: appState.syncStatus?.defaultServerUrl
                ), let bound = appState.syncStatus?.serverUrl {
                    useCustomServer = true
                    if customServerUrl.isEmpty {
                        customServerUrl = bound
                    }
                }
                if appState.syncStatus?.signedIn == true && !appState.needsReauth {
                    Task {
                        await appState.refreshAccount(triggerSyncIfUnlocked: appState.isSyncPaused)
                        if appState.canShowAppleSubscribe {
                            await appState.storeKit.loadProducts()
                        }
                    }
                }
            }
            .alert(
                "Switch cloud account?",
                isPresented: Binding(
                    get: { appState.pendingAccountSwitch != nil },
                    set: { if !$0 { appState.dismissPendingAccountSwitch() } }
                )
            ) {
                if let mismatch = appState.pendingAccountSwitch {
                    Button("Reset & sign in with Apple") {
                        Task { await appState.switchAccountWithReauth(provider: .apple, serverUrl: mismatch.serverUrl) }
                    }
                    Button("Reset & sign in with Google") {
                        Task { await appState.switchAccountWithReauth(provider: .google, serverUrl: mismatch.serverUrl) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    appState.dismissPendingAccountSwitch()
                }
            } message: {
                Text("This device is currently linked to another cloud account. Switching keeps your local cards and connects the new account.")
            }
            .sheet(isPresented: $showPremiumPaywall) {
                PremiumPaywallSheet(appState: appState)
                    .trackChildModalPresentation(in: appState)
                    .preferredColorScheme(appState.appearance.colorScheme)
            }
        }
    }

    // MARK: - Sections

    private var cloudSyncSection: some View {
        let isSignedIn = appState.syncStatus?.signedIn == true
        return Section {
            if isSignedIn {
                signedInRows
            } else {
                signedOutCard
            }
        } header: {
            Text("Cloud Sync")
        } footer: {
            if isSignedIn {
                cloudSyncFooter
            }
        }
    }

    @ViewBuilder
    private var cloudSyncFooter: some View {
        let isPaused = appState.isSyncPaused
        let needsReauth = appState.needsReauth
        let pending = appState.syncStatus?.pendingOutboxCount ?? 0
        if needsReauth {
            if pending > 0 {
                let changeWord = pending == 1 ? "change" : "changes"
                Text("\(pending) \(changeWord) saved locally · will sync after reconnecting")
                    .font(.caption)
                    .foregroundStyle(RemColor.muted)
            }
        } else if let err = appState.lastSyncError, !isPaused {
            Text(err)
                .font(.caption)
                .foregroundStyle(RemColor.again)
        } else if !isPaused && pending > 0 {
            let changeWord = pending == 1 ? "change" : "changes"
            Text("\(pending) \(changeWord) waiting to sync")
                .font(.caption)
                .foregroundStyle(RemColor.muted)
        } else if !isPaused, let last = appState.lastSyncedAt {
            Text("Last synced \(CloudSyncFormatter.relativeLastSynced(last))")
                .font(.caption)
                .foregroundStyle(RemColor.muted)
        }
    }

    @ViewBuilder
    private var signedInRows: some View {
        let ent = appState.entitlement
        let entState = appState.effectiveEntitlementState
        let isPaused = appState.isSyncPaused
        let trialDays = Int(ent?.trialDays ?? 30)
        let daysLeft = CloudSyncFormatter.daysRemaining(ent?.expiresAt)

        NavigationLink {
            CloudAccountView(appState: appState)
        } label: {
            HStack(spacing: 12) {
                RemLogoBadge(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(accountRowTitle(state: entState))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(RemColor.text)
                    if let subtitle = accountRowSubtitle(ent: ent, state: entState, daysLeft: daysLeft) {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(RemColor.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                syncStatusBadge(state: entState)
            }
            .padding(.vertical, 2)
        }

        if appState.needsReauth {
            reconnectCard
        } else if entState == .none || entState == .expired || entState == .pastDue {
            VStack(alignment: .leading, spacing: 10) {
                Text(pausedCardTitle(state: entState))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RemColor.text)

                Text(pausedCardBody(state: entState, provider: ent?.provider, trialDays: trialDays))
                    .font(.footnote)
                    .foregroundStyle(RemColor.muted)
                    .lineSpacing(2)

                let showTrialButton = (entState == .none || entState == .expired)
                    && (ent?.canStartTrial ?? (entState == .none))
                let upgradeTitle = appState.storeKit.localizedPrice.map {
                    "Upgrade to Premium — \($0)/year"
                } ?? "Upgrade to Premium"

                VStack(alignment: .leading, spacing: 10) {
                    if showTrialButton && appState.canShowAppleSubscribe {
                        adaptiveButtonPair {
                            Button {
                                Task { await appState.startTrial() }
                            } label: {
                                HStack(spacing: 8) {
                                    if appState.isStartingTrial {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                    Text(appState.isStartingTrial ? "Starting trial…" : "Start \(trialDays)-day free trial")
                                        .fontWeight(.semibold)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                            .controlSize(.large)
                            .tint(RemColor.accent)
                            .hoverEffect()
                            .disabled(appState.isStartingTrial || appState.isCheckingEntitlement)
                        } second: {
                            Button {
                                showPremiumPaywall = true
                            } label: {
                                Text(upgradeTitle)
                                    .fontWeight(.semibold)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                            .controlSize(.large)
                            .tint(RemColor.accent)
                            .hoverEffect()
                            .disabled(appState.isStartingTrial || appState.storeKit.isPurchasing)
                        }
                        .padding(.top, 2)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            if showTrialButton {
                                Button {
                                    Task { await appState.startTrial() }
                                } label: {
                                    HStack(spacing: 8) {
                                        if appState.isStartingTrial {
                                            ProgressView()
                                                .controlSize(.small)
                                        }
                                        Text(appState.isStartingTrial ? "Starting trial…" : "Start \(trialDays)-day free trial")
                                            .fontWeight(.semibold)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.roundedRectangle(radius: 12))
                                .controlSize(.large)
                                .tint(RemColor.accent)
                                .hoverEffect()
                                .disabled(appState.isStartingTrial || appState.isCheckingEntitlement)
                                .padding(.top, 2)
                            }

                            if appState.canShowAppleSubscribe {
                                Button {
                                    showPremiumPaywall = true
                                } label: {
                                    Text(upgradeTitle)
                                        .fontWeight(.semibold)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.roundedRectangle(radius: 12))
                                .controlSize(.large)
                                .tint(RemColor.accent)
                                .hoverEffect()
                                .disabled(appState.storeKit.isPurchasing)
                                .padding(.top, 2)
                            }
                        }
                        .frame(maxWidth: primaryActionMaxWidth)
                    }

                    if entState == .pastDue && appState.canShowAppleManageSubscription {
                        Button {
                            Task { await appState.manageAppleSubscription() }
                        } label: {
                            Text("Manage subscription")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                        .controlSize(.large)
                        .tint(RemColor.accent)
                        .hoverEffect()
                        .frame(maxWidth: primaryActionMaxWidth)
                        .padding(.top, 2)
                    }

                    Button {
                        Task { _ = await appState.restoreApplePurchases() }
                    } label: {
                        HStack(spacing: 6) {
                            if appState.storeKit.isRestoring {
                                ProgressView().controlSize(.mini)
                            }
                            Text(appState.storeKit.isRestoring ? "Restoring purchases…" : "Restore purchases")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(RemColor.accent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(appState.storeKit.isRestoring || appState.storeKit.isPurchasing)
                    .frame(maxWidth: showTrialButton && appState.canShowAppleSubscribe && horizontalSizeClass == .regular ? 720 : primaryActionMaxWidth)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(entState == .pastDue ? RemColor.hardBg : RemColor.bgInset)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        entState == .pastDue ? RemColor.hard.opacity(0.28) : RemColor.border,
                        lineWidth: 1
                    )
            )
            .padding(.vertical, 4)
        }

        if appState.needsReauth {
            EmptyView()
        } else if isPaused || entState == .pastDue {
            Button {
                Task { await appState.checkAccessAndRetrySync() }
            } label: {
                HStack {
                    Text(appState.isCheckingEntitlement || appState.isSyncing ? "Checking access…" : "Check access & retry sync")
                        .foregroundStyle(
                            (appState.isCheckingEntitlement || appState.isSyncing) ? RemColor.muted : RemColor.accent
                        )
                    Spacer()
                    if appState.isCheckingEntitlement || appState.isSyncing {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(appState.isCheckingEntitlement || appState.isSyncing)
        } else {
            if appState.canShowAppleSubscribe {
                Button {
                    showPremiumPaywall = true
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Upgrade to rem Premium")
                                .foregroundStyle(RemColor.accent)
                            if let price = appState.storeKit.localizedPrice {
                                Text("\(price)/year via App Store")
                                    .font(.caption)
                                    .foregroundStyle(RemColor.muted)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RemColor.faint)
                    }
                }
            }

            Button {
                Task { await appState.syncNow(silent: false) }
            } label: {
                HStack {
                    Text(syncActionLabel)
                        .foregroundStyle(appState.isSyncing ? RemColor.muted : RemColor.accent)
                    Spacer()
                    if appState.isSyncing {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(appState.isSyncing)
        }
    }

    private var reconnectCard: some View {
        let provider = appState.syncStatus?.provider?.lowercased()
        let boundServerUrl = appState.syncStatus?.serverUrl
        let showApple = provider == "apple" || (provider != "google")
        let showGoogle = provider == "google" || (provider != "apple")

        return VStack(alignment: .leading, spacing: 10) {
            Text("Session expired")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RemColor.text)

            Text("Your cloud session expired. Your decks and cards are safe on this device. Sign in again to resume syncing.")
                .font(.footnote)
                .foregroundStyle(RemColor.muted)
                .lineSpacing(2)

            Group {
                if showApple && showGoogle {
                    VStack(alignment: .leading, spacing: 10) {
                        adaptiveButtonPair {
                            reconnectAppleButton(boundServerUrl: boundServerUrl)
                        } second: {
                            reconnectGoogleButton(boundServerUrl: boundServerUrl)
                        }
                        retrySessionButton
                            .frame(maxWidth: primaryActionMaxWidth)
                    }
                } else {
                    adaptiveButtonPair {
                        if showApple {
                            reconnectAppleButton(boundServerUrl: boundServerUrl)
                        } else {
                            reconnectGoogleButton(boundServerUrl: boundServerUrl)
                        }
                    } second: {
                        retrySessionButton
                    }
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RemColor.againBg)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(RemColor.again.opacity(0.28), lineWidth: 1)
        )
        .padding(.vertical, 4)
    }

    private var retrySessionButton: some View {
        let isRetrying = appState.isCheckingEntitlement || appState.isSyncing
        let isDisabled = isRetrying || appState.isAuthenticating
        return Button {
            Task { await appState.checkAccessAndRetrySync() }
        } label: {
            HStack(spacing: 8) {
                if isRetrying {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RemColor.text)
                }
                Text(isRetrying ? "Retrying…" : "Retry")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(RemColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(RemAuthButtonStyle())
        .hoverEffect(.highlight)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.6 : 1.0)
        .accessibilityIdentifier("settings.retrySessionButton")
    }

    private func reconnectAppleButton(boundServerUrl: String?) -> some View {
        let isBusy = appState.isAuthenticating || appState.isCheckingEntitlement || appState.isSyncing
        return SignInWithAppleButton(.signIn) { request in
            let rawNonce = AuthSessionManager.generateNonce()
            pendingAppleNonce = rawNonce
            request.requestedScopes = [.email]
            request.nonce = AuthSessionManager.sha256Hex(rawNonce)
        } onCompletion: { result in
            let rawNonce = pendingAppleNonce
            pendingAppleNonce = ""
            do {
                let credential = try AuthSessionManager.parseAppleAuthorizationResult(
                    result,
                    rawNonce: rawNonce
                )
                Task {
                    await appState.signInWithAppleNative(
                        credential: credential,
                        customServerUrl: boundServerUrl
                    )
                }
            } catch OAuthFlowError.cancelled {
                return
            } catch {
                appState.showToast(error.remDisplayMessage)
            }
        }
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .hoverEffect(.highlight)
        .id(colorScheme)
        .disabled(isBusy)
        .opacity(isBusy ? 0.6 : 1.0)
        .accessibilityIdentifier("settings.reconnectAppleButton")
    }

    private func reconnectGoogleButton(boundServerUrl: String?) -> some View {
        let isBusy = appState.isAuthenticating || appState.isCheckingEntitlement || appState.isSyncing
        return Button {
            Task {
                await appState.signIn(
                    provider: .google,
                    customServerUrl: boundServerUrl
                )
            }
        } label: {
            HStack(spacing: 8) {
                GoogleLogoMark(size: 16)
                Text(appState.isAuthenticating ? "Signing in…" : "Reconnect with Google")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(RemColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(RemAuthButtonStyle())
        .hoverEffect(.highlight)
        .disabled(isBusy)
        .opacity(isBusy ? 0.6 : 1.0)
        .accessibilityIdentifier("settings.reconnectGoogleButton")
    }

    private var signedOutCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Local-only mode")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RemColor.text)
                Text("Your decks stay on this device. Sign in to sync decks, study progress, and images across your devices.")
                    .font(.footnote)
                    .foregroundStyle(RemColor.muted)
                    .lineSpacing(2)
            }

            adaptiveButtonPair {
                SignInWithAppleButton(.continue) { request in
                    let rawNonce = AuthSessionManager.generateNonce()
                    pendingAppleNonce = rawNonce
                    request.requestedScopes = [.email]
                    request.nonce = AuthSessionManager.sha256Hex(rawNonce)
                } onCompletion: { result in
                    let rawNonce = pendingAppleNonce
                    pendingAppleNonce = ""
                    do {
                        let credential = try AuthSessionManager.parseAppleAuthorizationResult(
                            result,
                            rawNonce: rawNonce
                        )
                        Task {
                            await appState.signInWithAppleNative(
                                credential: credential,
                                customServerUrl: useCustomServer ? customServerUrl : nil
                            )
                        }
                    } catch OAuthFlowError.cancelled {
                        return
                    } catch {
                        appState.showToast(error.remDisplayMessage)
                    }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .hoverEffect(.highlight)
                .id(colorScheme)
                .disabled(appState.isAuthenticating)
                .opacity(appState.isAuthenticating ? 0.6 : 1.0)
                .accessibilityIdentifier("settings.signInAppleButton")
            } second: {
                Button {
                    Task {
                        await appState.signIn(
                            provider: .google,
                            customServerUrl: useCustomServer ? customServerUrl : nil
                        )
                    }
                } label: {
                    HStack(spacing: 8) {
                        GoogleLogoMark(size: 16)
                        Text(appState.isAuthenticating ? "Signing in…" : "Continue with Google")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(RemColor.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .buttonStyle(RemAuthButtonStyle())
                .hoverEffect(.highlight)
                .disabled(appState.isAuthenticating)
                .opacity(appState.isAuthenticating ? 0.6 : 1.0)
                .accessibilityIdentifier("settings.signInGoogleButton")
            }

            DisclosureGroup("Custom server", isExpanded: $useCustomServer) {
                VStack(alignment: .leading, spacing: 7) {
                    TextField(
                        "https://sync.example.com",
                        text: $customServerUrl
                    )
                    .font(.footnote.monospaced())
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(RemColor.bgInset)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(RemColor.borderStrong, lineWidth: 1)
                    )

                    HStack(spacing: 4) {
                        Text("Connect to your own server.")
                            .foregroundStyle(RemColor.faint)
                        Link("Setup guide ↗", destination: RemDocs.selfHostingGuideURL)
                            .foregroundStyle(RemColor.faint)
                            .underline()
                            .hoverEffect(.highlight)
                    }
                    .font(.caption)
                }
                .padding(.top, 6)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(RemColor.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private var readingAndHabitSection: some View {
        Section("Reading & Habit") {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Card text size")
                        .foregroundStyle(RemColor.text)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    Picker("Card text size", selection: $appState.cardTextSize) {
                        ForEach(CardTextSize.allCases) { size in
                            Text(size.shortLabel)
                                .accessibilityLabel(size.menuLabel)
                                .tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 132)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Card text size")
                        .foregroundStyle(RemColor.text)
                    Picker("Card text size", selection: $appState.cardTextSize) {
                        ForEach(CardTextSize.allCases) { size in
                            Text(size.shortLabel)
                                .accessibilityLabel(size.menuLabel)
                                .tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text("Theme")
                        .foregroundStyle(RemColor.text)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    Picker("Theme", selection: $appState.appearance) {
                        ForEach(AppAppearance.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(minWidth: 164, idealWidth: 186, maxWidth: 200)
                    .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Theme")
                        .foregroundStyle(RemColor.text)
                    Picker("Theme", selection: $appState.appearance) {
                        ForEach(AppAppearance.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            if Self.deviceSupportsHaptics {
                Toggle("Haptic grade feedback", isOn: $appState.hapticsEnabled)
                    .tint(RemColor.accent)
            }

            Toggle(isOn: Binding(
                get: { appState.reminderEnabled },
                set: { next in Task { await appState.setReminderEnabled(next) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Daily reminder")
                        .foregroundStyle(RemColor.text)
                    Text("Only notifies if cards are still due")
                        .font(.caption)
                        .foregroundStyle(RemColor.muted)
                }
            }
            .tint(RemColor.accent)

            if appState.reminderEnabled {
                DatePicker(
                    "Reminder time",
                    selection: $appState.reminderDate,
                    displayedComponents: .hourAndMinute
                )
                .tint(RemColor.accent)
            }
        }
    }

    private var yourDataSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text("On this device")
                    .foregroundStyle(RemColor.text)
                Text(storageSubtitle)
                    .font(.caption)
                    .foregroundStyle(RemColor.muted)
            }

            ShareLink(
                item: BackupExportTransferable(appState: appState),
                preview: SharePreview(
                    "rem Backup",
                    icon: Image(systemName: "doc.text")
                )
            ) {
                HStack {
                    Text(appState.isExportingBackup ? "Exporting backup…" : "Export backup")
                        .foregroundStyle(appState.canRequestDeckImport ? RemColor.text : RemColor.muted)
                    Spacer()
                    if appState.isExportingBackup {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(RemColor.muted)
                    }
                }
            }
            .disabled(!appState.canRequestDeckImport)

            Button {
                appState.requestDeckImport(.backup)
            } label: {
                HStack {
                    Text(appState.isImportingBackup ? "Importing backup…" : "Import backup (JSON)")
                        .foregroundStyle(appState.isImportingBackup ? RemColor.muted : RemColor.text)
                    Spacer()
                    if appState.isImportingBackup {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .foregroundStyle(RemColor.muted)
                    }
                }
            }
            .disabled(!appState.canRequestDeckImport)

            Button {
                appState.requestDeckImport(.apkg)
            } label: {
                HStack {
                    Text(appState.isImportingApkg ? "Importing Anki deck…" : "Import Anki deck (.apkg)")
                        .foregroundStyle(appState.isImportingApkg ? RemColor.muted : RemColor.text)
                    Spacer()
                    if appState.isImportingApkg {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "tray.and.arrow.down")
                            .foregroundStyle(RemColor.muted)
                    }
                }
            }
            .disabled(!appState.canRequestDeckImport)
        } header: {
            Text("Your Data")
        } footer: {
            legalFooter
        }
    }

    private var legalFooter: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Spacer()
                Link("Privacy Policy", destination: RemDocs.privacyPolicyURL)
                    .hoverEffect(.highlight)
                Text("·").foregroundStyle(RemColor.borderStrong)
                Link("Terms of Use", destination: RemDocs.termsOfUseURL)
                    .hoverEffect(.highlight)
                Text("·").foregroundStyle(RemColor.borderStrong)
                Link("Support", destination: RemDocs.supportURL)
                    .hoverEffect(.highlight)
                Spacer()
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(RemColor.muted)

            if let versionLabel = appVersionLabel {
                Text(versionLabel)
                    .font(.caption)
                    .foregroundStyle(RemColor.faint)
            }
        }
        .textCase(nil)
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
        .padding(.bottom, 28)
    }

    @ViewBuilder
    private func adaptiveButtonPair<A: View, B: View>(
        @ViewBuilder first: () -> A,
        @ViewBuilder second: () -> B
    ) -> some View {
        AdaptiveButtonPairView(
            isRegular: horizontalSizeClass == .regular,
            first: first(),
            second: second()
        )
    }

    // MARK: - Helpers

    private var appVersionLabel: String? {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        if let short, let build, !short.isEmpty, !build.isEmpty {
            return "rem \(short) (\(build))"
        }
        if let short, !short.isEmpty {
            return "rem \(short)"
        }
        return nil
    }

    private var syncActionLabel: String {
        if appState.isSyncing {
            return "Syncing…"
        }
        return appState.lastSyncError != nil ? "Retry sync" : "Sync now"
    }

    private func accountRowTitle(state: EntitlementStateDto) -> String {
        switch state {
        case .selfHosted: return "Self-hosted sync"
        case .none: return "rem Cloud"
        case .active, .trialing, .pastDue, .expired: return "rem Premium"
        }
    }

    private func accountRowSubtitle(
        ent: EntitlementInfoDto?,
        state: EntitlementStateDto,
        daysLeft: Int?
    ) -> String? {
        if appState.needsReauth {
            return "Session expired · reconnect to sync"
        }
        switch state {
        case .active:
            if let dateStr = CloudSyncFormatter.formattedShortDate(ent?.expiresAt) {
                let verb = (ent?.cancelAtPeriodEnd ?? false) ? "Ends" : "Renews"
                return "\(verb) \(dateStr)"
            }
            return "Active"
        case .trialing:
            return daysLeft.map { "Free trial · \($0)d left" } ?? "Free trial"
        case .pastDue:
            return "Payment issue"
        case .expired:
            return "Subscription ended"
        case .none:
            return "Not active"
        case .selfHosted:
            return CloudSyncFormatter.displayServerHost(serverUrl: appState.syncStatus?.serverUrl) ?? "Custom server"
        }
    }

    private func syncStatusBadge(state: EntitlementStateDto) -> some View {
        if appState.needsReauth {
            return RemPillBadge(text: "Sign in again", tone: .again)
        }
        let pending = appState.syncStatus?.pendingOutboxCount ?? 0
        switch state {
        case .pastDue:
            return RemPillBadge(text: "Past due", tone: .hard)
        case .expired, .none:
            return RemPillBadge(text: "Paused", tone: .hard)
        case .active, .trialing, .selfHosted:
            if appState.lastSyncError != nil {
                return RemPillBadge(text: pending > 0 ? "Pending" : "Error", tone: pending > 0 ? .hard : .again)
            }
            if pending > 0 {
                return RemPillBadge(text: "\(pending) pending", tone: .hard)
            }
            return RemPillBadge(text: "Synced", tone: .good)
        }
    }

    private func pausedCardTitle(state: EntitlementStateDto) -> String {
        switch state {
        case .none: return "Activate rem Premium"
        case .pastDue: return "Payment issue"
        case .expired: return "Sync paused"
        default: return "Cloud sync paused"
        }
    }

    private func pausedCardBody(state: EntitlementStateDto, provider: String?, trialDays: Int) -> String {
        switch state {
        case .none:
            return "All local features stay free forever. Start a \(trialDays)-day free trial with no card required to sync across your devices."
        case .pastDue:
            if provider == "apple" {
                return "We couldn't renew your App Store subscription. Your cards stay safely on this device."
            }
            if provider == "google_play" {
                return "We couldn't renew your Google Play subscription. Your cards stay safely on this device."
            }
            return "There is a billing issue with your rem Premium plan. Your cards stay safely on this device."
        case .expired:
            return "Your trial or rem Premium plan has ended. Your cards stay safely on this device, and you can keep studying offline anytime."
        default:
            return "Your cards stay safely on this device."
        }
    }

    private var storageSubtitle: String {
        guard let summary = appState.storageSummary else { return "Calculating…" }
        let cardWord = summary.totalCards == 1 ? "card" : "cards"
        let imageWord = summary.assetCount == 1 ? "image" : "images"
        let mb = Double(summary.assetBytes) / 1_048_576.0
        let sizeText = mb < 0.1 && summary.assetBytes > 0 ? "< 0.1 MB" : String(format: "%.1f MB", mb)
        if summary.assetCount == 0 {
            return "\(summary.totalCards) \(cardWord)"
        }
        return "\(summary.totalCards) \(cardWord) · \(summary.assetCount) \(imageWord) · \(sizeText)"
    }
}

// MARK: - Account Detail Screen

struct CloudAccountView: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var showSignOutConfirm: Bool = false
    @State private var showDeleteAccountConfirm: Bool = false
    @State private var showPremiumPaywall: Bool = false

    var body: some View {
        let ent = appState.entitlement
        let entState = appState.effectiveEntitlementState

        Form {
            if entState != .selfHosted {
                subscriptionSection(ent: ent, state: entState)
            }
            accountIdentitySection
            signOutSection
            deleteAccountSection
        }
        .remReadableListMargins()
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if appState.canShowAppleSubscribe && appState.storeKit.product == nil {
                Task { await appState.storeKit.loadProducts() }
            }
        }
        .onChange(of: appState.syncStatus?.signedIn) { _, isSignedIn in
            if isSignedIn != true {
                dismiss()
            }
        }
        .alert("Sign out?", isPresented: $showSignOutConfirm) {
            Button("Sign Out", role: .destructive) {
                Task {
                    await appState.signOut()
                    if appState.syncStatus?.signedIn != true {
                        dismiss()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your decks and cards will stay on this device. Cloud sync will pause until you sign in again.")
        }
        .alert("Delete cloud account?", isPresented: $showDeleteAccountConfirm) {
            Button("Delete cloud data", role: .destructive) {
                Task {
                    await appState.deleteCloudAccount()
                    if appState.syncStatus?.signedIn != true {
                        dismiss()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if appState.canShowAppleManageSubscription {
                Text("Permanently removes your synced data and images from the sync server. Your local cards on this device remain intact. Deleting your cloud account does not cancel your App Store subscription — cancel it in Settings → Apple Account → Subscriptions.")
            } else {
                Text("Permanently removes your synced data and images from the sync server. Your local cards on this device remain intact.")
            }
        }
        .sheet(isPresented: $showPremiumPaywall) {
            PremiumPaywallSheet(appState: appState)
                .trackChildModalPresentation(in: appState)
                .preferredColorScheme(appState.appearance.colorScheme)
        }
    }

    private func subscriptionSection(ent: EntitlementInfoDto?, state: EntitlementStateDto) -> some View {
        Section("Subscription") {
            HStack {
                Text("Plan")
                    .foregroundStyle(RemColor.text)
                Spacer()
                Text(planDisplayName(state: state))
                    .foregroundStyle(state == .pastDue ? RemColor.hard : RemColor.muted)
            }

            if let billedVia = CloudSyncFormatter.billingProviderDisplayName(ent?.provider) {
                HStack {
                    Text("Billed via")
                        .foregroundStyle(RemColor.text)
                    Spacer()
                    Text(billedVia)
                        .foregroundStyle(RemColor.muted)
                }
            }

            if let dateLabel = renewalDateLabel(ent: ent, state: state),
               let dateStr = CloudSyncFormatter.formattedShortDate(ent?.expiresAt) {
                HStack {
                    Text(dateLabel)
                        .foregroundStyle(RemColor.text)
                    Spacer()
                    Text(dateStr)
                        .foregroundStyle(RemColor.muted)
                }
            }

            if appState.canShowAppleManageSubscription {
                Button {
                    Task { await appState.manageAppleSubscription() }
                } label: {
                    HStack {
                        Text("Manage subscription")
                            .foregroundStyle(RemColor.text)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RemColor.faint)
                    }
                }
            } else if appState.canShowAppleSubscribe {
                Button {
                    showPremiumPaywall = true
                } label: {
                    HStack {
                        Text("Upgrade to rem Premium")
                            .foregroundStyle(RemColor.accent)
                        Spacer()
                        if let price = appState.storeKit.localizedPrice {
                            Text("\(price)/yr")
                                .font(.subheadline)
                                .foregroundStyle(RemColor.muted)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RemColor.faint)
                    }
                }
            }

            if appState.canShowAppleSubscribe || state == .expired || state == .none {
                Button {
                    Task { _ = await appState.restoreApplePurchases() }
                } label: {
                    HStack {
                        Text(appState.storeKit.isRestoring ? "Restoring purchases…" : "Restore purchases")
                            .foregroundStyle(appState.storeKit.isRestoring ? RemColor.muted : RemColor.accent)
                        Spacer()
                        if appState.storeKit.isRestoring {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(appState.storeKit.isRestoring || appState.storeKit.isPurchasing)
            }
        }
        .listRowSeparatorTint(RemColor.border)
    }

    private var accountIdentitySection: some View {
        let status = appState.syncStatus
        let visibleEmail = CloudSyncFormatter.visibleEmail(status?.email)
        let isCustomServer = CloudSyncFormatter.isCustomServer(
            serverUrl: status?.serverUrl,
            defaultServerUrl: status?.defaultServerUrl
        )

        return Section("Cloud Account") {
            HStack {
                Text("Signed in with")
                    .foregroundStyle(RemColor.text)
                Spacer()
                Text(CloudSyncFormatter.providerDisplayName(status?.provider))
                    .foregroundStyle(RemColor.muted)
            }

            if let email = visibleEmail {
                HStack {
                    Text("Email")
                        .foregroundStyle(RemColor.text)
                    Spacer(minLength: 12)
                    Text(email)
                        .foregroundStyle(RemColor.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if isCustomServer, let host = CloudSyncFormatter.displayServerHost(serverUrl: status?.serverUrl) {
                HStack {
                    Text("Server")
                        .foregroundStyle(RemColor.text)
                    Spacer(minLength: 12)
                    Text(host)
                        .font(.caption.monospaced())
                        .foregroundStyle(RemColor.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .listRowSeparatorTint(RemColor.border)
    }

    private var signOutSection: some View {
        Section {
            Button {
                showSignOutConfirm = true
            } label: {
                Text("Sign out")
                    .foregroundStyle(RemColor.text)
            }
        }
        .listRowSeparatorTint(RemColor.border)
    }

    private var deleteAccountSection: some View {
        Section {
            Button(role: .destructive) {
                showDeleteAccountConfirm = true
            } label: {
                Text("Delete cloud account")
            }
        } footer: {
            Text("Signing out or deleting your cloud account never deletes cards stored on this device.")
                .font(.caption)
                .foregroundStyle(RemColor.muted)
        }
        .listRowSeparatorTint(RemColor.border)
    }

    private func planDisplayName(state: EntitlementStateDto) -> String {
        switch state {
        case .active: return "rem Premium"
        case .trialing: return "Free trial"
        case .pastDue: return "Payment issue"
        case .expired: return "Expired"
        case .none: return "Not active"
        case .selfHosted: return "Self-hosted"
        }
    }

    private func renewalDateLabel(ent: EntitlementInfoDto?, state: EntitlementStateDto) -> String? {
        switch state {
        case .trialing: return "Trial ends"
        case .expired: return "Ended"
        case .active, .pastDue: return (ent?.cancelAtPeriodEnd ?? false) ? "Ends" : "Renews"
        case .none, .selfHosted: return nil
        }
    }
}

// MARK: - Formatting Helpers

enum CloudSyncFormatter {
    private static let relativeSyncFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func relativeLastSynced(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 {
            return "just now"
        }
        return relativeSyncFormatter.localizedString(for: date, relativeTo: now)
    }

    /// Returns a clean user-facing email, hiding empty values and Apple Hide My Email relay addresses.
    static func visibleEmail(_ rawEmail: String?) -> String? {
        guard let trimmed = rawEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        if trimmed.lowercased().hasSuffix("@privaterelay.appleid.com") {
            return nil
        }
        return trimmed
    }

    static func daysRemaining(_ expiresAt: Int64?, nowMs: Int64 = RemStore.nowMs()) -> Int? {
        guard let expiresAt else { return nil }
        let remainingMs = max(0, expiresAt - nowMs)
        return max(1, Int((remainingMs + 86_400_000 - 1) / 86_400_000))
    }

    static func formattedShortDate(_ epochMs: Int64?) -> String? {
        guard let epochMs else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(epochMs) / 1000.0)
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func isCustomServer(serverUrl: String?, defaultServerUrl: String?) -> Bool {
        guard let serverUrl, let defaultServerUrl else { return false }
        let normalizedServer = serverUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let normalizedDefault = defaultServerUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        return !normalizedServer.isEmpty && normalizedServer != normalizedDefault
    }

    static func displayServerHost(serverUrl: String?) -> String? {
        guard let serverUrl else { return nil }
        let trimmed = serverUrl
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("https://") {
            return String(trimmed.dropFirst("https://".count))
        }
        if trimmed.lowercased().hasPrefix("http://") {
            return String(trimmed.dropFirst("http://".count))
        }
        return trimmed
    }

    static func providerDisplayName(_ provider: String?) -> String {
        switch provider?.lowercased() {
        case "apple": return "Apple"
        case "google": return "Google"
        default: return "Cloud"
        }
    }

    static func billingProviderDisplayName(_ provider: String?) -> String? {
        switch provider?.lowercased() {
        case "apple": return "App Store"
        case "google_play": return "Google Play"
        case "polar", "web", "stripe": return "Web"
        default: return nil
        }
    }
}

private struct AdaptiveButtonPairView<First: View, Second: View>: View {
    let isRegular: Bool
    let first: First
    let second: Second

    @State private var containerWidth: CGFloat = 0

    private var useHorizontalLayout: Bool {
        containerWidth > 0 ? containerWidth >= 420 : isRegular
    }

    var body: some View {
        Group {
            if useHorizontalLayout {
                HStack(spacing: 10) {
                    first
                        .frame(minWidth: 0, maxWidth: .infinity)
                    second
                        .frame(minWidth: 0, maxWidth: .infinity)
                }
                .frame(maxWidth: 720)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    first
                    second
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width.rounded()
        } action: { width in
            if containerWidth != width {
                containerWidth = width
            }
        }
    }
}

private struct RemAuthButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(configuration.isPressed ? RemColor.surfaceInset : RemColor.bgInset)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(RemColor.borderStrong, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private enum BackupExportError: LocalizedError {
    case exportFailed

    var errorDescription: String? {
        "Unable to export backup."
    }
}

private struct BackupExportTransferable: Transferable {
    let appState: AppState

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            guard let url = await item.appState.exportBackupFile() else {
                throw BackupExportError.exportFailed
            }
            return SentTransferredFile(url)
        }
    }
}
