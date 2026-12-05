import SwiftUI

struct DecksView: View {
    private enum PendingDeckDelete {
        case deck(id: String, copy: DeckDeleteCopy)
        case tree(path: String, copy: DeckDeleteCopy)

        var copy: DeckDeleteCopy {
            switch self {
            case .deck(_, let copy), .tree(_, let copy):
                return copy
            }
        }
    }

    @Bindable var appState: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var pendingDelete: PendingDeckDelete?
    @State private var splitVisibility: NavigationSplitViewVisibility = .all

    private var allDeckSummaries: [DeckSummaryDto] {
        appState.todaySummary?.decks ?? []
    }

    private var deckTreeRoots: [DeckTreeNode] {
        DeckTreeBuilder.build(from: allDeckSummaries)
    }

    private var validDeckIds: Set<String> {
        Set(allDeckSummaries.map(\.id))
    }

    private var resolvedSelectedDeckId: String? {
        if let selected = appState.selectedDeckIdInDecksTab, validDeckIds.contains(selected) {
            return selected
        }
        if let last = appState.compactDecksNavPath.last, validDeckIds.contains(last) {
            return last
        }
        return nil
    }

    private var sidebarSelectionBinding: Binding<String?> {
        Binding(
            get: { resolvedSelectedDeckId },
            set: { nextId in
                selectDeckInSplitView(nextId)
            }
        )
    }

    private func selectDeckInSplitView(_ deckId: String?) {
        appState.selectedDeckIdInDecksTab = deckId
        appState.activeDeckId = deckId
        if let deckId {
            if appState.compactDecksNavPath.last != deckId {
                appState.compactDecksNavPath = [deckId]
            }
        } else if !appState.compactDecksNavPath.isEmpty {
            appState.compactDecksNavPath = []
        }
    }

    private func toggleCollapse(_ path: String) {
        withAnimation(.easeOut(duration: 0.16)) {
            appState.toggleDeckCollapse(path)
        }
    }

    var body: some View {
        let roots = deckTreeRoots
        let showTreeGutter = roots.contains { !$0.children.isEmpty }
        let nodes = DeckTreeBuilder.flatten(
            roots,
            collapsed: appState.collapsedDeckPaths
        )

        Group {
            if horizontalSizeClass == .regular && !allDeckSummaries.isEmpty {
                regularSplitContent(nodes: nodes, showTreeGutter: showTreeGutter)
            } else {
                compactStackContent(nodes: nodes, showTreeGutter: showTreeGutter)
            }
        }
        .onChange(of: appState.compactDecksNavPath) { oldPath, newPath in
            if let topId = newPath.last {
                appState.activeDeckId = topId
                if appState.selectedDeckIdInDecksTab != topId {
                    appState.selectedDeckIdInDecksTab = topId
                }
            } else if !oldPath.isEmpty {
                if oldPath.last == appState.activeDeckId {
                    appState.activeDeckId = nil
                }
                if horizontalSizeClass == .compact {
                    appState.selectedDeckIdInDecksTab = nil
                }
            }
        }
        .onChange(of: appState.dataVersion) { _, _ in
            guard let decks = appState.todaySummary?.decks else { return }
            let validIds = Set(decks.map(\.id))
            if !appState.compactDecksNavPath.isEmpty {
                let pruned = appState.compactDecksNavPath.filter { validIds.contains($0) }
                if pruned.count != appState.compactDecksNavPath.count {
                    appState.compactDecksNavPath = pruned
                }
            }
            if let selected = appState.selectedDeckIdInDecksTab, !validIds.contains(selected) {
                appState.selectedDeckIdInDecksTab = nil
            }
        }
        .alert(
            pendingDelete?.copy.title ?? "Delete deck?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )
        ) {
            if let target = pendingDelete {
                Button(target.copy.confirmLabel, role: .destructive) {
                    pendingDelete = nil
                    Task {
                        switch target {
                        case .deck(let id, _):
                            await appState.deleteDeck(id: id)
                        case .tree(let path, _):
                            await appState.deleteDeckTree(path: path)
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDelete = nil
            }
        } message: {
            Text(pendingDelete?.copy.message ?? "This deletes the deck and all its cards locally and on synced devices.")
        }
    }

    // MARK: - iPad / Regular Two-Column Master-Detail

    private func regularSplitContent(nodes: [DeckTreeNode], showTreeGutter: Bool) -> some View {
        NavigationSplitView(columnVisibility: $splitVisibility) {
            List(selection: sidebarSelectionBinding) {
                Section {
                    ForEach(nodes) { node in
                        if let deck = node.deck {
                            let isCollapsed = appState.collapsedDeckPaths.contains(node.path)
                            let deleteCopy = DeckTreeBuilder.describeDelete(node: node)
                            HStack(spacing: 4) {
                                treeDisclosureGutter(
                                    node: node,
                                    showTreeGutter: showTreeGutter,
                                    isCollapsed: isCollapsed
                                )
                                DeckSummaryRow(
                                    deck: deck,
                                    showChevron: false,
                                    displayName: node.label,
                                    depth: 0,
                                    hasSubdecks: !node.children.isEmpty,
                                    subdeckCount: node.subdeckCount,
                                    dueOverride: node.dueCount,
                                    newDueOverride: node.newDueCount,
                                    totalOverride: node.totalCards,
                                    iconSlotWidth: showTreeGutter ? 16 : nil,
                                    compactSubtitle: true,
                                    isSelectedInSidebar: resolvedSelectedDeckId == deck.id
                                )
                            }
                            .padding(.leading, CGFloat(min(node.depth, 4)) * 16)
                            .tag(deck.id)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                if node.dueCount > 0 {
                                    Button {
                                        appState.startStudy(deckId: deck.id)
                                    } label: {
                                        Label("Study", systemImage: "play.fill")
                                    }
                                    .tint(RemColor.accent)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDelete = .deck(id: deck.id, copy: deleteCopy)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }

                                Button {
                                    appState.openEditDeck(deckId: deck.id)
                                } label: {
                                    Label("Options", systemImage: "slider.horizontal.3")
                                }
                                .tint(RemColor.accent)
                            }
                            .contextMenu {
                                if node.dueCount > 0 {
                                    Button {
                                        appState.startStudy(deckId: deck.id)
                                    } label: {
                                        Label("Study due cards (\(node.dueCount))", systemImage: "play.fill")
                                    }
                                }
                                Button {
                                    appState.openEditDeck(deckId: deck.id)
                                } label: {
                                    Label("Deck Options", systemImage: "slider.horizontal.3")
                                }
                                Button(role: .destructive) {
                                    pendingDelete = .deck(id: deck.id, copy: deleteCopy)
                                } label: {
                                    Label(
                                        node.children.isEmpty ? "Delete Deck" : "Delete Deck & Subdecks",
                                        systemImage: "trash"
                                    )
                                }
                            }
                        } else {
                            let deleteCopy = DeckTreeBuilder.describeDelete(node: node)
                            VirtualDeckFolderRow(
                                node: node,
                                isCollapsed: appState.collapsedDeckPaths.contains(node.path),
                                insetPadding: false
                            ) {
                                toggleCollapse(node.path)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDelete = .tree(path: node.path, copy: deleteCopy)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    pendingDelete = .tree(path: node.path, copy: deleteCopy)
                                } label: {
                                    Label("Delete Folder", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                actionsSection
            }
            .listStyle(.sidebar)
            .refreshable {
                await pullToRefresh()
            }
            .navigationTitle("Decks")
            .navigationBarTitleDisplayMode(.large)
            .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    addDeckMenu
                }
            }
        } detail: {
            NavigationStack {
                if let selectedId = resolvedSelectedDeckId {
                    DeckDetailView(
                        appState: appState,
                        deckId: selectedId,
                        isInSplitDetail: true
                    ) { targetId in
                        selectDeckInSplitView(targetId)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Select a Deck", systemImage: "rectangle.stack")
                    } description: {
                        Text("Choose a deck from the sidebar to browse cards or start studying.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RemColor.groupedBg)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            RemSettingsToolbarButton(appState: appState)
                        }
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .accessibilityIdentifier("decks.splitView")
    }

    // MARK: - iPhone / Compact & Empty State

    private func compactStackContent(nodes: [DeckTreeNode], showTreeGutter: Bool) -> some View {
        NavigationStack(path: $appState.compactDecksNavPath) {
            Group {
                if allDeckSummaries.isEmpty {
                    ContentUnavailableView {
                        Label("No Decks Yet", systemImage: "rectangle.stack")
                    } description: {
                        Text("Create a deck or import from Anki (.apkg) or a rem backup (.json).")
                    } actions: {
                        Button("New Deck") {
                            appState.showNewDeckSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(RemColor.accent)
                        .hoverEffect(.lift)

                        Menu {
                            Button {
                                appState.requestDeckImport(.apkg, afterDelayMs: 150)
                            } label: {
                                Label("Anki deck (.apkg)", systemImage: "tray.and.arrow.down")
                            }
                            Button {
                                appState.requestDeckImport(.backup, afterDelayMs: 150)
                            } label: {
                                Label("rem backup (.json)", systemImage: "square.and.arrow.down")
                            }
                        } label: {
                            Text(appState.isImporting ? "Importing…" : "Import Deck")
                        }
                        .buttonStyle(.bordered)
                        .tint(RemColor.accent)
                        .disabled(!appState.canRequestDeckImport)
                        .hoverEffect(.lift)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RemColor.groupedBg)
                } else {
                    List {
                        if !nodes.isEmpty {
                            Section {
                                ForEach(nodes) { node in
                                    if let deck = node.deck {
                                        let isCollapsed = appState.collapsedDeckPaths.contains(node.path)
                                        let deleteCopy = DeckTreeBuilder.describeDelete(node: node)
                                        HStack(spacing: 4) {
                                            treeDisclosureGutter(
                                                node: node,
                                                showTreeGutter: showTreeGutter,
                                                isCollapsed: isCollapsed
                                            )
                                            NavigationLink(value: deck.id) {
                                                DeckSummaryRow(
                                                    deck: deck,
                                                    showChevron: false,
                                                    displayName: node.label,
                                                    depth: 0,
                                                    hasSubdecks: !node.children.isEmpty,
                                                    subdeckCount: node.subdeckCount,
                                                    dueOverride: node.dueCount,
                                                    newDueOverride: node.newDueCount,
                                                    totalOverride: node.totalCards,
                                                    iconSlotWidth: showTreeGutter ? 16 : nil,
                                                    onStudy: node.dueCount > 0 ? {
                                                        appState.startStudy(deckId: deck.id)
                                                    } : nil
                                                )
                                            }
                                            .hoverEffect(.highlight)
                                        }
                                        .padding(.leading, CGFloat(min(node.depth, 4)) * 16)
                                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                            if node.dueCount > 0 {
                                                Button {
                                                    appState.startStudy(deckId: deck.id)
                                                } label: {
                                                    Label("Study", systemImage: "play.fill")
                                                }
                                                .tint(RemColor.accent)
                                            }
                                        }
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            Button(role: .destructive) {
                                                pendingDelete = .deck(id: deck.id, copy: deleteCopy)
                                            } label: {
                                                Label("Delete", systemImage: "trash")
                                            }

                                            Button {
                                                appState.openEditDeck(deckId: deck.id)
                                            } label: {
                                                Label("Edit", systemImage: "slider.horizontal.3")
                                            }
                                            .tint(RemColor.accent)
                                        }
                                        .contextMenu {
                                            if node.dueCount > 0 {
                                                Button {
                                                    appState.startStudy(deckId: deck.id)
                                                } label: {
                                                    Label("Study due cards (\(node.dueCount))", systemImage: "play.fill")
                                                }
                                            }
                                            Button {
                                                appState.openEditDeck(deckId: deck.id)
                                            } label: {
                                                Label("Deck Options", systemImage: "slider.horizontal.3")
                                            }
                                            Button(role: .destructive) {
                                                pendingDelete = .deck(id: deck.id, copy: deleteCopy)
                                            } label: {
                                                Label(
                                                    node.children.isEmpty ? "Delete Deck" : "Delete Deck & Subdecks",
                                                    systemImage: "trash"
                                                )
                                            }
                                        }
                                    } else {
                                        let deleteCopy = DeckTreeBuilder.describeDelete(node: node)
                                        VirtualDeckFolderRow(
                                            node: node,
                                            isCollapsed: appState.collapsedDeckPaths.contains(node.path),
                                            insetPadding: false
                                        ) {
                                            toggleCollapse(node.path)
                                        }
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            Button(role: .destructive) {
                                                pendingDelete = .tree(path: node.path, copy: deleteCopy)
                                            } label: {
                                                Label("Delete", systemImage: "trash")
                                            }
                                        }
                                        .contextMenu {
                                            Button(role: .destructive) {
                                                pendingDelete = .tree(path: node.path, copy: deleteCopy)
                                            } label: {
                                                Label("Delete Folder", systemImage: "trash")
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        actionsSection
                    }
                    .listStyle(.insetGrouped)
                    .remReadableListMargins()
                    .refreshable {
                        await pullToRefresh()
                    }
                }
            }
            .navigationTitle("Decks")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    addDeckMenu
                    RemSettingsToolbarButton(appState: appState)
                }
            }
            .navigationDestination(for: String.self) { deckId in
                DeckDetailView(appState: appState, deckId: deckId) { targetId in
                    if let existingIndex = appState.compactDecksNavPath.firstIndex(of: targetId) {
                        appState.compactDecksNavPath.removeSubrange((existingIndex + 1)..<appState.compactDecksNavPath.count)
                    } else {
                        appState.compactDecksNavPath.append(targetId)
                    }
                }
            }
        }
    }

    // MARK: - Shared Subviews

    @ViewBuilder
    private func treeDisclosureGutter(
        node: DeckTreeNode,
        showTreeGutter: Bool,
        isCollapsed: Bool
    ) -> some View {
        if showTreeGutter {
            if !node.children.isEmpty {
                Button {
                    toggleCollapse(node.path)
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 38)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(isCollapsed ? "Expand \(node.label)" : "Collapse \(node.label)")
            } else {
                Color.clear
                    .frame(width: 28, height: 1)
            }
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                appState.showNewDeckSheet = true
            } label: {
                Label("New Deck", systemImage: "plus")
                    .font(.body.weight(.medium))
                    .foregroundStyle(RemColor.accent)
            }
            .hoverEffect(.highlight)

            Menu {
                Button {
                    appState.requestDeckImport(.apkg, afterDelayMs: 150)
                } label: {
                    Label("Anki deck (.apkg)", systemImage: "tray.and.arrow.down")
                }
                Button {
                    appState.requestDeckImport(.backup, afterDelayMs: 150)
                } label: {
                    Label("rem backup (.json)", systemImage: "square.and.arrow.down")
                }
            } label: {
                HStack(spacing: 10) {
                    Label(
                        appState.isImporting ? "Importing Deck…" : "Import from Anki or JSON",
                        systemImage: "square.and.arrow.down"
                    )
                    .font(.body.weight(.medium))
                    .foregroundStyle(appState.isImporting ? RemColor.muted : RemColor.accent)
                    Spacer()
                    if appState.isImporting {
                        ProgressView().controlSize(.small)
                    }
                }
                .contentShape(Rectangle())
            }
            .disabled(!appState.canRequestDeckImport)
            .hoverEffect(.highlight)
        }
    }

    private var addDeckMenu: some View {
        Menu {
            Button {
                appState.openQuickCapture()
            } label: {
                Label("New Card", systemImage: "square.and.pencil")
            }

            Button {
                appState.showNewDeckSheet = true
            } label: {
                Label("New Deck", systemImage: "folder.badge.plus")
            }

            Divider()

            Menu {
                Button {
                    appState.requestDeckImport(.apkg, afterDelayMs: 150)
                } label: {
                    Label("Anki deck (.apkg)", systemImage: "tray.and.arrow.down")
                }
                Button {
                    appState.requestDeckImport(.backup, afterDelayMs: 150)
                } label: {
                    Label("rem backup (.json)", systemImage: "square.and.arrow.down")
                }
            } label: {
                Label("Import Anki / JSON", systemImage: "square.and.arrow.down")
            }
            .disabled(!appState.canRequestDeckImport)
        } label: {
            Image(systemName: "plus")
        }
        .tint(.primary)
        .accessibilityLabel("New card, deck, or import")
    }

    private func pullToRefresh() async {
        if appState.needsReauth {
            appState.showToast("Session expired · open Settings to sign in again")
        } else if appState.isSyncPaused {
            await appState.refreshAccount(triggerSyncIfUnlocked: true)
        } else {
            await appState.syncNow(silent: true)
        }
        await appState.refreshAll()
    }
}
