import SQLite3
import SwiftUI

@main
struct RemApp: App {
    private static let isUITestingLaunch = ProcessInfo.processInfo.arguments.contains("--uitesting")

    @State private var appState: AppState?
    @State private var bootError: String?
    @State private var pendingIncomingFileURL: URL?
    @State private var pendingLaunchURL: URL?

    init() {
        if Self.isUITestingLaunch {
            UIView.setAnimationsEnabled(false)
        }
    }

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
            .transaction { transaction in
                if Self.isUITestingLaunch {
                    transaction.disablesAnimations = true
                }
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
            CommandGroup(after: .importExport) {
                Button("Sync Now") {
                    guard let appState else { return }
                    Task { await appState.syncNow(silent: false) }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appState?.canTriggerGlobalShortcuts != true || appState?.isSyncing == true)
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

                Button("Search") {
                    appState?.triggerKeyboardSelectTab(.search)
                }
                .keyboardShortcut("4", modifiers: .command)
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
        let shouldSeedLargeFixture = launchArgs.contains("--seed-large-fixture")
        let isEmptyDB = launchArgs.contains("--empty-db")

        do {
            if isUITesting {
                UIView.setAnimationsEnabled(false)
                let (dbPath, store) = try await Task.detached(priority: .userInitiated) { () throws -> (String, RemStore) in
                    let tempDir = FileManager.default.temporaryDirectory
                        .appendingPathComponent("rem-uitest-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    let dbPath = tempDir.appendingPathComponent("collection.sqlite3").path
                    let store = try RemStore(dbPath: dbPath, credentialStore: InMemoryCredentialStore())
                    return (dbPath, store)
                }.value
                if shouldSeedLargeFixture {
                    try await Self.seedLargeUITestFixture(store: store)
                } else if shouldSeedFixture {
                    try await Self.seedUITestFixture(store: store, dbPath: dbPath)
                }
                // Reset persisted appearance and typography preferences so UI tests run deterministically.
                let defaults = UserDefaults.standard
                defaults.removeObject(forKey: "rem.ios.appearance")
                defaults.removeObject(forKey: "rem.ios.cardTextSize")
                defaults.removeObject(forKey: "rem.ios.hapticsEnabled")
                defaults.removeObject(forKey: "rem.ios.reminderEnabled")
                let state = AppState(store: store)
                state.collapsedDeckPaths = []
                if shouldSeedFixture || shouldSeedLargeFixture || isEmptyDB {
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
            if !AppState.isRunningUnderTests {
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
            self.bootError = error.remDisplayMessage
        }
    }

    private static func seedUITestFixture(store: RemStore, dbPath: String) async throws {
        let rustDeck = try await store.createDeck(name: "Systems::Rust", icon: "🦀")
        let cardiologyDeck = try await store.createDeck(name: "Medicine::Cardiology", icon: nil)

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

    /// Seeds a realistic large collection (~188 nested 4-level decks with duplicate leaf names
    /// across parents and 1,420 due cards) in a single Rust/SQLite transaction via `importBackupJson`.
    internal static func seedLargeUITestFixture(
        store: RemStore,
        nowMs: Int64 = RemStore.nowMs()
    ) async throws {
        let backupJson = try await Task.detached(priority: .userInitiated) {
            try Self.makeLargeFixtureBackupJSON(nowMs: nowMs)
        }.value
        _ = try await store.importBackupJson(json: backupJson, nowMs: nowMs)
    }

    private nonisolated static func makeLargeFixtureBackupJSON(nowMs: Int64) throws -> String {
        let baseCreated = nowMs - 86_400_000
        let dueTs = nowMs - 60_000
        let defaultScheduling: [String: Any] = [
            "kind": "fsrs",
            "due": dueTs,
            "stability": 0,
            "difficulty": 0,
            "reps": 0,
            "lapses": 0,
            "state": 0,
            "step": 0,
        ]

        struct HierarchySpec {
            let root: String
            let color: String
            let level1: [String]
            let level2: [String]
            let level3: [String]
        }

        // 4 hierarchies -> 142 leaf decks + 46 auto-created ancestor decks = 188 real decks total.
        // 10 due cards per leaf deck = 1,420 due cards total (>1,000 for 4-digit due counts & "99+" badge).
        let specs: [HierarchySpec] = [
            HierarchySpec(
                root: "Anatomy",
                color: RemColor.deckPalette[2],
                level1: ["Greys", "Netter"],
                level2: ["back", "thorax", "abdomen", "pelvis", "upper-limb", "lower-limb"],
                level3: ["muscles", "nerves", "vessels", "bones", "joints", "clinical"]
            ),
            HierarchySpec(
                root: "Physiology",
                color: RemColor.deckPalette[0],
                level1: ["Costanzo", "Guyton"],
                level2: ["cardiac", "pulmonary", "renal", "neuro"],
                level3: ["mechanisms", "equations", "receptors", "clinical"]
            ),
            HierarchySpec(
                root: "Pharmacology",
                color: "#1E9B5E",
                level1: ["Sketchy", "Katzung"],
                level2: ["autonomic", "antimicrobials", "cardiovascular", "cns"],
                level3: ["mechanisms", "adverse-effects", "interactions", "clinical"]
            ),
            HierarchySpec(
                root: "Systems",
                color: RemColor.deckPalette[4],
                level1: ["Rust", "Distributed"],
                level2: ["memory", "concurrency", "networking"],
                level3: ["fundamentals"]
            ),
        ]

        var decksPayload: [[String: Any]] = []
        decksPayload.reserveCapacity(142)
        var cardOffset: Int64 = 0

        for spec in specs {
            for l1 in spec.level1 {
                for l2 in spec.level2 {
                    for l3 in spec.level3 {
                        let deckName = "\(spec.root)::\(l1)::\(l2)::\(l3)"
                        var cards: [[String: Any]] = []
                        cards.reserveCapacity(10)

                        for idx in 0..<10 {
                            cardOffset += 1
                            let front: String
                            let back: String
                            let tags: [String]

                            if deckName == "Anatomy::Greys::back::muscles" && idx == 0 {
                                front = "What nerve innervates the trapezius muscle?"
                                back = "The spinal accessory nerve (CN XI) provides motor innervation to the trapezius."
                                tags = ["anatomy", "back", "muscles"]
                            } else if deckName == "Anatomy::Greys::back::muscles" && idx == 1 {
                                front = "What is the primary action of the latissimus dorsi?"
                                back = "Extension, adduction, and medial rotation of the humerus at the shoulder joint."
                                tags = ["anatomy", "back", "muscles"]
                            } else if deckName == "Anatomy::Netter::back::muscles" && idx == 0 {
                                front = "Which nerve innervates the rhomboid major and minor?"
                                back = "The dorsal scapular nerve (C5) innervates both rhomboids and levator scapulae."
                                tags = ["anatomy", "netter", "muscles"]
                            } else if deckName == "Systems::Rust::memory::fundamentals" && idx == 0 {
                                front = "What does Pin<P> guarantee in Rust?"
                                back = "The pointee cannot be moved out of its memory location unless it implements Unpin."
                                tags = ["rust", "memory"]
                            } else {
                                front = "[\(l1) \(l2) \(l3)] Concept #\(idx + 1) in \(deckName)"
                                back = "High-yield summary for \(l1) \(l2) \(l3) item #\(idx + 1)."
                                tags = [spec.root.lowercased(), l2, l3]
                            }

                            cards.append([
                                "front": front,
                                "back": back,
                                "createdAt": baseCreated + cardOffset,
                                "updatedAt": baseCreated + cardOffset,
                                "tags": tags,
                                "suspended": false,
                                "scheduling": defaultScheduling,
                            ])
                        }

                        decksPayload.append([
                            "name": deckName,
                            "createdAt": baseCreated + cardOffset,
                            "color": spec.color,
                            "settings": [
                                "newPerDay": 20,
                                "maxReviews": 200,
                            ],
                            "cards": cards,
                        ])
                    }
                }
            }
        }

        let envelope: [String: Any] = [
            "format": "rem-backup",
            "version": 1,
            "exportedAt": nowMs,
            "decks": decksPayload,
        ]
        let data = try JSONSerialization.data(withJSONObject: envelope, options: [])
        guard let json = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "RemUITestSeed", code: 10, userInfo: [NSLocalizedDescriptionKey: "Failed to encode large fixture JSON"])
        }
        return json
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
            enabled: appState.studyLaunch == nil
                && appState.captureRequest == nil
                && !appState.showSettingsSheet
                && !appState.showNewDeckSheet
                && appState.editingDeckRequest == nil,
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
