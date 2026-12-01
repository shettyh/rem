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

    private var allDeckSummaries: [DeckSummaryDto] {
        appState.todaySummary?.decks ?? []
    }

    private var deckTreeRoots: [DeckTreeNode] {
        DeckTreeBuilder.build(from: allDeckSummaries)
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
        NavigationStack(path: $appState.compactDecksNavPath) {
            Group {
                if allDeckSummaries.isEmpty {
                    ContentUnavailableView {
                        Label("No decks yet", systemImage: "rectangle.stack")
                    } description: {
                        Text("Create a deck or import from Anki (.apkg) or a rem backup (.json).")
                    } actions: {
                        Button("Create new deck") {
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
                            Text(appState.isImporting ? "Importing…" : "Import deck")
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
                                            if showTreeGutter {
                                                if !node.children.isEmpty {
                                                    Button {
                                                        toggleCollapse(node.path)
                                                    } label: {
                                                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                                            .font(.system(size: 11, weight: .semibold))
                                                            .foregroundStyle(RemColor.faint)
                                                            .frame(width: 24, height: 32)
                                                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                                    }
                                                    .buttonStyle(.plain)
                                                    .hoverEffect(.highlight)
                                                    .accessibilityLabel(isCollapsed ? "Expand \(node.label)" : "Collapse \(node.label)")
                                                } else {
                                                    Color.clear
                                                        .frame(width: 24, height: 1)
                                                }
                                            }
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
                                                    iconSlotWidth: showTreeGutter ? 16 : nil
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
                                            Button {
                                                appState.openEditDeck(deckId: deck.id)
                                            } label: {
                                                Label("Edit deck", systemImage: "slider.horizontal.3")
                                            }
                                            Button(role: .destructive) {
                                                pendingDelete = .deck(id: deck.id, copy: deleteCopy)
                                            } label: {
                                                Label(
                                                    node.children.isEmpty ? "Delete deck" : "Delete deck & subdecks",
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
                                                Label("Delete folder", systemImage: "trash")
                                            }
                                        }
                                    }
                                }
                            }
                            .listRowBackground(RemColor.surface)
                            .listRowSeparatorTint(RemColor.border)
                        }

                        Section {
                            Button {
                                appState.showNewDeckSheet = true
                            } label: {
                                Label("Create new deck", systemImage: "plus")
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
                                    Image(systemName: "square.and.arrow.down")
                                        .foregroundStyle(appState.isImporting ? RemColor.muted : RemColor.accent)
                                    Text(appState.isImporting ? "Importing deck…" : "Import from Anki or JSON")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(appState.isImporting ? RemColor.muted : RemColor.text)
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
                        .listRowBackground(RemColor.surface)
                        .listRowSeparatorTint(RemColor.border)
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .background(RemColor.groupedBg)
                    .remReadableListMargins()
                }
            }
            .navigationTitle("Decks")
            .navigationBarTitleDisplayMode(horizontalSizeClass == .regular ? .inline : .large)
            .onChange(of: appState.compactDecksNavPath) { oldPath, newPath in
                if let topId = newPath.last {
                    appState.activeDeckId = topId
                } else if !oldPath.isEmpty {
                    appState.activeDeckId = nil
                    if case .deck = appState.sidebarSelection {
                        appState.sidebarSelection = .today
                    }
                }
            }
            .onChange(of: appState.dataVersion) { _, _ in
                guard !appState.compactDecksNavPath.isEmpty, let decks = appState.todaySummary?.decks else { return }
                let validIds = Set(decks.map(\.id))
                let pruned = appState.compactDecksNavPath.filter { validIds.contains($0) }
                if pruned.count != appState.compactDecksNavPath.count {
                    appState.compactDecksNavPath = pruned
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            appState.showNewDeckSheet = true
                        } label: {
                            Label("New Deck", systemImage: "folder.badge.plus")
                        }

                        Button {
                            appState.openQuickCapture()
                        } label: {
                            Label("New Card", systemImage: "square.and.pencil")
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
                    .accessibilityLabel("New deck, card, or import")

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
    }
}
