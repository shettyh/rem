import SQLite3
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
                        .task { await bootstrap() }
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
                Button("Quick Search") {
                    appState?.triggerKeyboardSearch()
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true)

                Button("Find in Collection") {
                    appState?.triggerKeyboardSearch()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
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
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appState?.openSettings()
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
    private func bootstrap() async {
        guard appState == nil else { return }
        let launchArgs = ProcessInfo.processInfo.arguments
        let isUITesting = launchArgs.contains("--uitesting")
        let shouldSeedFixture = launchArgs.contains("--seed-fixture")
        let isEmptyDB = launchArgs.contains("--empty-db")

        do {
            if isUITesting {
                let (dbPath, store) = try await Task.detached(priority: .userInitiated) { () throws -> (String, RemStore) in
                    let tempDir = FileManager.default.temporaryDirectory
                        .appendingPathComponent("rem-uitest-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    let dbPath = tempDir.appendingPathComponent("collection.sqlite3").path
                    let store = try RemStore(dbPath: dbPath, credentialStore: InMemoryCredentialStore())
                    return (dbPath, store)
                }.value
                if shouldSeedFixture {
                    try await Self.seedUITestFixture(store: store, dbPath: dbPath)
                }
                let state = AppState(store: store)
                state.collapsedDeckPaths = []
                if shouldSeedFixture || isEmptyDB {
                    state.hasDismissedOnboarding = true
                }
                await state.refreshAll()
                if let launchURL = pendingLaunchURL {
                    pendingLaunchURL = nil
                    _ = state.handleDeepLink(launchURL)
                }
                self.appState = state
                return
            }

            Task.detached(priority: .utility) {
                AppState.sweepStaleImportTempFiles()
            }

            let store = try await RemStore.openDefault()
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
                        if !state.isSyncPaused && !state.needsReauth {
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

    private static func seedUITestFixture(store: RemStore, dbPath: String) async throws {
        let rustDeck = try await store.createDeck(name: "Systems::Rust", color: "#5E6AD2")
        let cardiologyDeck = try await store.createDeck(name: "Medicine::Cardiology", color: "#D97757")

        _ = try await store.createCard(
            deckId: rustDeck.id,
            front: "What does Pin<P> guarantee in Rust?",
            back: "The pointee cannot be moved out of its memory location unless it implements Unpin.",
            tags: ["rust", "async"]
        )
        _ = try await store.createCard(
            deckId: rustDeck.id,
            front: "How does Send differ from Sync in Rust?",
            back: "Send allows ownership transfer across threads; Sync allows shared references across threads.",
            tags: ["rust", "concurrency"]
        )
        _ = try await store.createCard(
            deckId: rustDeck.id,
            front: "When does Rust require explicit lifetime parameters?",
            back: "When the compiler cannot infer how output references relate to input references via elision rules.",
            tags: ["rust", "lifetimes"]
        )

        _ = try await store.createCard(
            deckId: cardiologyDeck.id,
            front: "What is the primary pacemaker of the human heart?",
            back: "The sinoatrial (SA) node in the right atrium.",
            tags: ["cardiology", "anatomy"]
        )
        _ = try await store.createCard(
            deckId: cardiologyDeck.id,
            front: "What does the Frank-Starling law state?",
            back: "Stroke volume increases with preload as myocardial fibers stretch.",
            tags: ["cardiology", "physiology"]
        )
        _ = try await store.createCard(
            deckId: cardiologyDeck.id,
            front: "Which ECG wave represents ventricular depolarization?",
            back: "The QRS complex.",
            tags: ["cardiology", "ecg"]
        )
        _ = try await store.createCard(
            deckId: cardiologyDeck.id,
            front: "What is the normal PR interval duration on an ECG?",
            back: "120 to 200 milliseconds.",
            tags: ["cardiology", "ecg"]
        )

        // Pre-seed today's `daily_stats` rows with random UUID primary keys (not `deck_id:day`)
        // to exercise live review grading and undo against legacy/synced UUID-keyed rows.
        let deckIds = [rustDeck.id, cardiologyDeck.id]
        try await Task.detached(priority: .userInitiated) {
            try Self.insertLegacyUUIDDailyStats(dbPath: dbPath, deckIds: deckIds)
        }.value
    }

    private nonisolated static func insertLegacyUUIDDailyStats(dbPath: String, deckIds: [String]) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
            if let db { sqlite3_close(db) }
            throw NSError(domain: "RemUITestSeed", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close(db) }

        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.timeZone = TimeZone.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let todayKey = formatter.string(from: Date())

        let sql = """
            INSERT INTO daily_stats (id, deck_id, day, new_introduced, reviews_done)
            VALUES (?1, ?2, ?3, 1, 2);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NSError(domain: "RemUITestSeed", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for deckId in deckIds {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            let uuidKey = UUID().uuidString.lowercased()
            sqlite3_bind_text(stmt, 1, uuidKey, -1, transient)
            sqlite3_bind_text(stmt, 2, deckId, -1, transient)
            sqlite3_bind_text(stmt, 3, todayKey, -1, transient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw NSError(domain: "RemUITestSeed", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
            }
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
            enabled: appState.studyLaunch == nil && appState.captureRequest == nil && !appState.showSettingsSheet,
            bottomPadding: (!appState.shouldShowFirstRun && horizontalSizeClass == .compact) ? 80 : 16
        )
        .onAppear {
            appState.isRootContainerMounted = true
            appState.setSceneActive(scenePhase == .active)
        }
        .onDisappear {
            appState.isRootContainerMounted = false
            appState.setSceneActive(false)
        }
        .onChange(of: scenePhase) { oldPhase, phase in
            appState.setSceneActive(phase == .active)
            let isUITesting = ProcessInfo.processInfo.arguments.contains("--uitesting")
            if phase == .active {
                guard !isUITesting else { return }
                // Avoid duplicating the initial launch refresh that `bootstrap()` already kicked off.
                guard !(oldPhase == .inactive && appState.isLoading) else { return }
                Task {
                    await appState.ingestPendingShareCaptures(refreshIfChanged: false)
                    await appState.refreshAll()
                    if appState.needsReauth {
                        // Wait for user to reconnect instead of repeating failed token refreshes.
                    } else if appState.isSyncPaused {
                        await appState.refreshAccount(triggerSyncIfUnlocked: true)
                    } else {
                        await appState.syncNow(silent: true)
                    }
                }
            } else if phase == .background {
                guard !isUITesting else { return }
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
            .preferredColorScheme(appState.appearance.colorScheme)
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
            .preferredColorScheme(appState.appearance.colorScheme)
        }
        .sheet(isPresented: $appState.showNewDeckSheet, onDismiss: {
            appState.handleRootModalDismissed()
        }) {
            NewDeckSheet(appState: appState)
                .preferredColorScheme(appState.appearance.colorScheme)
        }
        .sheet(item: $appState.editingDeckRequest, onDismiss: {
            appState.handleRootModalDismissed()
        }) { request in
            DeckOptionsSheet(
                appState: appState,
                deckId: request.deckId,
                onDeleted: request.onDeleted
            )
            .preferredColorScheme(appState.appearance.colorScheme)
        }
        .deckImportPresenter(appState: appState)
    }
}
