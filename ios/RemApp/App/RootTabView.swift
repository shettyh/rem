import SwiftUI

/// Adaptive root navigation shell:
/// - `.regular` (iPad & unfolded 7.6" iPhone Duo): native persistent `NavigationSplitView`
///   with `.balanced` tiling, a live collapsible Decks tree in the sidebar (Master–Detail),
///   and global `.searchable` attached directly to the split view.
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
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var isDecksSectionExpanded: Bool = true
    @State private var splitSearchSubmitToken: Int = 0
    @State private var handledSearchFocusToken: Int = 0
    @FocusState private var isSplitSearchFocused: Bool

    private var trimmedGlobalSearch: String {
        appState.globalSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchActive: Bool {
        appState.isGlobalSearchPresented || !trimmedGlobalSearch.isEmpty
    }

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

    private var sidebarSelectionBinding: Binding<RemSidebarItem?> {
        Binding(
            get: { appState.sidebarSelection ?? .today },
            set: { newValue in
                guard let newValue else { return }
                if isSearchActive {
                    dismissGlobalSearch()
                }
                appState.sidebarSelection = newValue
            }
        )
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
                    Label("Today", systemImage: "calendar")
                        .badge(totalDueCount)
                        .tag(RemSidebarItem.today)

                    Label("All Decks", systemImage: "rectangle.stack")
                        .tag(RemSidebarItem.allDecks)

                    Label("Stats", systemImage: "chart.bar")
                        .tag(RemSidebarItem.stats)
                }

                Section(isExpanded: $isDecksSectionExpanded) {
                    ForEach(flattenedNodes) { node in
                        sidebarDeckNodeRow(node: node, showTreeGutter: showTreeGutter)
                    }

                    Button {
                        appState.showNewDeckSheet = true
                    } label: {
                        Label("New Deck", systemImage: "plus")
                            .foregroundStyle(RemColor.accent)
                    }
                    .hoverEffect(.highlight)
                } header: {
                    Text("Decks")
                }

                Section {
                    Label("Settings", systemImage: "gearshape")
                        .tag(RemSidebarItem.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("rem")
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 290)
        } detail: {
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
        .modifier(SplitSearchFieldModifier(
            text: $appState.globalSearchText,
            isPresented: $appState.isGlobalSearchPresented,
            isFocused: $isSplitSearchFocused,
            prompt: "Search decks, cards, tags…",
            onSubmit: {
                splitSearchSubmitToken &+= 1
            }
        ))
        .onAppear {
            syncSidebarFromCurrentTabOnAppear()
            consumePendingSearchFocusIfNeeded()
        }
        .onChange(of: appState.searchFocusRequestToken) { _, _ in
            consumePendingSearchFocusIfNeeded()
        }
        .onChange(of: appState.sidebarSelection) { _, newValue in
            if newValue != nil && isSearchActive {
                dismissGlobalSearch()
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if isSearchActive {
            NavigationStack {
                SearchResultsContent(
                    appState: appState,
                    searchText: $appState.globalSearchText,
                    onSelectDeck: { deckId in
                        appState.selectSidebarDeck(deckId)
                        dismissGlobalSearch()
                    },
                    immediateSearchToken: splitSearchSubmitToken,
                    isActive: true
                )
                .navigationTitle("Search")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismissGlobalSearch()
                        }
                    }
                }
            }
        } else {
            switch appState.sidebarSelection ?? .today {
            case .today:
                TodayView(appState: appState)
            case .allDecks:
                DecksView(appState: appState)
            case .stats:
                StatsView(appState: appState)
            case .settings:
                SettingsView(appState: appState)
            case .deck(let deckId):
                if deckExists(deckId) {
                    NavigationStack {
                        DeckDetailView(appState: appState, deckId: deckId) { targetId in
                            appState.selectSidebarDeck(targetId)
                        }
                        .id(deckId)
                    }
                } else {
                    DecksView(appState: appState)
                }
            }
        }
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
        if appState.isLoading { return true }
        return appState.decks.contains(where: { $0.id == deckId })
            || (appState.todaySummary?.decks.contains(where: { $0.id == deckId }) ?? false)
    }

    private func syncSidebarFromCurrentTabOnAppear() {
        switch appState.selectedTab {
        case .today:
            appState.sidebarSelection = .today
        case .decks:
            if case .deck(let id) = appState.sidebarSelection, deckExists(id) {
                break
            }
            appState.sidebarSelection = .allDecks
        case .stats:
            appState.sidebarSelection = .stats
        case .settings:
            appState.sidebarSelection = .settings
        case .search:
            if !trimmedGlobalSearch.isEmpty {
                appState.isGlobalSearchPresented = true
            }
        }
    }

    private func consumePendingSearchFocusIfNeeded() {
        guard appState.searchFocusRequestToken != handledSearchFocusToken else { return }
        handledSearchFocusToken = appState.searchFocusRequestToken
        activateSplitSearch()
    }

    private func activateSplitSearch() {
        columnVisibility = .all
        appState.isGlobalSearchPresented = true
        isSplitSearchFocused = true
        Task { @MainActor in
            await Task.yield()
            appState.isGlobalSearchPresented = true
            isSplitSearchFocused = true
        }
    }

    private func dismissGlobalSearch() {
        appState.isGlobalSearchPresented = false
        appState.globalSearchText = ""
        isSplitSearchFocused = false
        if appState.selectedTab == .search {
            switch appState.sidebarSelection ?? .today {
            case .today: appState.selectedTab = .today
            case .allDecks, .deck: appState.selectedTab = .decks
            case .stats: appState.selectedTab = .stats
            case .settings: appState.selectedTab = .settings
            }
        }
    }
}

private struct SplitSearchFieldModifier: ViewModifier {
    @Binding var text: String
    @Binding var isPresented: Bool
    var isFocused: FocusState<Bool>.Binding
    let prompt: String
    let onSubmit: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .searchable(
                    text: $text,
                    isPresented: $isPresented,
                    placement: .sidebar,
                    prompt: prompt
                )
                .searchFocused(isFocused)
                .onSubmit(of: .search, onSubmit)
        } else {
            content
                .searchable(
                    text: $text,
                    isPresented: $isPresented,
                    placement: .sidebar,
                    prompt: prompt
                )
                .onSubmit(of: .search, onSubmit)
        }
    }
}

// MARK: - Compact Width (iPhone, Folded iPhone Duo, Slide Over)

private struct CompactTabRootView: View {
    @Bindable var appState: AppState

    var body: some View {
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
            .modifier(SearchTabActivationModifier())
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
}

private struct SearchTabActivationModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabViewSearchActivation(.searchTabSelection)
        } else {
            content
        }
    }
}
