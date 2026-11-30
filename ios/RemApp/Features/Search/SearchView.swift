import SwiftUI
import UIKit

struct SearchView: View {
    @Bindable var appState: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var navPath: [String] = []
    @State private var isSearchFocused: Bool = false
    @State private var isViewVisible: Bool = false
    @State private var focusTask: Task<Void, Never>? = nil
    @State private var handledSearchFocusToken: Int = 0
    @State private var submitToken: Int = 0
    @State private var hasAutoFocusedOnAppear: Bool = false

    private var trimmedSearch: String {
        appState.globalSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            SearchResultsContent(
                appState: appState,
                searchText: $appState.globalSearchText,
                onSelectDeck: nil,
                immediateSearchToken: submitToken,
                isActive: isViewVisible && appState.selectedTab == .search
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    RemNativeSearchBar(
                        text: $appState.globalSearchText,
                        isFocused: $isSearchFocused,
                        prompt: "Search decks, cards, tags…",
                        showsCancelButtonWhenFocused: true,
                        onSubmit: {
                            submitToken &+= 1
                        }
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)

                    Divider().overlay(RemColor.border)
                }
                .background(RemColor.groupedBg)
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: appState.searchFocusRequestToken) { _, _ in
                consumePendingSearchFocusIfNeeded()
            }
            .onChange(of: trimmedSearch) { _, _ in
                if !navPath.isEmpty {
                    navPath.removeAll()
                }
            }
            .onChange(of: horizontalSizeClass) { _, newSizeClass in
                if newSizeClass == .regular {
                    deactivateSearchFocus()
                }
            }
            .onChange(of: appState.selectedTab) { _, tab in
                if tab == .search {
                    let consumed = consumePendingSearchFocusIfNeeded()
                    if !consumed && Self.shouldAutoFocusOnTabReturn(navPathIsEmpty: navPath.isEmpty) {
                        activateSearchFocus()
                    }
                } else {
                    deactivateSearchFocus()
                }
            }
            .onChange(of: navPath) { oldPath, newPath in
                if let topId = newPath.last {
                    deactivateSearchFocus()
                    appState.activeDeckId = topId
                } else if !oldPath.isEmpty, oldPath.last == appState.activeDeckId {
                    appState.activeDeckId = nil
                }
            }
            .onChange(of: appState.dataVersion) { _, _ in
                pruneStaleNavPath()
            }
            .onAppear {
                isViewVisible = true
                pruneStaleNavPath()
                let consumed = consumePendingSearchFocusIfNeeded()
                if !consumed && appState.selectedTab == .search && !hasAutoFocusedOnAppear {
                    hasAutoFocusedOnAppear = true
                    if Self.shouldAutoFocusOnTabReturn(navPathIsEmpty: navPath.isEmpty) {
                        activateSearchFocus()
                    }
                }
            }
            .onDisappear {
                isViewVisible = false
                deactivateSearchFocus()
            }
            .navigationDestination(for: String.self) { deckId in
                DeckDetailView(appState: appState, deckId: deckId) { targetId in
                    if let existingIndex = navPath.firstIndex(of: targetId) {
                        navPath.removeSubrange((existingIndex + 1)..<navPath.count)
                    } else {
                        navPath.append(targetId)
                    }
                }
            }
        }
    }

    private func activateSearchFocus() {
        focusTask?.cancel()
        guard isViewVisible,
              horizontalSizeClass != .regular,
              appState.selectedTab == .search,
              navPath.isEmpty else {
            return
        }
        isSearchFocused = true
        focusTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled,
                  isViewVisible,
                  horizontalSizeClass != .regular,
                  appState.selectedTab == .search,
                  navPath.isEmpty else {
                return
            }
            isSearchFocused = true
        }
    }

    private func deactivateSearchFocus() {
        focusTask?.cancel()
        focusTask = nil
        if isSearchFocused {
            isSearchFocused = false
        }
    }

    @discardableResult
    private func consumePendingSearchFocusIfNeeded() -> Bool {
        guard Self.shouldConsumeSearchFocus(
            selectedTab: appState.selectedTab,
            pendingToken: appState.searchFocusRequestToken,
            handledToken: handledSearchFocusToken
        ) else {
            return false
        }
        handledSearchFocusToken = appState.searchFocusRequestToken
        if !navPath.isEmpty {
            navPath.removeAll()
        }
        activateSearchFocus()
        return true
    }

    static func shouldAutoFocusOnTabReturn(navPathIsEmpty: Bool) -> Bool {
        navPathIsEmpty
    }

    static func shouldConsumeSearchFocus(
        selectedTab: RemTab,
        pendingToken: Int,
        handledToken: Int
    ) -> Bool {
        selectedTab == .search && pendingToken != handledToken
    }

    private func pruneStaleNavPath() {
        guard !navPath.isEmpty, let decks = appState.todaySummary?.decks else { return }
        let validIds = Set(decks.map(\.id))
        let pruned = navPath.filter { validIds.contains($0) }
        if pruned.count != navPath.count {
            navPath = pruned
        }
    }
}

/// Reusable live search results content shared between compact `SearchView` and regular-width
/// `NavigationSplitView` global search.
struct SearchResultsContent: View {
    private static let emptyDeckLimit = 6
    private static let cardSearchLimit: UInt32 = 40

    private struct DeckSearchItem: Identifiable {
        let deck: DeckSummaryDto
        let node: DeckTreeNode?
        var id: String { deck.id }
        var dueCount: UInt32 { node?.dueCount ?? deck.dueCount }
        var newDueCount: UInt32 { node?.newDueCount ?? deck.newDueCount }
        var totalCards: UInt32 { node?.totalCards ?? deck.totalCards }
        var hasSubdecks: Bool { !(node?.children.isEmpty ?? true) }
        var subdeckCount: Int { node?.subdeckCount ?? 0 }
    }

    @Bindable var appState: AppState
    @Binding var searchText: String
    /// When set (e.g. inside `NavigationSplitView`), selecting a deck invokes this closure
    /// instead of pushing via `NavigationLink(value:)`.
    var onSelectDeck: ((String) -> Void)? = nil
    /// Incrementing this token triggers an immediate (non-debounced) card search.
    var immediateSearchToken: Int = 0
    /// Gates background refresh when `appState.dataVersion` changes.
    var isActive: Bool = true

    @State private var cardEntries: [CardSearchEntry] = []
    @State private var hasMoreCards: Bool = false
    @State private var settledSearchQuery: String = ""
    @State private var isSearching: Bool = false
    @State private var searchError: String? = nil
    @State private var searchToken: Int = 0
    @State private var searchTask: Task<Void, Never>? = nil
    @State private var lastSearchedDataVersion: Int = -1

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchPending: Bool {
        !trimmedSearch.isEmpty && (isSearching || settledSearchQuery != trimmedSearch)
    }

    private var allDeckSummaries: [DeckSummaryDto] {
        appState.todaySummary?.decks ?? []
    }

    private static func indexNodesByDeckId(_ roots: [DeckTreeNode]) -> [String: DeckTreeNode] {
        var result: [String: DeckTreeNode] = [:]
        func visit(_ nodes: [DeckTreeNode]) {
            for node in nodes {
                if let deck = node.deck {
                    result[deck.id] = node
                }
                if !node.children.isEmpty {
                    visit(node.children)
                }
            }
        }
        visit(roots)
        return result
    }

    private static func buildSortedDeckItems(from summaries: [DeckSummaryDto]) -> [DeckSearchItem] {
        guard !summaries.isEmpty else { return [] }
        let roots = DeckTreeBuilder.build(from: summaries)
        let nodeById = indexNodesByDeckId(roots)
        return summaries
            .map { DeckSearchItem(deck: $0, node: nodeById[$0.id]) }
            .sorted { lhs, rhs in
                if lhs.dueCount != rhs.dueCount { return lhs.dueCount > rhs.dueCount }
                return lhs.deck.name.localizedCaseInsensitiveCompare(rhs.deck.name) == .orderedAscending
            }
    }

    private func resultsSummaryFooter(deckCount: Int) -> String? {
        guard !trimmedSearch.isEmpty, !isSearchPending, searchError == nil else { return nil }
        var parts: [String] = []
        if deckCount > 0 {
            parts.append("\(deckCount) \(deckCount == 1 ? "deck" : "decks")")
        }
        if !cardEntries.isEmpty {
            if hasMoreCards {
                parts.append("\(Self.cardSearchLimit)+ cards")
            } else {
                parts.append("\(cardEntries.count) \(cardEntries.count == 1 ? "card" : "cards")")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        let query = trimmedSearch
        let sortedItems = Self.buildSortedDeckItems(from: allDeckSummaries)
        let filteredItems: [DeckSearchItem] = query.isEmpty
            ? []
            : sortedItems.filter { CardSearchResultMeta.matchesDeck(name: $0.deck.name, query: query) }
        let highlightTerms = query.isEmpty ? [] : CardSearchResultMeta.deckHighlightTerms(from: query)
        let summaryFooter = resultsSummaryFooter(deckCount: filteredItems.count)

        Group {
            if !query.isEmpty && filteredItems.isEmpty && cardEntries.isEmpty && !isSearchPending && searchError == nil {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RemColor.groupedBg)
            } else if query.isEmpty && sortedItems.isEmpty {
                ContentUnavailableView {
                    Label("Search your collection", systemImage: "magnifyingglass")
                } description: {
                    Text("Create a deck or capture cards to search across fronts, backs, tags, and rationale.")
                } actions: {
                    Button("Create new deck") {
                        appState.showNewDeckSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(RemColor.accent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RemColor.groupedBg)
            } else {
                List {
                    if query.isEmpty {
                        let suggested = Array(sortedItems.prefix(Self.emptyDeckLimit))
                        let suggestedHasSubdecks = suggested.contains { $0.hasSubdecks }
                        Section {
                            ForEach(suggested) { item in
                                deckResultRow(
                                    item: item,
                                    iconSlotWidth: suggestedHasSubdecks ? 16 : nil,
                                    highlightTerms: []
                                )
                            }
                        } header: {
                            Text("Jump to deck")
                        } footer: {
                            Text("Search across all decks, cards, tags, and rationale.")
                        }
                        .listRowBackground(RemColor.surface)
                        .listRowSeparatorTint(RemColor.border)
                    } else {
                        if !filteredItems.isEmpty {
                            let searchHasSubdecks = filteredItems.contains { $0.hasSubdecks }
                            Section {
                                ForEach(filteredItems) { item in
                                    deckResultRow(
                                        item: item,
                                        iconSlotWidth: searchHasSubdecks ? 16 : nil,
                                        highlightTerms: highlightTerms
                                    )
                                }
                            } header: {
                                Text("Decks")
                            } footer: {
                                if cardEntries.isEmpty && !isSearchPending && searchError == nil,
                                   let footer = summaryFooter {
                                    Text(footer)
                                }
                            }
                            .listRowBackground(RemColor.surface)
                            .listRowSeparatorTint(RemColor.border)
                        }

                        if isSearchPending || searchError != nil || !cardEntries.isEmpty {
                            Section {
                                if isSearchPending && cardEntries.isEmpty {
                                    HStack(spacing: 10) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("Searching cards…")
                                            .font(.subheadline)
                                            .foregroundStyle(RemColor.muted)
                                    }
                                    .padding(.vertical, 4)
                                } else if let error = searchError, cardEntries.isEmpty {
                                    HStack(spacing: 12) {
                                        Text(error)
                                            .font(.subheadline)
                                            .foregroundStyle(RemColor.muted)
                                        Spacer(minLength: 8)
                                        Button("Retry") {
                                            scheduleCardSearch(query, debounce: false)
                                        }
                                        .font(.subheadline.weight(.medium))
                                        .tint(RemColor.accent)
                                    }
                                    .padding(.vertical, 4)
                                } else {
                                    ForEach(cardEntries) { entry in
                                        CardSearchResultRow(entry: entry) {
                                            appState.openQuickCapture(
                                                deckId: entry.hit.card.deckId,
                                                editingCard: entry.hit.card
                                            )
                                        }
                                        .hoverEffect(.highlight)
                                        .opacity(isSearchPending ? 0.55 : 1)
                                        .disabled(isSearchPending)
                                    }
                                }
                            } header: {
                                Text("Cards")
                            } footer: {
                                if let footer = summaryFooter {
                                    Text(footer)
                                }
                            }
                            .listRowBackground(RemColor.surface)
                            .listRowSeparatorTint(RemColor.border)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(RemColor.groupedBg)
                .remReadableListMargins()
            }
        }
        .onChange(of: trimmedSearch) { _, newValue in
            scheduleCardSearch(newValue, debounce: true)
        }
        .onChange(of: immediateSearchToken) { _, _ in
            scheduleCardSearch(trimmedSearch, debounce: false)
        }
        .onChange(of: isActive) { _, active in
            if active {
                refreshActiveSearchIfNeeded()
            }
        }
        .onChange(of: appState.dataVersion) { _, _ in
            if isActive {
                refreshActiveSearchIfNeeded()
            }
        }
        .onAppear {
            refreshActiveSearchIfNeeded()
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
            isSearching = false
        }
    }

    @ViewBuilder
    private func deckResultRow(
        item: DeckSearchItem,
        iconSlotWidth: CGFloat?,
        highlightTerms: [String]
    ) -> some View {
        let deck = item.deck
        let displayName = CardSearchResultMeta.formatDeckPath(deck.name)
        let highlightedName: AttributedString? = highlightTerms.isEmpty
            ? nil
            : CardSearchResultMeta.highlighted(displayName, terms: highlightTerms)

        Group {
            if let onSelectDeck {
                Button {
                    onSelectDeck(deck.id)
                } label: {
                    DeckSummaryRow(
                        deck: deck,
                        showChevron: true,
                        displayName: displayName,
                        highlightedName: highlightedName,
                        hasSubdecks: item.hasSubdecks,
                        subdeckCount: item.subdeckCount,
                        dueOverride: item.dueCount,
                        newDueOverride: item.newDueCount,
                        totalOverride: item.totalCards,
                        iconSlotWidth: iconSlotWidth
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: deck.id) {
                    DeckSummaryRow(
                        deck: deck,
                        showChevron: false,
                        displayName: displayName,
                        highlightedName: highlightedName,
                        hasSubdecks: item.hasSubdecks,
                        subdeckCount: item.subdeckCount,
                        dueOverride: item.dueCount,
                        newDueOverride: item.newDueCount,
                        totalOverride: item.totalCards,
                        iconSlotWidth: iconSlotWidth
                    )
                }
            }
        }
        .hoverEffect(.highlight)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if item.dueCount > 0 {
                Button {
                    appState.startStudy(deckId: deck.id)
                } label: {
                    Label("Study", systemImage: "play.fill")
                }
                .tint(RemColor.accent)
            }
        }
        .contextMenu {
            if item.dueCount > 0 {
                Button {
                    appState.startStudy(deckId: deck.id)
                } label: {
                    Label("Study due cards (\(item.dueCount))", systemImage: "play.fill")
                }
            }
            Button {
                appState.openEditDeck(deckId: deck.id)
            } label: {
                Label("Edit deck", systemImage: "slider.horizontal.3")
            }
        }
    }

    private func refreshActiveSearchIfNeeded() {
        let query = trimmedSearch
        guard !query.isEmpty else { return }
        let version = appState.dataVersion
        if settledSearchQuery != query || lastSearchedDataVersion != version || searchError != nil {
            scheduleCardSearch(query, debounce: false)
        }
    }

    private func scheduleCardSearch(_ query: String, debounce: Bool) {
        searchTask?.cancel()
        searchTask = nil
        searchToken += 1
        let token = searchToken
        guard !query.isEmpty else {
            isSearching = false
            searchError = nil
            settledSearchQuery = ""
            cardEntries = []
            hasMoreCards = false
            lastSearchedDataVersion = -1
            return
        }
        let targetVersion = appState.dataVersion
        isSearching = true
        searchError = nil
        searchTask = Task {
            await runCardSearch(query, token: token, dataVersion: targetVersion, debounce: debounce)
        }
    }

    private func runCardSearch(_ query: String, token: Int, dataVersion: Int, debounce: Bool) async {
        defer {
            if token == searchToken {
                isSearching = false
            }
        }
        if debounce {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled && token == searchToken else { return }
        }
        do {
            let fetchLimit = Self.cardSearchLimit + 1
            let results = try await appState.store.searchCards(query: query, limit: fetchLimit)
            guard !Task.isCancelled && token == searchToken else { return }
            let truncated = results.count > Int(Self.cardSearchLimit)
            let visible = truncated ? Array(results.prefix(Int(Self.cardSearchLimit))) : results
            cardEntries = visible.map { hit in
                CardSearchEntry(hit: hit, meta: CardSearchResultMeta.build(hit: hit, query: query))
            }
            hasMoreCards = truncated
            settledSearchQuery = query
            lastSearchedDataVersion = dataVersion
            searchError = nil
        } catch {
            guard !Task.isCancelled && token == searchToken else { return }
            cardEntries = []
            hasMoreCards = false
            settledSearchQuery = query
            searchError = "Couldn't search cards."
        }
    }
}

/// Dedicated top-anchored global search sheet for regular-width iPad / unfolded iPhone Duo
/// layouts, sharing `SearchResultsContent` and `RemNativeSearchBar` with compact `SearchView`.
struct GlobalSearchSheet: View {
    @Bindable var appState: AppState
    var onSelectDeck: (String) -> Void
    var onDismiss: () -> Void

    @State private var isFocused: Bool = false
    @State private var submitToken: Int = 0
    @State private var focusTask: Task<Void, Never>? = nil

    var body: some View {
        NavigationStack {
            SearchResultsContent(
                appState: appState,
                searchText: $appState.globalSearchText,
                onSelectDeck: { deckId in
                    onSelectDeck(deckId)
                    onDismiss()
                },
                immediateSearchToken: submitToken,
                isActive: true
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    RemNativeSearchBar(
                        text: $appState.globalSearchText,
                        isFocused: $isFocused,
                        prompt: "Search decks, cards, tags…",
                        showsCancelButtonWhenFocused: false,
                        onSubmit: {
                            submitToken &+= 1
                        }
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)

                    Divider().overlay(RemColor.border)
                }
                .background(RemColor.groupedBg)
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        onDismiss()
                    }
                    .keyboardShortcut(.escape, modifiers: [])
                }
            }
        }
        .onAppear {
            focusTask?.cancel()
            focusTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                isFocused = true
            }
        }
        .onDisappear {
            focusTask?.cancel()
            focusTask = nil
            isFocused = false
        }
    }
}

/// Native `UISearchBar` wrapper that avoids `UINavigationItem.searchController` borrowing into
/// iOS 26/27 `UITabBarController`'s `_UISearchTabHostedFieldConfiguration`, preventing UIKit's
/// re-entrant `-[_UIAssertionBase _invalidate]` crash on compact ↔ regular transitions while
/// preserving full native `UISearchBar` / `app.searchFields` accessibility and 1-tap focus.
struct RemNativeSearchBar: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let prompt: String
    var showsCancelButtonWhenFocused: Bool = false
    let onSubmit: () -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar(frame: .zero)
        bar.searchBarStyle = .minimal
        bar.placeholder = prompt
        bar.autocapitalizationType = .none
        bar.autocorrectionType = .no
        bar.returnKeyType = .search
        bar.enablesReturnKeyAutomatically = false
        bar.backgroundImage = UIImage()
        bar.tintColor = UIColor(RemColor.accent)
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ uiView: UISearchBar, context: Context) {
        context.coordinator.parent = self

        if uiView.placeholder != prompt {
            uiView.placeholder = prompt
        }

        // Never overwrite while IME composition (markedTextRange) is active (CJK input).
        let textField = uiView.searchTextField
        if textField.markedTextRange == nil, (uiView.text ?? "") != text {
            uiView.text = text
        }

        let desiredCancel = showsCancelButtonWhenFocused && (isFocused || !text.isEmpty)
        if uiView.showsCancelButton != desiredCancel {
            uiView.setShowsCancelButton(desiredCancel, animated: uiView.window != nil)
        }

        let currentlyFocused = uiView.isFirstResponder || textField.isFirstResponder
        if isFocused && !currentlyFocused {
            if uiView.window != nil && !context.coordinator.didRequestFocusInCurrentCycle {
                context.coordinator.didRequestFocusInCurrentCycle = true
                Task { @MainActor in
                    defer { context.coordinator.didRequestFocusInCurrentCycle = false }
                    guard context.coordinator.parent.isFocused,
                          uiView.window != nil,
                          !(uiView.isFirstResponder || uiView.searchTextField.isFirstResponder) else {
                        return
                    }
                    if !uiView.becomeFirstResponder() {
                        _ = uiView.searchTextField.becomeFirstResponder()
                    }
                }
            }
        } else if !isFocused && currentlyFocused {
            uiView.resignFirstResponder()
            textField.resignFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISearchBar, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.intrinsicContentSize.width
        let fitted = uiView.sizeThatFits(CGSize(width: max(width, 1), height: 56))
        return CGSize(width: width, height: max(44, fitted.height))
    }

    static func dismantleUIView(_ uiView: UISearchBar, coordinator: Coordinator) {
        uiView.delegate = nil
        uiView.resignFirstResponder()
        uiView.searchTextField.resignFirstResponder()
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var parent: RemNativeSearchBar
        var didRequestFocusInCurrentCycle: Bool = false

        init(parent: RemNativeSearchBar) {
            self.parent = parent
        }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            if parent.text != searchText {
                parent.text = searchText
            }
        }

        func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
            Task { @MainActor in
                if !self.parent.isFocused {
                    self.parent.isFocused = true
                }
            }
        }

        func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
            Task { @MainActor in
                if self.parent.isFocused {
                    self.parent.isFocused = false
                }
            }
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            parent.onSubmit()
            searchBar.resignFirstResponder()
            searchBar.searchTextField.resignFirstResponder()
        }

        func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
            if !parent.text.isEmpty {
                parent.text = ""
            }
            searchBar.resignFirstResponder()
            searchBar.searchTextField.resignFirstResponder()
            Task { @MainActor in
                self.parent.isFocused = false
                self.parent.onCancel?()
            }
        }
    }
}
