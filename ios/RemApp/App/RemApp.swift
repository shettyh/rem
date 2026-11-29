import SwiftUI

@main
struct RemApp: App {
    @State private var appState: AppState?
    @State private var bootError: String?
    @State private var pendingIncomingFileURL: URL?
    @State private var pendingLaunchURL: URL?

    var body: some Scene {
        WindowGroup {
            Group {
                if let appState {
                    RootContainerView(appState: appState)
                        .preferredColorScheme(appState.appearance.colorScheme)
                } else if let bootError {
                    VStack(spacing: 12) {
                        RemLogoBadge(size: 44)
                        Text("Could not open local collection")
                            .font(.headline)
                            .foregroundStyle(RemColor.text)
                        Text(bootError)
                            .font(.footnote)
                            .foregroundStyle(RemColor.muted)
                            .multilineTextAlignment(.center)
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RemColor.bg)
                } else {
                    RemColor.bg
                        .ignoresSafeArea()
                        .task { bootstrap() }
                }
            }
            .onOpenURL { url in
                handleOpenURL(url)
            }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Card") {
                    appState?.triggerKeyboardQuickCapture()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)

                Button("New Deck") {
                    appState?.triggerKeyboardNewDeck()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(appState?.canTriggerGlobalShortcuts != true)
            }
            CommandGroup(after: .textEditing) {
                Button("Find") {
                    appState?.triggerKeyboardSearch()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)

                Button("Quick Search") {
                    appState?.triggerKeyboardSearch()
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)
            }
            CommandGroup(after: .sidebar) {
                Button("Today") {
                    appState?.triggerKeyboardSelectTab(.today)
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)

                Button("Decks") {
                    appState?.triggerKeyboardSelectTab(.decks)
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)

                Button("Stats") {
                    appState?.triggerKeyboardSelectTab(.stats)
                }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)

                Button("Settings") {
                    appState?.triggerKeyboardSelectTab(.settings)
                }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appState?.triggerKeyboardSelectTab(.settings)
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)
            }
        }
    }

    @MainActor
    private func handleOpenURL(_ url: URL) {
        if let appState {
            if appState.handleDeepLink(url) {
                return
            }
            guard AppState.isSupportedApkgFileURL(url) else { return }
            Task {
                _ = await appState.handleIncomingFileURL(url)
            }
        } else {
            if RemDeepLink.parse(url) != nil {
                pendingLaunchURL = url
            } else if AppState.isSupportedApkgFileURL(url) {
                pendingIncomingFileURL = url
            }
        }
    }

    @MainActor
    private func bootstrap() {
        guard appState == nil else { return }
        Task.detached(priority: .utility) {
            AppState.sweepStaleImportTempFiles()
        }
        do {
            let dbPath = try RemStore.defaultDatabasePath()
            let store = try RemStore(dbPath: dbPath)
            let state = AppState(store: store)
            if let launchURL = pendingLaunchURL {
                pendingLaunchURL = nil
                _ = state.handleDeepLink(launchURL)
            }
            let queuedURL = pendingIncomingFileURL
            pendingIncomingFileURL = nil
            if queuedURL != nil {
                state.hasDismissedOnboarding = true
                state.selectedTab = .decks
            }
            self.appState = state
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                state.startStoreKitListener()
                Task {
                    await state.ingestPendingShareCaptures(refreshIfChanged: false)
                    await state.refreshAll()
                    if let queuedURL {
                        _ = await state.handleIncomingFileURL(queuedURL)
                    }
                    if state.syncStatus?.signedIn == true {
                        await state.refreshAccount(triggerSyncIfUnlocked: false)
                        if !state.isSyncPaused {
                            await state.syncNow(silent: true)
                        }
                    }
                }
            } else if let queuedURL {
                Task {
                    _ = await state.handleIncomingFileURL(queuedURL)
                }
            }
        } catch {
            self.bootError = error.localizedDescription
        }
    }
}

struct RootContainerView: View {
    @Bindable var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            if appState.shouldShowFirstRun {
                FirstRunView(appState: appState)
            } else {
                RootTabView(appState: appState)
            }
        }
        .remToastOverlay(
            appState: appState,
            enabled: appState.studyLaunch == nil && appState.captureRequest == nil,
            bottomPadding: (!appState.shouldShowFirstRun && horizontalSizeClass == .compact) ? 64 : 16
        )
        .onAppear {
            appState.isRootContainerMounted = true
            appState.setSceneActive(scenePhase == .active)
        }
        .onDisappear {
            appState.isRootContainerMounted = false
            appState.setSceneActive(false)
        }
        .onChange(of: scenePhase) { _, phase in
            appState.setSceneActive(phase == .active)
            if phase == .active {
                Task {
                    await appState.ingestPendingShareCaptures(refreshIfChanged: false)
                    await appState.refreshAll()
                    if appState.isSyncPaused {
                        await appState.refreshAccount(triggerSyncIfUnlocked: true)
                    } else {
                        await appState.syncNow(silent: true)
                    }
                }
            } else if phase == .background {
                Task {
                    await appState.refreshWidgetSnapshotInBackground()
                }
            }
        }
        .fullScreenCover(item: $appState.studyLaunch, onDismiss: {
            appState.handleRootModalDismissed()
            Task {
                await appState.refreshAll()
                await appState.syncNow(silent: true)
            }
        }) { request in
            ReviewScreen(
                appState: appState,
                deckId: request.deckId,
                customStudy: request.customStudy
            )
        }
        .sheet(item: $appState.captureRequest, onDismiss: {
            appState.handleRootModalDismissed()
        }) { request in
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: request.deckId,
                editingCard: request.editingCard,
                onSaved: request.onSaved
            )
        }
        .sheet(isPresented: $appState.showNewDeckSheet, onDismiss: {
            appState.handleRootModalDismissed()
        }) {
            NewDeckSheet(appState: appState)
        }
        .sheet(item: $appState.editingDeckRequest, onDismiss: {
            appState.handleRootModalDismissed()
        }) { request in
            DeckOptionsSheet(
                appState: appState,
                deckId: request.deckId,
                onDeleted: request.onDeleted
            )
        }
        .deckImportPresenter(appState: appState)
    }
}
