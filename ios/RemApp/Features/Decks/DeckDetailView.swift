import SwiftUI

struct DeckDetailView: View {
    @Bindable var appState: AppState
    let deckId: String
    var isInSplitDetail: Bool = false
    var onNavigateToDeck: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var cards: [CardDto] = []
    @State private var hasLoadedCards: Bool = false
    @State private var loadedDeckId: String?
    @State private var searchText: String = ""
    @State private var isFilterPresented: Bool = false
    @State private var selectedTag: String = "All"
    @State private var showCustomStudy: Bool = false
    @State private var pendingCustomStudy: CustomStudySpec?
    @State private var showDeleteConfirm: Bool = false
    @State private var subdeckPendingDelete: (id: String, copy: DeckDeleteCopy)?
    @State private var cardPendingDelete: CardDto?
    @State private var showAddSubdeckAlert: Bool = false
    @State private var newSubdeckName: String = ""

    private struct DeckDetailSnapshot {
        let allSummaries: [DeckSummaryDto]
        let deckSummary: DeckSummaryDto?
        let treeNode: DeckTreeNode?
        let directSubdecks: [DeckTreeBuilder.NavigableSubdeck]
        let ancestors: [(path: String, label: String, deckId: String?)]
        let leafTitle: String
        let rolledUpDueCount: UInt32
        let rolledUpNewDueCount: UInt32
        let rolledUpTotalCards: Int
        let allTags: [String]
        let trimmedSearchText: String
        let filteredCards: [CardDto]
        let summaryMetadataText: String
        let shouldShowSearchBar: Bool
        let isDeckUnavailable: Bool

        var hasSubdecks: Bool { !directSubdecks.isEmpty }
    }

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var usesNativeSubtitle: Bool {
        if #available(iOS 26.0, *) {
            return true
        }
        return false
    }

    /// Show Study in the trailing toolbar on regular widths (iPad / unfolded Duo) where
    /// the `.inline` bar has ample room, and keep it in the list header on compact iPhone
    /// widths so the narrow nav bar stays uncluttered and never flickers on initial layout.
    private var showStudyInToolbar: Bool {
        isRegularWidth
    }

    private func makeSnapshot() -> DeckDetailSnapshot {
        let allSummaries = appState.todaySummary?.decks ?? []
        let deckSummary = allSummaries.first { $0.id == deckId }
        let roots = DeckTreeBuilder.build(from: allSummaries)
        let treeNode = DeckTreeBuilder.findNode(deckId: deckId, in: roots)
        let directSubdecks = treeNode.map(DeckTreeBuilder.navigableChildren(of:)) ?? []

        let ancestors: [(path: String, label: String, deckId: String?)]
        if let name = deckSummary?.name {
            let paths = DeckTreeBuilder.ancestorPaths(name)
            if paths.isEmpty {
                ancestors = []
            } else {
                let byName = Dictionary(
                    allSummaries.map { ($0.name, $0.id) },
                    uniquingKeysWith: { first, _ in first }
                )
                ancestors = paths.map { path in
                    (path: path, label: DeckTreeBuilder.leafName(path), deckId: byName[path])
                }
            }
        } else {
            ancestors = []
        }

        let leafTitle = DeckTreeBuilder.leafName(deckSummary?.name ?? "Deck")
        let rolledUpDueCount = treeNode?.dueCount ?? deckSummary?.dueCount ?? 0
        let rolledUpNewDueCount = treeNode?.newDueCount ?? deckSummary?.newDueCount ?? 0
        let rolledUpTotalCards: Int
        if let node = treeNode {
            let directDelta = hasLoadedCards
                ? cards.count - Int(deckSummary?.totalCards ?? 0)
                : 0
            rolledUpTotalCards = max(0, Int(node.totalCards) + directDelta)
        } else {
            rolledUpTotalCards = hasLoadedCards ? cards.count : Int(deckSummary?.totalCards ?? 0)
        }

        var tagSet = Set<String>()
        for card in cards {
            for tag in card.tags { tagSet.insert(tag) }
        }
        let allTags = ["All"] + tagSet.sorted()

        let trimmedSearchText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredCards = cards.filter { card in
            let matchesTag = selectedTag == "All" || card.tags.contains(selectedTag)
            let matchesQuery = CardSearchResultMeta.matchesInDeckFilter(card: card, query: trimmedSearchText)
            return matchesTag && matchesQuery
        }

        let cardLabel = "\(rolledUpTotalCards) \(rolledUpTotalCards == 1 ? "card" : "cards")"
        let newPart = rolledUpNewDueCount > 0 ? " · \(rolledUpNewDueCount) new" : ""
        let duePart = rolledUpDueCount > 0
            ? " · \(rolledUpDueCount) due"
            : (rolledUpTotalCards == 0 ? "" : " · All caught up")
        let summaryMetadataText = "\(cardLabel)\(duePart)\(newPart)"

        let shouldShowSearchBar = !cards.isEmpty || !searchText.isEmpty
        let isDeckUnavailable = deckSummary == nil && appState.todaySummary != nil

        return DeckDetailSnapshot(
            allSummaries: allSummaries,
            deckSummary: deckSummary,
            treeNode: treeNode,
            directSubdecks: directSubdecks,
            ancestors: ancestors,
            leafTitle: leafTitle,
            rolledUpDueCount: rolledUpDueCount,
            rolledUpNewDueCount: rolledUpNewDueCount,
            rolledUpTotalCards: rolledUpTotalCards,
            allTags: allTags,
            trimmedSearchText: trimmedSearchText,
            filteredCards: filteredCards,
            summaryMetadataText: summaryMetadataText,
            shouldShowSearchBar: shouldShowSearchBar,
            isDeckUnavailable: isDeckUnavailable
        )
    }

    private func resolveDeleteCopy(snapshot: DeckDetailSnapshot) -> DeckDeleteCopy {
        if let node = snapshot.treeNode {
            return DeckTreeBuilder.describeDelete(node: node)
        }
        return DeckTreeBuilder.describeDelete(
            deckId: deckId,
            deckName: snapshot.deckSummary?.name ?? "Deck",
            allSummaries: snapshot.allSummaries
        )
    }

    var body: some View {
        let snapshot = makeSnapshot()
        let showStudyInHeader = !showStudyInToolbar && snapshot.deckSummary != nil && snapshot.rolledUpDueCount > 0
        let deleteCopy = showDeleteConfirm
            ? resolveDeleteCopy(snapshot: snapshot)
            : DeckDeleteCopy(title: "", message: "", confirmLabel: "Delete")

        Group {
            if snapshot.isDeckUnavailable {
                ContentUnavailableView {
                    Label("Deck unavailable", systemImage: "rectangle.stack")
                } description: {
                    Text("This deck is no longer available. Choose another deck to continue.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RemColor.groupedBg)
            } else {
                deckListContent(snapshot: snapshot, showStudyInHeader: showStudyInHeader)
            }
        }
        .navigationTitle(snapshot.leafTitle)
        .navigationBarTitleDisplayMode(isRegularWidth ? .inline : .large)
        .modifier(DeckNavigationSubtitleModifier(subtitle: snapshot.deckSummary != nil ? snapshot.summaryMetadataText : nil))
        .modifier(
            DeckDetailSearchableModifier(
                enabled: snapshot.shouldShowSearchBar,
                text: $searchText,
                isPresented: $isFilterPresented
            )
        )
        .background {
            if snapshot.shouldShowSearchBar {
                Button("Filter Deck") {
                    isFilterPresented = true
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!appState.canTriggerGlobalShortcuts)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: appState.deckFilterFocusRequestToken) { _, _ in
            guard snapshot.shouldShowSearchBar, appState.activeDeckId == deckId else { return }
            isFilterPresented = true
        }
        .onChange(of: horizontalSizeClass) { _, _ in
            if isFilterPresented {
                isFilterPresented = false
            }
        }
        .toolbar {
            if showStudyInToolbar, snapshot.deckSummary != nil, snapshot.rolledUpDueCount > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    studyActionButton(dueCount: snapshot.rolledUpDueCount, fullWidth: false)
                }
            }

            if #available(iOS 26.0, *), showStudyInToolbar, snapshot.deckSummary != nil, snapshot.rolledUpDueCount > 0 {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    appState.openQuickCapture(deckId: deckId) {
                        Task { await loadCards() }
                    }
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .tint(.primary)
                .accessibilityLabel("New Card")
                .accessibilityIdentifier("deckDetail.newCardButton")
                .disabled(snapshot.isDeckUnavailable)

                Menu {
                    Button {
                        newSubdeckName = ""
                        showAddSubdeckAlert = true
                    } label: {
                        Label("New Subdeck", systemImage: "folder.badge.plus")
                    }

                    Button {
                        showCustomStudy = true
                    } label: {
                        Label("Custom Study", systemImage: "sparkles")
                    }

                    Button {
                        appState.openEditDeck(deckId: deckId) {
                            dismiss()
                        }
                    } label: {
                        Label("Deck Options", systemImage: "slider.horizontal.3")
                    }

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label(
                            snapshot.hasSubdecks ? "Delete Deck & Subdecks" : "Delete Deck",
                            systemImage: "trash"
                        )
                    }
                } label: {
                    if #available(iOS 26.0, *) {
                        Image(systemName: "ellipsis")
                    } else {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                .tint(.primary)
                .accessibilityLabel("Deck actions")
                .accessibilityIdentifier("deckDetail.actionsMenu")
                .disabled(snapshot.isDeckUnavailable)

                if isInSplitDetail {
                    RemSettingsToolbarButton(appState: appState)
                }
            }
        }
        .alert("New Subdeck", isPresented: $showAddSubdeckAlert) {
            TextField("Subdeck name", text: $newSubdeckName)
            Button("Create") {
                let child = newSubdeckName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !child.isEmpty, let parentName = snapshot.deckSummary?.name else { return }
                let color = snapshot.deckSummary?.color ?? RemColor.deckPalette[0]
                Task {
                    _ = await appState.createDeck(
                        name: "\(parentName)\(DeckTreeBuilder.separator)\(child)",
                        color: color
                    )
                }
            }
            .disabled(newSubdeckName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Creates a subdeck inside \"\(snapshot.leafTitle)\".")
        }
        .onChange(of: snapshot.deckSummary?.id) { _, newValue in
            if newValue == nil && appState.todaySummary != nil {
                dismiss()
            }
        }
        .task(id: "\(deckId)-\(appState.dataVersion)") {
            let targetDeckId = deckId
            if loadedDeckId != targetDeckId {
                loadedDeckId = targetDeckId
                cards = []
                hasLoadedCards = false
                selectedTag = "All"
                searchText = ""
                isFilterPresented = false
            }
            let currentSummary = appState.todaySummary?.decks.first { $0.id == targetDeckId }
            if currentSummary == nil && appState.todaySummary != nil {
                dismiss()
                return
            }
            appState.activeDeckId = targetDeckId
            await loadCards(expectedDeckId: targetDeckId)
        }
        .sheet(
            isPresented: $showCustomStudy,
            onDismiss: {
                if let spec = pendingCustomStudy {
                    pendingCustomStudy = nil
                    appState.startCustomStudy(
                        deckId: deckId,
                        mode: spec.mode,
                        amount: spec.amount
                    )
                }
            }
        ) {
            CustomStudySheet(deckName: snapshot.deckSummary?.name ?? "Deck") { spec in
                pendingCustomStudy = spec
            }
            .preferredColorScheme(appState.appearance.colorScheme)
            .trackChildModalPresentation(in: appState)
        }
        .alert(deleteCopy.title, isPresented: $showDeleteConfirm) {
            Button(deleteCopy.confirmLabel, role: .destructive) {
                Task {
                    await appState.deleteDeck(id: deckId)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteCopy.message)
        }
        .alert(
            subdeckPendingDelete?.copy.title ?? "Delete deck?",
            isPresented: Binding(
                get: { subdeckPendingDelete != nil },
                set: { if !$0 { subdeckPendingDelete = nil } }
            )
        ) {
            if let target = subdeckPendingDelete {
                Button(target.copy.confirmLabel, role: .destructive) {
                    subdeckPendingDelete = nil
                    Task { await appState.deleteDeck(id: target.id) }
                }
            }
            Button("Cancel", role: .cancel) {
                subdeckPendingDelete = nil
            }
        } message: {
            Text(subdeckPendingDelete?.copy.message ?? "This deletes the deck and all its cards locally and on synced devices.")
        }
        .alert(
            "Delete card?",
            isPresented: Binding(
                get: { cardPendingDelete != nil },
                set: { if !$0 { cardPendingDelete = nil } }
            )
        ) {
            if let card = cardPendingDelete {
                Button("Delete", role: .destructive) {
                    cardPendingDelete = nil
                    Task { await deleteCard(card) }
                }
            }
            Button("Cancel", role: .cancel) {
                cardPendingDelete = nil
            }
        } message: {
            Text("This permanently deletes the card and its review history.")
        }
    }

    @ViewBuilder
    private func deckListContent(snapshot: DeckDetailSnapshot, showStudyInHeader: Bool) -> some View {
        let shouldShowHeaderSection =
            !snapshot.ancestors.isEmpty
            || snapshot.allTags.count > 1
            || showStudyInHeader
            || (!usesNativeSubtitle && snapshot.deckSummary != nil)

        List {
            if shouldShowHeaderSection {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        if showStudyInHeader {
                            if !snapshot.ancestors.isEmpty {
                                breadcrumbBar(ancestors: snapshot.ancestors)
                            }
                            if !usesNativeSubtitle, snapshot.deckSummary != nil {
                                ViewThatFits(in: .horizontal) {
                                    HStack(alignment: .center, spacing: 12) {
                                        metadataSummaryRow(snapshot: snapshot)
                                            .fixedSize(horizontal: true, vertical: false)

                                        Spacer(minLength: 8)

                                        studyActionButton(dueCount: snapshot.rolledUpDueCount, fullWidth: false)
                                    }

                                    VStack(alignment: .leading, spacing: 10) {
                                        metadataSummaryRow(snapshot: snapshot)
                                        studyActionButton(dueCount: snapshot.rolledUpDueCount, fullWidth: true)
                                    }
                                }
                            } else {
                                studyActionButton(dueCount: snapshot.rolledUpDueCount, fullWidth: true)
                            }
                        } else {
                            if !snapshot.ancestors.isEmpty {
                                breadcrumbBar(ancestors: snapshot.ancestors)
                            }

                            if !usesNativeSubtitle, snapshot.deckSummary != nil {
                                metadataSummaryRow(snapshot: snapshot)
                            }
                        }

                        if snapshot.allTags.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(snapshot.allTags, id: \.self) { tag in
                                        let active = selectedTag == tag
                                        Button {
                                            selectedTag = tag
                                        } label: {
                                            Text(tag == "All" ? "All" : "#\(tag)")
                                                .font(.caption.weight(active ? .semibold : .medium))
                                                .foregroundStyle(active ? RemColor.onAccent : RemColor.muted)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 7)
                                                .background(active ? RemColor.accent : RemColor.surface)
                                                .clipShape(Capsule())
                                                .overlay(
                                                    Capsule().strokeBorder(
                                                        active ? RemColor.accent : RemColor.border.opacity(0.85),
                                                        lineWidth: 0.5
                                                    )
                                                )
                                                .contentShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .hoverEffect(.highlight)
                                    }
                                }
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            if !snapshot.directSubdecks.isEmpty {
                let subdecksHaveNested = snapshot.directSubdecks.contains { !$0.node.children.isEmpty }
                Section("Subdecks (\(snapshot.directSubdecks.count))") {
                    ForEach(snapshot.directSubdecks) { entry in
                        let child = entry.node
                        let sub = entry.deck
                        Group {
                            if let onNavigateToDeck {
                                Button {
                                    navigateToSubdeck(sub, using: onNavigateToDeck)
                                } label: {
                                    DeckSummaryRow(
                                        deck: sub,
                                        showChevron: true,
                                        insetPadding: false,
                                        displayName: entry.displayLabel,
                                        hasSubdecks: !child.children.isEmpty,
                                        subdeckCount: child.subdeckCount,
                                        dueOverride: child.dueCount,
                                        newDueOverride: child.newDueCount,
                                        totalOverride: child.totalCards,
                                        iconSlotWidth: subdecksHaveNested ? 16 : nil
                                    )
                                }
                                .buttonStyle(.plain)
                            } else {
                                NavigationLink(value: sub.id) {
                                    DeckSummaryRow(
                                        deck: sub,
                                        showChevron: false,
                                        displayName: entry.displayLabel,
                                        hasSubdecks: !child.children.isEmpty,
                                        subdeckCount: child.subdeckCount,
                                        dueOverride: child.dueCount,
                                        newDueOverride: child.newDueCount,
                                        totalOverride: child.totalCards,
                                        iconSlotWidth: subdecksHaveNested ? 16 : nil,
                                        onStudy: child.dueCount > 0 ? {
                                            appState.startStudy(deckId: sub.id)
                                        } : nil
                                    )
                                }
                            }
                        }
                        .hoverEffect(.highlight)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            if child.dueCount > 0 {
                                Button {
                                    appState.startStudy(deckId: sub.id)
                                } label: {
                                    Label("Study", systemImage: "play.fill")
                                }
                                .tint(RemColor.accent)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                subdeckPendingDelete = (id: sub.id, copy: DeckTreeBuilder.describeDelete(node: child))
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }

                            Button {
                                appState.openEditDeck(deckId: sub.id)
                            } label: {
                                Label("Options", systemImage: "slider.horizontal.3")
                            }
                            .tint(RemColor.accent)
                        }
                        .contextMenu {
                            if child.dueCount > 0 {
                                Button {
                                    appState.startStudy(deckId: sub.id)
                                } label: {
                                    Label("Study due cards (\(child.dueCount))", systemImage: "play.fill")
                                }
                            }
                            Button {
                                appState.openEditDeck(deckId: sub.id)
                            } label: {
                                Label("Deck Options", systemImage: "slider.horizontal.3")
                            }
                            Button(role: .destructive) {
                                subdeckPendingDelete = (id: sub.id, copy: DeckTreeBuilder.describeDelete(node: child))
                            } label: {
                                Label(
                                    child.children.isEmpty ? "Delete Deck" : "Delete Deck & Subdecks",
                                    systemImage: "trash"
                                )
                            }
                        }
                    }
                }
            }

            if snapshot.filteredCards.isEmpty {
                Section {
                    Group {
                        if !snapshot.trimmedSearchText.isEmpty {
                            ContentUnavailableView.search(text: snapshot.trimmedSearchText)
                        } else if cards.isEmpty && snapshot.hasSubdecks {
                            HStack(spacing: 12) {
                                Text(
                                    snapshot.rolledUpTotalCards > 0
                                        ? "All \(snapshot.rolledUpTotalCards) \(snapshot.rolledUpTotalCards == 1 ? "card lives" : "cards live") in the subdecks above."
                                        : "No cards in this deck or its subdecks yet."
                                )
                                .font(.footnote)
                                .foregroundStyle(RemColor.muted)
                                Spacer(minLength: 8)
                                Button("Add card") {
                                    appState.openQuickCapture(deckId: deckId) {
                                        Task { await loadCards() }
                                    }
                                }
                                .font(.footnote.weight(.semibold))
                                .tint(RemColor.accent)
                                .hoverEffect(.highlight)
                            }
                        } else if cards.isEmpty {
                            ContentUnavailableView {
                                Label("No Cards in This Deck", systemImage: "rectangle.on.rectangle")
                            } description: {
                                Text(
                                    isRegularWidth
                                        ? "Add your first card below, use the compose button above, or press ⌘N."
                                        : "Add your first card below or use the compose button above."
                                )
                            } actions: {
                                Button("New Card") {
                                    appState.openQuickCapture(deckId: deckId) {
                                        Task { await loadCards() }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(RemColor.accent)
                                .hoverEffect(.lift)
                            }
                        } else {
                            ContentUnavailableView {
                                Label("No Matching Cards", systemImage: "tag")
                            } description: {
                                Text("Try clearing your tag filter.")
                            } actions: {
                                Button("Show All") {
                                    selectedTag = "All"
                                }
                                .buttonStyle(.bordered)
                                .hoverEffect(.highlight)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, cards.isEmpty && snapshot.hasSubdecks && searchText.isEmpty ? 2 : 12)
                }
            } else {
                Section {
                    ForEach(snapshot.filteredCards, id: \.id) { card in
                        CardBrowserRow(card: card, store: appState.store, searchQuery: snapshot.trimmedSearchText) {
                            appState.openQuickCapture(deckId: deckId, editingCard: card) {
                                Task { await loadCards() }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                cardPendingDelete = card
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }

                            Button {
                                Task { await toggleSuspend(card) }
                            } label: {
                                Label(
                                    card.suspended ? "Unsuspend" : "Suspend",
                                    systemImage: card.suspended ? "play.circle" : "pause.circle"
                                )
                            }
                            .tint(card.suspended ? RemColor.good : RemColor.hard)
                        }
                    }
                } header: {
                    if snapshot.hasSubdecks {
                        Text("Cards in this deck (\(cards.count))")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .remReadableListMargins()
        .refreshable {
            if appState.needsReauth {
                appState.showToast("Session expired · open Settings to sign in again")
            } else if appState.isSyncPaused {
                await appState.refreshAccount(triggerSyncIfUnlocked: true)
            } else {
                await appState.syncNow(silent: true)
            }
            await appState.refreshAll()
            await loadCards()
        }
    }

    private func metadataSummaryRow(snapshot: DeckDetailSnapshot) -> some View {
        HStack(alignment: .center, spacing: 8) {
            deckIndicatorIcon(snapshot: snapshot)

            Text(snapshot.summaryMetadataText)
                .font(.footnote)
                .foregroundStyle(RemColor.muted)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private func studyActionButton(dueCount: UInt32, fullWidth: Bool) -> some View {
        let button = Button {
            appState.startStudy(deckId: deckId)
        } label: {
            HStack(spacing: fullWidth ? 8 : 5) {
                Image(systemName: "play.fill")
                    .font((fullWidth ? Font.footnote : Font.caption2).weight(.bold))
                Text("Study (\(dueCount))")
                    .font((fullWidth ? Font.body : Font.subheadline).weight(.semibold))
            }
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(minHeight: fullWidth ? 24 : nil)
        }
        .tint(RemColor.accent)
        .hoverEffect(.lift)
        .accessibilityIdentifier("deckDetail.studyButton")

        if fullWidth {
            if #available(iOS 26.0, *), !reduceTransparency {
                button
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
            } else {
                button
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
            }
        } else if #available(iOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private func breadcrumbBar(ancestors: [(path: String, label: String, deckId: String?)]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Array(ancestors.enumerated()), id: \.element.path) { idx, crumb in
                    if idx > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(RemColor.muted)
                    }
                    if let parentId = crumb.deckId, let onNavigateToDeck {
                        Button {
                            onNavigateToDeck(parentId)
                        } label: {
                            Text(crumb.label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RemColor.muted)
                                .lineLimit(1)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.borderless)
                        .hoverEffect(.highlight)
                    } else {
                        Text(crumb.label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RemColor.muted)
                            .lineLimit(1)
                            .padding(.vertical, 2)
                    }
                }
            }
            .padding(.vertical, 1)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func navigateToSubdeck(_ sub: DeckSummaryDto, using navigate: (String) -> Void) {
        let ancestorPaths = DeckTreeBuilder.ancestorPaths(sub.name)
        for path in ancestorPaths where appState.collapsedDeckPaths.contains(path) {
            appState.toggleDeckCollapse(path)
        }
        navigate(sub.id)
    }

    @ViewBuilder
    private func deckIndicatorIcon(snapshot: DeckDetailSnapshot) -> some View {
        if snapshot.hasSubdecks {
            Image(systemName: "folder")
                .font(.footnote.weight(.medium))
                .foregroundStyle(snapshot.deckSummary.map { Color(hexString: $0.color) } ?? RemColor.muted)
        } else if let colorHex = snapshot.deckSummary?.color {
            Circle()
                .fill(Color(hexString: colorHex))
                .frame(width: 9, height: 9)
        }
    }

    private func loadCards(expectedDeckId: String? = nil) async {
        let targetDeckId = expectedDeckId ?? deckId
        do {
            let loaded = try await appState.store.listCards(deckId: targetDeckId)
            guard !Task.isCancelled, targetDeckId == deckId else { return }
            self.cards = loaded
            self.hasLoadedCards = true
        } catch {
            guard !Task.isCancelled, targetDeckId == deckId else { return }
            appState.showToast(error.remDisplayMessage)
        }
    }

    private func toggleSuspend(_ card: CardDto) async {
        do {
            let nextSuspended = !card.suspended
            try await appState.store.updateCard(
                id: card.id,
                front: nil,
                back: nil,
                tags: nil,
                suspended: nextSuspended
            )
            await loadCards()
            await appState.refreshAll()
            appState.showToast(nextSuspended ? "Card suspended" : "Card unsuspended")
            Task { await appState.syncNow(silent: true) }
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
    }

    private func deleteCard(_ card: CardDto) async {
        do {
            try await appState.store.deleteCard(id: card.id)
            await loadCards()
            await appState.refreshAll()
            appState.showToast("Card deleted")
            Task { await appState.syncNow(silent: true) }
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
    }
}

struct CardBrowserRow: View {
    let card: CardDto
    var store: RemStore? = nil
    var searchQuery: String = ""
    let onTap: () -> Void

    private var previewAttributed: AttributedString {
        let terms = CardSearchResultMeta.searchTerms(from: searchQuery)
        if let ioPreview = ImageOcclusionParser.cardPreviewText(front: card.front, back: card.back) {
            return terms.isEmpty
                ? AttributedString(ioPreview)
                : CardSearchResultMeta.highlighted(ioPreview, terms: terms)
        }
        if let clozeIdx = card.clozeIndex, clozeIdx > 0 {
            let clozeResult = MarkdownBlockParser.clozeAwarePreview(
                card.front,
                activeClozeIndex: clozeIdx,
                maxLength: 110,
                searchTerms: terms
            )
            if !clozeResult.text.isEmpty {
                return clozeResult.attributed
            }
        }
        let plain = MarkdownBlockParser.plainTextPreview(card.front)
        let resolved = plain.isEmpty ? card.front : plain
        if terms.isEmpty {
            return AttributedString(resolved)
        }
        let snippet = CardSearchResultMeta.windowedSnippet(resolved, terms: terms, maxLength: 110)
        return CardSearchResultMeta.highlighted(snippet, terms: terms)
    }

    var body: some View {
        let occlusionBlock = ImageOcclusionParser.parseBlocks(card.front).first
        let badge = ImageOcclusionParser.badgeDescriptor(for: card)
        let rationaleMatch = CardSearchResultMeta.rationaleOnlyPreview(card: card, query: searchQuery)

        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                if let occlusionBlock {
                    OcclusionRowThumbnail(block: occlusionBlock, store: store)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text(previewAttributed)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(card.suspended ? RemColor.muted : RemColor.text)
                        .lineSpacing(1.5)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let rationaleMatch {
                        Text(rationaleMatch)
                            .font(.caption.italic())
                            .foregroundStyle(RemColor.muted)
                            .lineLimit(1)
                    }

                    HStack(spacing: 8) {
                        if let badge {
                            Text(badge.text)
                                .font(.caption2.weight(.bold).monospaced())
                                .foregroundStyle(badge.isEmphasized ? RemColor.accent : RemColor.muted)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(badge.isEmphasized ? RemColor.accentTint : RemColor.bgInset)
                                .clipShape(Capsule())
                        }
                        if rationaleMatch != nil {
                            RemPillBadge(text: "Rationale", tone: .neutral)
                        }
                        if let firstTag = card.tags.first {
                            Text("#\(firstTag)")
                                .font(.caption)
                                .foregroundStyle(RemColor.muted)
                                .lineLimit(1)
                        }
                        if !card.assetHashes.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "photo")
                                    .font(.caption2)
                                Text("\(card.assetHashes.count)")
                                    .font(.caption)
                            }
                            .foregroundStyle(RemColor.muted)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(card.assetHashes.count) \(card.assetHashes.count == 1 ? "image" : "images")")
                        }
                        Spacer(minLength: 4)
                        statusPill
                    }
                }
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityIdentifier("deckDetail.cardRow")
    }

    private var statusPill: some View {
        let nowMs = RemStore.nowMs()
        if card.suspended {
            return RemPillBadge(text: "Suspended", tone: .neutral)
        }
        if card.state == 1 || card.state == 3 {
            return RemPillBadge(text: "Learning", tone: .hard)
        }
        if card.due <= nowMs {
            return RemPillBadge(text: card.state == 0 ? "New" : "Due", tone: .accent)
        }
        let days = max(1, Int(round(Double(card.due - nowMs) / 86_400_000.0)))
        return RemPillBadge(text: "\(days)d", tone: .neutral)
    }
}

private struct DeckNavigationSubtitleModifier: ViewModifier {
    let subtitle: String?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), let subtitle {
            content.navigationSubtitle(subtitle)
        } else {
            content
        }
    }
}

private struct DeckDetailSearchableModifier: ViewModifier {
    let enabled: Bool
    @Binding var text: String
    @Binding var isPresented: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.searchable(
                text: $text,
                isPresented: $isPresented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Filter cards in deck"
            )
        } else {
            content
        }
    }
}
