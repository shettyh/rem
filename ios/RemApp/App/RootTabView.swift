import SwiftUI

/// Adaptive root navigation shell:
/// - `.regular` (iPad & unfolded 7.6" iPhone Duo): native persistent `NavigationSplitView`
///   with `.balanced` tiling, a desktop-parity sidebar (brand mark + wordmark, top Search button,
///   Today & Stats, non-collapsible DECKS tree with inline `+`, pinned Settings / Sync / Theme
///   footer), and a top-anchored `GlobalSearchSheet` modal.
/// - `.compact` (iPhone, folded 5.4" iPhone Duo, iPad Slide Over): native bottom `TabView`
///   with `Today`, `Decks`, `Stats`, `Settings`, and `Tab(role: .search)` on iOS 18+.
struct RootTabView: View {
    @Bindable var appState: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                RegularSplitRootView(appState: appState)
            } else {
                CompactTabRootView(appState: appState)
            }
        }
        .tint(RemColor.accent)
    }
}

// MARK: - Regular Width (iPad & Unfolded iPhone Duo)

private struct RegularSplitRootView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var handledSearchFocusToken: Int = 0

    private var totalDueCount: Int {
        Int(appState.todaySummary?.totalDue ?? 0)
    }

    private var deckSummariesForSidebar: [DeckSummaryDto] {
        if let summaries = appState.todaySummary?.decks, !summaries.isEmpty {
            return summaries
        }
        return appState.decks.map { deck in
            DeckSummaryDto(
                id: deck.id,
                name: deck.name,
                color: deck.color,
                totalCards: 0,
                dueCount: 0,
                newDueCount: 0,
                masteredRatio: 0,
                desiredRetention: deck.desiredRetention
            )
        }
    }

    private var resolvedSidebarSelection: RemSidebarItem {
        switch appState.sidebarSelection ?? .today {
        case .allDecks:
            return .today
        case .deck(let deckId) where !deckExists(deckId):
            return .today
        case let other:
            return other
        }
    }

    private var sidebarSelectionBinding: Binding<RemSidebarItem?> {
        Binding(
            get: {
                let resolved = resolvedSidebarSelection
                return resolved == .settings ? nil : resolved
            },
            set: { newValue in
                guard let newValue else { return }
                if appState.isGlobalSearchPresented {
                    dismissGlobalSearch()
                }
                appState.sidebarSelection = newValue
            }
        )
    }

    private var isCloudSignedIn: Bool {
        appState.syncStatus?.mode == .cloud && appState.syncStatus?.signedIn == true
    }

    private var isSyncPausedOrPastDue: Bool {
        isCloudSignedIn && (appState.isSyncPaused || appState.effectiveEntitlementState == .pastDue)
    }

    private var settingsNeedsAttention: Bool {
        isCloudSignedIn && (appState.needsReauth || isSyncPausedOrPastDue || appState.lastSyncError != nil)
    }

    private var syncStatusDotColor: Color {
        if appState.needsReauth || appState.lastSyncError != nil {
            return RemColor.again
        }
        if isSyncPausedOrPastDue || (appState.syncStatus?.pendingOutboxCount ?? 0) > 0 {
            return RemColor.hard
        }
        return RemColor.good
    }

    private var syncButtonAccessibilityLabel: String {
        if appState.isSyncing { return "Syncing cloud collection" }
        if appState.needsReauth { return "Session expired — open Settings to sign in again" }
        if isSyncPausedOrPastDue { return "Cloud sync paused — open Settings" }
        if appState.lastSyncError != nil { return "Cloud sync error — open Settings" }
        let pending = appState.syncStatus?.pendingOutboxCount ?? 0
        if pending > 0 {
            return "Sync now (\(pending) pending)"
        }
        return "Cloud synced — sync now"
    }

    private var themeToggleIconName: String {
        switch appState.appearance {
        case .light:
            return "moon"
        case .dark:
            return "sun.max"
        case .system:
            return colorScheme == .dark ? "sun.max" : "moon"
        }
    }

    var body: some View {
        let roots = DeckTreeBuilder.build(from: deckSummariesForSidebar)
        let showTreeGutter = roots.contains { !$0.children.isEmpty }
        let flattenedNodes = DeckTreeBuilder.flatten(
            roots,
            collapsed: appState.collapsedDeckPaths
        )

        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: sidebarSelectionBinding) {
                Section {
                    Button {
                        openGlobalSearch()
                    } label: {
                        HStack(spacing: 8) {
                            Label("Search", systemImage: "magnifyingglass")
                                .foregroundStyle(RemColor.text)
                            Spacer()
                            Text("⌘K")
                                .font(.caption2.weight(.medium).monospaced())
                                .foregroundStyle(RemColor.faint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RemColor.bgInset)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier("sidebar.searchButton")

                    Label("Today", systemImage: "calendar")
                        .badge(totalDueCount)
                        .tag(RemSidebarItem.today)
                        .accessibilityIdentifier("sidebar.today")

                    Label("Stats", systemImage: "chart.bar")
                        .tag(RemSidebarItem.stats)
                        .accessibilityIdentifier("sidebar.stats")
                }

                Section {
                    if flattenedNodes.isEmpty {
                        Text("No decks yet")
                            .font(.footnote)
                            .foregroundStyle(RemColor.faint)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(flattenedNodes) { node in
                            sidebarDeckNodeRow(node: node, showTreeGutter: showTreeGutter)
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("DECKS")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(RemColor.muted)
                        Spacer()
                        Menu {
                            Button {
                                appState.showNewDeckSheet = true
                            } label: {
                                Label("New deck", systemImage: "folder.badge.plus")
                            }

                            Divider()

                            Button {
                                appState.requestDeckImport(.apkg, afterDelayMs: 150)
                            } label: {
                                Label("Import Anki (.apkg)", systemImage: "tray.and.arrow.down")
                            }
                            .disabled(!appState.canRequestDeckImport)

                            Button {
                                appState.requestDeckImport(.backup, afterDelayMs: 150)
                            } label: {
                                Label("Import backup (.json)", systemImage: "square.and.arrow.down")
                            }
                            .disabled(!appState.canRequestDeckImport)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(RemColor.muted)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        } primaryAction: {
                            appState.showNewDeckSheet = true
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel("New deck")
                        .accessibilityIdentifier("sidebar.newDeckButton")
                    }
                    .textCase(nil)
                }
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("sidebar.list")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                sidebarFooter
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                sidebarBrandToolbarItem
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 290)
        } detail: {
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $appState.isGlobalSearchPresented) {
            GlobalSearchSheet(
                appState: appState,
                onSelectDeck: { deckId in
                    appState.selectSidebarDeck(deckId)
                },
                onDismiss: {
                    dismissGlobalSearch()
                }
            )
            .modifier(GlobalSearchSheetSizingModifier())
        }
        .onAppear {
            appState.syncForRegularWidth()
            consumePendingSearchFocusIfNeeded()
        }
        .onChange(of: appState.searchFocusRequestToken) { _, _ in
            consumePendingSearchFocusIfNeeded()
        }
        .onChange(of: appState.isGlobalSearchPresented) { wasPresented, isPresented in
            if wasPresented && !isPresented {
                appState.restoreTabAfterSearchDismissal()
            }
        }
    }

    @ToolbarContentBuilder
    private var sidebarBrandToolbarItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarLeading) {
                sidebarBrandMark
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) {
                sidebarBrandMark
            }
        }
    }

    private var sidebarBrandMark: some View {
        HStack(spacing: 8) {
            RemLogoBadge(size: 24)
            Text("rem")
                .font(.system(size: 19, weight: .bold))
                .tracking(-0.5)
                .foregroundStyle(RemColor.text)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("rem")
        .accessibilityIdentifier("sidebar.brand")
    }

    private var sidebarFooter: some View {
        let isSettingsSelected = resolvedSidebarSelection == .settings

        return VStack(spacing: 0) {
            Divider().overlay(RemColor.border)

            HStack(spacing: 8) {
                Button {
                    if appState.isGlobalSearchPresented {
                        dismissGlobalSearch()
                    }
                    appState.sidebarSelection = .settings
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isSettingsSelected ? RemColor.text : RemColor.muted)

                        Text("Settings")
                            .font(.subheadline.weight(isSettingsSelected ? .semibold : .medium))
                            .foregroundStyle(isSettingsSelected ? RemColor.text : RemColor.muted)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if settingsNeedsAttention {
                            Circle()
                                .fill(appState.needsReauth || appState.lastSyncError != nil ? RemColor.again : RemColor.hard)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: RemRadius.md, style: .continuous)
                            .fill(isSettingsSelected ? RemColor.surfaceInset : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: RemRadius.md, style: .continuous))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityIdentifier("sidebar.settings")

                if isCloudSignedIn {
                    Button {
                        if settingsNeedsAttention {
                            appState.sidebarSelection = .settings
                        } else {
                            Task { await appState.syncNow(silent: false) }
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            if appState.isSyncing {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(RemColor.muted)
                            }

                            if !appState.isSyncing {
                                Circle()
                                    .fill(syncStatusDotColor)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 4, y: -3)
                            }
                        }
                        .frame(width: 32, height: 32)
                        .contentShape(RoundedRectangle(cornerRadius: RemRadius.sm, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(appState.isSyncing)
                    .accessibilityLabel(syncButtonAccessibilityLabel)
                    .accessibilityIdentifier("sidebar.syncButton")
                }

                Button {
                    switch appState.appearance {
                    case .system:
                        appState.appearance = colorScheme == .dark ? .light : .dark
                    case .light:
                        appState.appearance = .dark
                    case .dark:
                        appState.appearance = .light
                    }
                } label: {
                    Image(systemName: themeToggleIconName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(RemColor.muted)
                        .frame(width: 32, height: 32)
                        .contentShape(RoundedRectangle(cornerRadius: RemRadius.sm, style: .continuous))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .contextMenu {
                    ForEach(AppAppearance.allCases) { option in
                        Button {
                            appState.appearance = option
                        } label: {
                            if appState.appearance == option {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                }
                .accessibilityLabel("Appearance: \(appState.appearance.label)")
                .accessibilityIdentifier("sidebar.themeButton")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    @ViewBuilder
    private var detailContent: some View {
        let selection = resolvedSidebarSelection
        // Every branch renders an unbound `NavigationStack` (uniform `NavigationPath`),
        // and `.id(selection)` guarantees clean teardown between destinations so SwiftUI's
        // `NavigationColumnState` never throws `AnyNavigationPath.Error.comparisonTypeMismatch`.
        Group {
            switch selection {
            case .today, .allDecks:
                TodayView(appState: appState) { deckId in
                    appState.selectSidebarDeck(deckId)
                }
            case .stats:
                StatsView(appState: appState)
            case .settings:
                SettingsView(appState: appState)
            case .deck(let deckId):
                NavigationStack {
                    DeckDetailView(appState: appState, deckId: deckId) { targetId in
                        appState.selectSidebarDeck(targetId)
                    }
                    .id(deckId)
                }
            }
        }
        .id(selection)
        .environment(
            \.remDetailSearchAction,
            columnVisibility == .detailOnly ? { openGlobalSearch() } : nil
        )
    }

    @ViewBuilder
    private func sidebarDeckNodeRow(node: DeckTreeNode, showTreeGutter: Bool) -> some View {
        let isCollapsed = appState.collapsedDeckPaths.contains(node.path)
        let hasChildren = !node.children.isEmpty
        let indent = CGFloat(min(node.depth, 3)) * 12

        if let deck = node.deck {
            HStack(spacing: 6) {
                if showTreeGutter {
                    if hasChildren {
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                appState.toggleDeckCollapse(node.path)
                            }
                        } label: {
                            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(RemColor.faint)
                                .frame(width: 18, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel(isCollapsed ? "Expand \(node.label)" : "Collapse \(node.label)")
                    } else {
                        Color.clear
                            .frame(width: 18, height: 1)
                    }
                }

                if hasChildren {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(hexString: deck.color))
                        .frame(width: 16, alignment: .center)
                } else {
                    Circle()
                        .fill(Color(hexString: deck.color))
                        .frame(width: 8, height: 8)
                        .frame(width: 16, alignment: .center)
                }

                Text(node.label)
                    .lineLimit(1)
            }
            .padding(.leading, indent)
            .badge(Int(node.dueCount))
            .tag(RemSidebarItem.deck(deck.id))
            .accessibilityIdentifier("sidebar.deck.\(node.label)")
            .contextMenu {
                if node.dueCount > 0 {
                    Button {
                        appState.startStudy(deckId: deck.id)
                    } label: {
                        Label("Study due cards (\(node.dueCount))", systemImage: "play.fill")
                    }
                }
                Button {
                    appState.openQuickCapture(deckId: deck.id)
                } label: {
                    Label("New card", systemImage: "square.and.pencil")
                }
                Button {
                    appState.openEditDeck(deckId: deck.id)
                } label: {
                    Label("Edit deck", systemImage: "slider.horizontal.3")
                }
            }
        } else {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    appState.toggleDeckCollapse(node.path)
                }
            } label: {
                HStack(spacing: 6) {
                    if showTreeGutter {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(RemColor.faint)
                            .frame(width: 18, height: 24)
                    }
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(RemColor.muted)
                        .frame(width: 16, alignment: .center)
                    Text(node.label)
                        .foregroundStyle(RemColor.muted)
                        .lineLimit(1)
                }
                .padding(.leading, indent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .badge(Int(node.dueCount))
        }
    }

    private func deckExists(_ deckId: String) -> Bool {
        appState.deckExists(deckId)
    }

    private func consumePendingSearchFocusIfNeeded() {
        guard appState.searchFocusRequestToken != handledSearchFocusToken else { return }
        handledSearchFocusToken = appState.searchFocusRequestToken
        openGlobalSearch()
    }

    private func openGlobalSearch() {
        appState.isGlobalSearchPresented = true
    }

    private func dismissGlobalSearch() {
        appState.isGlobalSearchPresented = false
        appState.globalSearchText = ""
        appState.restoreTabAfterSearchDismissal()
    }
}

private struct GlobalSearchSheetSizingModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

// MARK: - Compact Width (iPhone, Folded iPhone Duo, Slide Over)

private struct CompactTabRootView: View {
    @Bindable var appState: AppState

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                TabView(selection: $appState.selectedTab) {
                    Tab("Today", systemImage: "calendar", value: RemTab.today) {
                        TodayView(appState: appState)
                    }

                    Tab("Decks", systemImage: "rectangle.stack", value: RemTab.decks) {
                        DecksView(appState: appState)
                    }

                    Tab("Stats", systemImage: "chart.bar", value: RemTab.stats) {
                        StatsView(appState: appState)
                    }

                    Tab("Settings", systemImage: "gearshape", value: RemTab.settings) {
                        SettingsView(appState: appState)
                    }

                    Tab(value: RemTab.search, role: .search) {
                        SearchView(appState: appState)
                    }
                }
            } else {
                TabView(selection: $appState.selectedTab) {
                    TodayView(appState: appState)
                        .tabItem {
                            Label("Today", systemImage: "calendar")
                        }
                        .tag(RemTab.today)

                    DecksView(appState: appState)
                        .tabItem {
                            Label("Decks", systemImage: "rectangle.stack")
                        }
                        .tag(RemTab.decks)

                    StatsView(appState: appState)
                        .tabItem {
                            Label("Stats", systemImage: "chart.bar")
                        }
                        .tag(RemTab.stats)

                    SettingsView(appState: appState)
                        .tabItem {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .tag(RemTab.settings)

                    SearchView(appState: appState)
                        .tabItem {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .tag(RemTab.search)
                }
            }
        }
        .onAppear {
            appState.syncForCompactWidth()
        }
    }
}
