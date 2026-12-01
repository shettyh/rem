import SwiftUI

struct DeckDetailView: View {
    @Bindable var appState: AppState
    let deckId: String
    var onNavigateToDeck: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var cards: [CardDto] = []
    @State private var hasLoadedCards: Bool = false
    @State private var loadedDeckId: String?
    @State private var searchText: String = ""
    @State private var selectedTag: String = "All"
    @State private var showCustomStudy: Bool = false
    @State private var pendingCustomStudy: CustomStudySpec?
    @State private var showDeleteConfirm: Bool = false
    @State private var cardPendingDelete: CardDto?
    @State private var showAddSubdeckAlert: Bool = false
    @State private var newSubdeckName: String = ""
    @State private var containerWidth: CGFloat = 0

    private var allSummaries: [DeckSummaryDto] {
        appState.todaySummary?.decks ?? []
    }

    private var deckSummary: DeckSummaryDto? {
        allSummaries.first { $0.id == deckId }
    }

    private var treeNode: DeckTreeNode? {
        let roots = DeckTreeBuilder.build(from: allSummaries)
        return DeckTreeBuilder.findNode(deckId: deckId, in: roots)
    }

    private var directSubdecks: [DeckTreeBuilder.NavigableSubdeck] {
        guard let node = treeNode else { return [] }
        return DeckTreeBuilder.navigableChildren(of: node)
    }

    private var ancestors: [(path: String, label: String, deckId: String?)] {
        guard let name = deckSummary?.name else { return [] }
        let byName = Dictionary(
            allSummaries.map { ($0.name, $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        return DeckTreeBuilder.ancestorPaths(name).map { path in
            (path: path, label: DeckTreeBuilder.leafName(path), deckId: byName[path])
        }
    }

    private var leafTitle: String {
        DeckTreeBuilder.leafName(deckSummary?.name ?? "Deck")
    }

    private var hasSubdecks: Bool {
        !directSubdecks.isEmpty
    }

    private var deleteCopy: DeckDeleteCopy {
        if let node = treeNode {
            return DeckTreeBuilder.describeDelete(node: node)
        }
        return DeckTreeBuilder.describeDelete(
            deckId: deckId,
            deckName: deckSummary?.name ?? "Deck",
            allSummaries: allSummaries
        )
    }

    private var rolledUpDueCount: UInt32 {
        treeNode?.dueCount ?? deckSummary?.dueCount ?? 0
    }

    private var rolledUpNewDueCount: UInt32 {
        treeNode?.newDueCount ?? deckSummary?.newDueCount ?? 0
    }

    private var rolledUpTotalCards: Int {
        if let node = treeNode {
            let directDelta = hasLoadedCards
                ? cards.count - Int(deckSummary?.totalCards ?? 0)
                : 0
            return max(0, Int(node.totalCards) + directDelta)
        }
        return hasLoadedCards ? cards.count : Int(deckSummary?.totalCards ?? 0)
    }

    private var allTags: [String] {
        var set = Set<String>()
        for card in cards {
            for tag in card.tags { set.insert(tag) }
        }
        return ["All"] + set.sorted()
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredCards: [CardDto] {
        cards.filter { card in
            let matchesTag = selectedTag == "All" || card.tags.contains(selectedTag)
            let matchesQuery = CardSearchResultMeta.matchesInDeckFilter(card: card, query: trimmedSearchText)
            return matchesTag && matchesQuery
        }
    }

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var summaryMetadataText: String {
        let total = rolledUpTotalCards
        let cardLabel = "\(total) \(total == 1 ? "card" : "cards")"
        let newPart = rolledUpNewDueCount > 0 ? " · \(rolledUpNewDueCount) new" : ""
        let duePart = rolledUpDueCount > 0 ? " · \(rolledUpDueCount) due" : (total == 0 ? "" : " · All caught up")
        return "\(cardLabel)\(duePart)\(newPart)"
    }

    private var usesNativeSubtitle: Bool {
        if #available(iOS 26.0, *) {
            return true
        }
        return false
    }

    private var showStudyInToolbar: Bool {
        !isRegularWidth || containerWidth >= 960
    }

    private var showStudyInHeader: Bool {
        !showStudyInToolbar && deckSummary != nil && rolledUpDueCount > 0
    }

    private var shouldShowListHeaderSection: Bool {
        if !ancestors.isEmpty || allTags.count > 1 || showStudyInHeader {
            return true
        }
        return !usesNativeSubtitle && deckSummary != nil
    }

    private var isDeckUnavailable: Bool {
        deckSummary == nil && appState.todaySummary != nil
    }

    var body: some View {
        Group {
            if isDeckUnavailable {
                ContentUnavailableView {
                    Label("Deck unavailable", systemImage: "rectangle.stack")
                } description: {
                    Text("This deck is no longer available. Choose another deck to continue.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RemColor.groupedBg)
            } else {
                deckListContent
            }
        }
        .onGeometryChange(for: Int.self) { proxy in
            Int(proxy.size.width.rounded())
        } action: { width in
            let next = CGFloat(width)
            if containerWidth != next {
                containerWidth = next
            }
        }
        .navigationTitle(leafTitle)
        .navigationBarTitleDisplayMode(isRegularWidth ? .inline : .large)
        .modifier(DeckNavigationSubtitleModifier(subtitle: deckSummary != nil ? summaryMetadataText : nil))
        .searchable(text: $searchText, prompt: "Filter cards in deck")
        .modifier(DeckSearchToolbarBehaviorModifier(minimizeInToolbar: isRegularWidth))
        .toolbar {
            if showStudyInToolbar, deckSummary != nil, rolledUpDueCount > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    studyToolbarButton
                }
            }

            if #available(iOS 26.0, *), showStudyInToolbar, deckSummary != nil, rolledUpDueCount > 0 {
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
                .accessibilityLabel("New card")
                .accessibilityIdentifier("deckDetail.newCardButton")
                .disabled(isDeckUnavailable)

                Menu {
                    Button {
                        newSubdeckName = ""
                        showAddSubdeckAlert = true
                    } label: {
                        Label("New subdeck", systemImage: "folder.badge.plus")
                    }

                    Button {
                        showCustomStudy = true
                    } label: {
                        Label("Custom study", systemImage: "sparkles")
                    }

                    Button {
                        appState.openEditDeck(deckId: deckId) {
                            dismiss()
                        }
                    } label: {
                        Label("Edit deck", systemImage: "slider.horizontal.3")
                    }

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label(
                            hasSubdecks ? "Delete deck & subdecks" : "Delete deck",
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
                .accessibilityLabel("Deck actions")
                .accessibilityIdentifier("deckDetail.actionsMenu")
                .disabled(isDeckUnavailable)
            }
        }
        .alert("New subdeck", isPresented: $showAddSubdeckAlert) {
            TextField("Subdeck name", text: $newSubdeckName)
            Button("Create") {
                let child = newSubdeckName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !child.isEmpty, let parentName = deckSummary?.name else { return }
                let color = deckSummary?.color ?? RemColor.deckPalette[0]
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
            Text("Creates a subdeck inside \"\(leafTitle)\".")
        }
        .onChange(of: deckSummary?.id) { _, newValue in
            if newValue == nil && appState.todaySummary != nil {
                dismiss()
            }
        }
        .task(id: deckId) {
            if loadedDeckId != deckId {
                loadedDeckId = deckId
                cards = []
                hasLoadedCards = false
                selectedTag = "All"
                searchText = ""
            }
            if deckSummary == nil && appState.todaySummary != nil {
                dismiss()
                return
            }
            appState.activeDeckId = deckId
            await loadCards()
        }
        .onChange(of: appState.dataVersion) { _, _ in
            guard deckSummary != nil else { return }
            Task { await loadCards() }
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
            CustomStudySheet(deckName: deckSummary?.name ?? "Deck") { spec in
                pendingCustomStudy = spec
            }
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
    private var deckListContent: some View {
        List {
            if shouldShowListHeaderSection {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        if showStudyInHeader {
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if !ancestors.isEmpty {
                                        breadcrumbBar
                                    }
                                    if deckSummary != nil {
                                        HStack(alignment: .center, spacing: 8) {
                                            deckIndicatorIcon

                                            Text(summaryMetadataText)
                                                .font(.footnote)
                                                .foregroundStyle(RemColor.muted)
                                                .lineLimit(1)
                                        }
                                    }
                                }

                                Spacer(minLength: 8)

                                studyToolbarButton
                            }
                        } else {
                            if !ancestors.isEmpty {
                                breadcrumbBar
                            }

                            if !usesNativeSubtitle, deckSummary != nil {
                                HStack(alignment: .center, spacing: 8) {
                                    deckIndicatorIcon

                                    Text(summaryMetadataText)
                                        .font(.footnote)
                                        .foregroundStyle(RemColor.muted)
                                }
                            }
                        }

                        if allTags.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(allTags, id: \.self) { tag in
                                        let active = selectedTag == tag
                                        Button {
                                            selectedTag = tag
                                        } label: {
                                            Text(tag == "All" ? "All" : "#\(tag)")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(active ? RemColor.bg : RemColor.muted)
                                                .padding(.horizontal, 11)
                                                .padding(.vertical, 6)
                                                .background(active ? RemColor.text : RemColor.surface)
                                                .clipShape(Capsule())
                                                .overlay(
                                                    Capsule().strokeBorder(
                                                        active ? RemColor.text : RemColor.border.opacity(0.85),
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
                    .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 6, trailing: 4))
                    .listRowBackground(Color.clear)
                }
            }

            if !directSubdecks.isEmpty {
                let subdecksHaveNested = directSubdecks.contains { !$0.node.children.isEmpty }
                Section("Subdecks (\(directSubdecks.count))") {
                    ForEach(directSubdecks) { entry in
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
                                        iconSlotWidth: subdecksHaveNested ? 16 : nil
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
                                Label("Edit deck", systemImage: "slider.horizontal.3")
                            }
                        }
                    }
                }
                .listRowBackground(RemColor.surface)
                .listRowSeparatorTint(RemColor.border)
            }

            if filteredCards.isEmpty {
                Section {
                    Group {
                        if !trimmedSearchText.isEmpty {
                            ContentUnavailableView.search(text: trimmedSearchText)
                        } else if cards.isEmpty && hasSubdecks {
                            HStack(spacing: 12) {
                                Text(
                                    rolledUpTotalCards > 0
                                        ? "All \(rolledUpTotalCards) \(rolledUpTotalCards == 1 ? "card lives" : "cards live") in the subdecks above."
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
                                Label("No cards in this deck", systemImage: "rectangle.on.rectangle")
                            } description: {
                                Text(
                                    isRegularWidth
                                        ? "Add your first card below, use the compose button above, or press ⌘N."
                                        : "Add your first card below or use the compose button above."
                                )
                            } actions: {
                                Button("New card") {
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
                                Label("No matching cards", systemImage: "tag")
                            } description: {
                                Text("Try clearing your tag filter.")
                            } actions: {
                                Button("Show all") {
                                    selectedTag = "All"
                                }
                                .buttonStyle(.bordered)
                                .hoverEffect(.highlight)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, cards.isEmpty && hasSubdecks && searchText.isEmpty ? 2 : 12)
                }
                .listRowBackground(RemColor.surface)
            } else {
                Section {
                    ForEach(filteredCards, id: \.id) { card in
                        CardBrowserRow(card: card, store: appState.store, searchQuery: trimmedSearchText) {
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
                    if hasSubdecks {
                        Text("Cards in this deck (\(cards.count))")
                    }
                }
                .listRowBackground(RemColor.surface)
                .listRowSeparatorTint(RemColor.border)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(RemColor.groupedBg)
        .remReadableListMargins()
    }

    @ViewBuilder
    private var studyToolbarButton: some View {
        let button = Button {
            appState.startStudy(deckId: deckId)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "play.fill")
                    .font(.caption2.weight(.bold))
                Text("Study (\(rolledUpDueCount))")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .tint(RemColor.accent)
        .accessibilityIdentifier("deckDetail.studyButton")

        if #available(iOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Array(ancestors.enumerated()), id: \.element.path) { idx, crumb in
                    if idx > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(RemColor.faint)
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
    private var deckIndicatorIcon: some View {
        if hasSubdecks {
            Image(systemName: "folder")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(deckSummary.map { Color(hexString: $0.color) } ?? RemColor.muted)
        } else if let colorHex = deckSummary?.color {
            Circle()
                .fill(Color(hexString: colorHex))
                .frame(width: 9, height: 9)
        }
    }

    private func loadCards() async {
        do {
            self.cards = try await appState.store.listCards(deckId: deckId)
            self.hasLoadedCards = true
        } catch {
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

private struct DeckSearchToolbarBehaviorModifier: ViewModifier {
    let minimizeInToolbar: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.searchToolbarBehavior(minimizeInToolbar ? .minimize : .automatic)
        } else {
            content
        }
    }
}
