import SwiftUI

/// Unified adaptive root navigation shell using SwiftUI's `.tabViewStyle(.sidebarAdaptable)`:
/// - iPhone / folded iPhone Duo / Slide Over (`.compact`): native floating Liquid Glass bottom
///   tab bar (`Today`, `Decks`, `Stats`) + detached `Search` pill with `.onScrollDown` minimization.
/// - iPad / unfolded iPhone Duo (`.regular`): native floating Liquid Glass top tab bar pill by
///   default, with a leading toggle into the floating Liquid Glass sidebar exposing the live
///   `Decks` tree (`TabSection("Decks")`) and `New Deck` section action.
/// - Settings is presented in a form-sized modal sheet triggered from the trailing toolbar gear
///   button (`RemSettingsToolbarButton`) or `⌘,`.
struct RootTabView: View {
    @Bindable var appState: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                RegularAdaptableTabView(appState: appState)
            } else {
                CompactBarTabView(appState: appState)
            }
        }
        .tint(RemColor.accent)
        .onAppear {
            if horizontalSizeClass == .compact {
                appState.syncForCompactWidth()
            } else if horizontalSizeClass == .regular {
                appState.syncForRegularWidth()
            }
        }
        .onChange(of: horizontalSizeClass) { _, newSizeClass in
            if newSizeClass == .compact {
                appState.syncForCompactWidth()
            } else if newSizeClass == .regular {
                appState.syncForRegularWidth()
            }
        }
        .sheet(isPresented: $appState.showSettingsSheet, onDismiss: {
            appState.handleRootModalDismissed()
        }) {
            SettingsView(appState: appState, showsDoneButton: true)
                .presentationSizing(.form)
                .presentationBackground(RemColor.groupedBg)
                .remToastOverlay(appState: appState, enabled: true, bottomPadding: 16)
                .preferredColorScheme(appState.appearance.colorScheme)
        }
    }
}

// MARK: - Compact Tab Bar Shell (iPhone / Folded iPhone Duo / Slide Over)

private struct CompactBarTabView: View {
    @Bindable var appState: AppState

    private var totalDueCount: Int {
        Int(appState.todaySummary?.totalDue ?? 0)
    }

    private var tabSelectionBinding: Binding<RemTab> {
        Binding(
            get: {
                if case .deck = appState.selectedTab {
                    return .decks
                }
                return appState.selectedTab
            },
            set: { newValue in
                if appState.selectedTab != newValue {
                    appState.selectedTab = newValue
                }
            }
        )
    }

    var body: some View {
        TabView(selection: tabSelectionBinding) {
            Tab("Today", systemImage: "calendar", value: RemTab.today) {
                TodayView(appState: appState)
            }
            .badge(totalDueCount)
            .accessibilityIdentifier("tab.today")

            Tab("Decks", systemImage: "rectangle.stack", value: RemTab.decks) {
                DecksView(appState: appState)
            }
            .accessibilityIdentifier("tab.decks")

            Tab("Stats", systemImage: "chart.bar", value: RemTab.stats) {
                StatsView(appState: appState)
            }
            .accessibilityIdentifier("tab.stats")

            Tab(value: RemTab.search, role: .search) {
                SearchView(appState: appState)
            }
            .accessibilityIdentifier("tab.search")
        }
        .modifier(AdaptiveTabBarChromeModifier())
    }
}

// MARK: - Regular Sidebar-Adaptable Shell (iPad / Unfolded iPhone Duo)

private struct RegularAdaptableTabView: View {
    @Bindable var appState: AppState

    private struct SidebarDeckEntry: Identifiable {
        let node: DeckTreeNode
        let deck: DeckSummaryDto
        let displayTitle: String

        var id: String { deck.id }
        var hasChildren: Bool { !node.children.isEmpty }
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

    private var sidebarDeckEntries: [SidebarDeckEntry] {
        let roots = DeckTreeBuilder.build(from: deckSummariesForSidebar)
        let flattened = DeckTreeBuilder.flatten(roots, collapsed: [])
        return flattened.compactMap { node in
            guard let deck = node.deck else { return nil }
            return SidebarDeckEntry(node: node, deck: deck, displayTitle: node.label)
        }
    }

    var body: some View {
        TabView(selection: $appState.selectedTab) {
            Tab("Today", systemImage: "calendar", value: RemTab.today) {
                TodayView(appState: appState)
            }
            .badge(totalDueCount)
            .accessibilityIdentifier("tab.today")

            Tab("Decks", systemImage: "rectangle.stack", value: RemTab.decks) {
                DecksView(appState: appState)
            }
            .accessibilityIdentifier("tab.decks")

            Tab("Stats", systemImage: "chart.bar", value: RemTab.stats) {
                StatsView(appState: appState)
            }
            .accessibilityIdentifier("tab.stats")

            Tab(value: RemTab.search, role: .search) {
                SearchView(appState: appState)
            }
            .accessibilityIdentifier("tab.search")

            TabSection("Decks") {
                ForEach(sidebarDeckEntries) { entry in
                    Tab(value: RemTab.deck(entry.deck.id)) {
                        SidebarDeckNavigationView(
                            appState: appState,
                            deckId: entry.deck.id
                        )
                    } label: {
                        Label {
                            Text(entry.displayTitle)
                                .lineLimit(1)
                        } icon: {
                            Image(systemName: entry.hasChildren ? "folder" : "rectangle.stack")
                                .foregroundStyle(Color(hexString: entry.deck.color))
                        }
                    }
                    .badge(Int(entry.node.dueCount))
                    .tabPlacement(.sidebarOnly)
                    .accessibilityIdentifier("sidebar.deck.\(entry.node.label)")
                    .contextMenu {
                        if entry.node.dueCount > 0 {
                            Button {
                                appState.startStudy(deckId: entry.deck.id)
                            } label: {
                                Label("Study due cards (\(entry.node.dueCount))", systemImage: "play.fill")
                            }
                        }
                        Button {
                            appState.openQuickCapture(deckId: entry.deck.id)
                        } label: {
                            Label("New card", systemImage: "square.and.pencil")
                        }
                        Button {
                            appState.openEditDeck(deckId: entry.deck.id)
                        } label: {
                            Label("Edit deck", systemImage: "slider.horizontal.3")
                        }
                    }
                }
            }
            .tabPlacement(.sidebarOnly)
            .sectionActions {
                Button {
                    appState.showNewDeckSheet = true
                } label: {
                    Label("New Deck", systemImage: "plus")
                }
                .accessibilityIdentifier("sidebar.newDeckButton")
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(AdaptiveTabBarChromeModifier())
    }
}

// MARK: - Reusable Settings Toolbar Button

struct RemSettingsToolbarButton: View {
    let appState: AppState

    var body: some View {
        Button {
            appState.openSettings()
        } label: {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("toolbar.settingsButton")
    }
}

// MARK: - Sidebar Deck Navigation Stack

private struct SidebarDeckNavigationView: View {
    @Bindable var appState: AppState
    let deckId: String
    @State private var navPath: [String] = []

    var body: some View {
        NavigationStack(path: $navPath) {
            if appState.deckExists(deckId) {
                DeckDetailView(appState: appState, deckId: deckId) { targetId in
                    navigateToDeck(targetId)
                }
                .id(deckId)
                .navigationDestination(for: String.self) { subdeckId in
                    DeckDetailView(appState: appState, deckId: subdeckId) { targetId in
                        navigateToDeck(targetId)
                    }
                }
            } else {
                DecksView(appState: appState)
            }
        }
        .onAppear {
            appState.activeDeckId = navPath.last ?? deckId
        }
        .onChange(of: navPath) { _, newPath in
            appState.activeDeckId = newPath.last ?? deckId
        }
        .onChange(of: appState.dataVersion) { _, _ in
            guard !navPath.isEmpty, let decks = appState.todaySummary?.decks else { return }
            let validIds = Set(decks.map(\.id))
            let pruned = navPath.filter { validIds.contains($0) }
            if pruned.count != navPath.count {
                navPath = pruned
            }
        }
    }

    private func navigateToDeck(_ targetId: String) {
        if targetId == deckId {
            navPath.removeAll()
        } else if let existingIndex = navPath.firstIndex(of: targetId) {
            navPath.removeSubrange((existingIndex + 1)..<navPath.count)
        } else {
            navPath.append(targetId)
        }
    }
}

// MARK: - iOS 26+ Liquid Glass Tab Bar Chrome

private struct AdaptiveTabBarChromeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewSearchActivation(.searchTabSelection)
        } else {
            content
        }
    }
}
