import SwiftUI

struct TodayView: View {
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
    @Environment(\.colorScheme) private var colorScheme
    @State private var navPath: [String] = []
    @State private var pendingDelete: PendingDeckDelete?

    var body: some View {
        NavigationStack(path: $navPath) {
            todayScrollContent
                .onChange(of: navPath) { oldPath, newPath in
                    if let topId = newPath.last {
                        appState.activeDeckId = topId
                    } else if !oldPath.isEmpty, oldPath.last == appState.activeDeckId {
                        appState.activeDeckId = nil
                    }
                }
                .onChange(of: appState.dataVersion) { _, _ in
                    guard !navPath.isEmpty, let decks = appState.todaySummary?.decks else { return }
                    let validIds = Set(decks.map(\.id))
                    let pruned = navPath.filter { validIds.contains($0) }
                    if pruned.count != navPath.count {
                        navPath = pruned
                    }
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

    private var todayScrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(formattedDate)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(RemColor.text)
                        Text(subtitleText)
                            .font(.footnote)
                            .foregroundStyle(RemColor.muted)
                    }
                    Spacer(minLength: 8)
                    SyncStatusChip(appState: appState)
                }
                .padding(.horizontal, 2)

                heroSection

                decksSection
            }
            .padding(.top, 4)
            .padding(.bottom, 28)
            .remReadableMeasure(RemLayout.contentMeasure)
            .padding(.horizontal, horizontalSizeClass == .regular ? 24 : 18)
        }
        .background(RemColor.groupedBg.ignoresSafeArea())
        .refreshable {
            if appState.needsReauth {
                appState.showToast("Session expired · open Settings to sign in again")
            } else if appState.isSyncPaused {
                await appState.refreshAccount(triggerSyncIfUnlocked: true)
            } else {
                await appState.syncNow(silent: true)
            }
            await appState.refreshAll()
        }
        .navigationTitle("Today")
        .navigationBarTitleDisplayMode(horizontalSizeClass == .regular ? .inline : .large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        appState.openQuickCapture()
                    } label: {
                        Label("New Card", systemImage: "square.and.pencil")
                    }
                    .accessibilityIdentifier("today.menu.newCard")

                    Button {
                        appState.showNewDeckSheet = true
                    } label: {
                        Label("New Deck", systemImage: "folder.badge.plus")
                    }
                    .accessibilityIdentifier("today.menu.newDeck")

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
                .accessibilityLabel("New card, deck, or import")
                .accessibilityIdentifier("today.addMenu")

                RemSettingsToolbarButton(appState: appState)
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

    @ViewBuilder
    private var heroSection: some View {
        let summary = appState.todaySummary
        let totalDue = summary?.totalDue ?? 0
        let isRegular = horizontalSizeClass == .regular

        if appState.decks.isEmpty {
            RemCardSurface(padding: 20) {
                VStack(spacing: 10) {
                    Text("No decks yet")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(RemColor.text)
                    Text("Create your first deck, import from Anki or JSON, or connect rem Cloud in Settings.")
                        .font(.system(size: 13))
                        .foregroundStyle(RemColor.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: isRegular ? 420 : .infinity)

                    Button {
                        appState.showNewDeckSheet = true
                    } label: {
                        Text("Create first deck")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(RemColor.accent)
                    .frame(maxWidth: isRegular ? 300 : .infinity)
                    .hoverEffect(.lift)
                    .padding(.top, 4)
                    .accessibilityIdentifier("today.createFirstDeckButton")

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
                        HStack(spacing: 6) {
                            Text(appState.isImporting ? "Importing…" : "Import from Anki or JSON")
                                .fontWeight(.semibold)
                            if !appState.isImporting {
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .opacity(0.7)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(RemColor.accent)
                    .disabled(!appState.canRequestDeckImport)
                    .frame(maxWidth: isRegular ? 300 : .infinity)
                    .hoverEffect(.lift)
                }
                .frame(maxWidth: .infinity)
            }
        } else if totalDue == 0 {
            RemCardSurface(padding: 22) {
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(RemColor.goodBg)
                            .frame(width: 44, height: 44)
                        Image(systemName: "checkmark")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(RemColor.good)
                    }
                    Text("All caught up for today")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(RemColor.text)

                    if let summary, summary.reviewedToday > 0 {
                        let recallText = summary.recallTodayPercent.map { " · \($0)% recall" } ?? ""
                        let streakText = summary.currentStreakDays > 0 ? " · \(summary.currentStreakDays)d streak" : ""
                        Text("\(summary.reviewedToday) reviewed today\(recallText)\(streakText)")
                            .font(.system(size: 13))
                            .foregroundStyle(RemColor.muted)
                    } else {
                        Text(
                            isRegular
                                ? "Use the toolbar or press ⌘N anytime to capture a new card."
                                : "Use the + button in the toolbar to capture a new card."
                        )
                        .font(.system(size: 13))
                        .foregroundStyle(RemColor.muted)
                        .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        } else if let summary {
            RemCardSurface(padding: 18) {
                if isRegular {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 16) {
                            dueSummaryHeader(summary: summary, inlineStreak: true)
                            Spacer(minLength: 12)
                            startReviewButton(fullWidth: false)
                        }

                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .center) {
                                dueSummaryHeader(summary: summary, inlineStreak: false)
                                Spacer()
                                if summary.currentStreakDays > 0 {
                                    RemPillBadge(text: "\(summary.currentStreakDays)d streak", tone: .neutral)
                                }
                            }
                            startReviewButton(fullWidth: true)
                                .frame(maxWidth: 300)
                        }
                    }
                } else {
                    VStack(spacing: 14) {
                        HStack(alignment: .center) {
                            dueSummaryHeader(summary: summary, inlineStreak: false)
                            Spacer()
                            if summary.currentStreakDays > 0 {
                                RemPillBadge(text: "\(summary.currentStreakDays)d streak", tone: .neutral)
                            }
                        }

                        startReviewButton(fullWidth: true)
                    }
                }
            }
        }
    }

    private func dueSummaryHeader(summary: TodaySummaryDto, inlineStreak: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("\(summary.totalDue)")
                .font(.system(size: 40, weight: .bold).monospacedDigit())
                .tracking(-1.4)
                .foregroundStyle(RemColor.text)
                .contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(summary.totalDue == 1 ? "card due" : "cards due")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(RemColor.text)
                    if inlineStreak && summary.currentStreakDays > 0 {
                        RemPillBadge(text: "\(summary.currentStreakDays)d streak", tone: .neutral)
                    }
                }
                Text("\(summary.newDue) new · \(summary.reviewDue) review · ~\(summary.estimatedMinutes) min")
                    .font(.system(size: 12))
                    .foregroundStyle(RemColor.muted)
            }
        }
    }

    private func startReviewButton(fullWidth: Bool) -> some View {
        Button {
            appState.startStudy(deckId: nil)
        } label: {
            HStack(spacing: 8) {
                Text("Start review")
                    .fontWeight(.semibold)
                Image(systemName: "arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .opacity(0.85)
            }
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, fullWidth ? 0 : 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(RemColor.accent)
        .hoverEffect(.lift)
        .accessibilityIdentifier("today.startReviewButton")
    }

    @ViewBuilder
    private var decksSection: some View {
        let deckSummaries = appState.todaySummary?.decks ?? []
        let roots = DeckTreeBuilder.build(from: deckSummaries)
        let showTreeGutter = roots.contains { !$0.children.isEmpty }
        let treeNodes = DeckTreeBuilder.flatten(
            roots,
            collapsed: appState.collapsedDeckPaths
        )
        if !treeNodes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Your Decks")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(RemColor.muted)
                    Spacer()
                    Text("\(deckSummaries.count) \(deckSummaries.count == 1 ? "deck" : "decks")")
                        .font(.footnote)
                        .foregroundStyle(RemColor.faint)
                }
                .padding(.horizontal, 4)
                .padding(.top, 4)

                let firstId = treeNodes.first?.id
                let lastId = treeNodes.last?.id
                LazyVStack(spacing: 0) {
                    ForEach(treeNodes) { node in
                        let isFirst = node.id == firstId
                        let isLast = node.id == lastId
                        VStack(spacing: 0) {
                            if let deck = node.deck {
                                let isCollapsed = appState.collapsedDeckPaths.contains(node.path)
                                HStack(spacing: 4) {
                                    if showTreeGutter {
                                        if !node.children.isEmpty {
                                            Button {
                                                toggleCollapse(node.path)
                                            } label: {
                                                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(RemColor.faint)
                                                    .frame(width: 24, height: 36)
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
                                            displayName: node.label,
                                            depth: 0,
                                            hasSubdecks: !node.children.isEmpty,
                                            subdeckCount: node.subdeckCount,
                                            dueOverride: node.dueCount,
                                            newDueOverride: node.newDueCount,
                                            totalOverride: node.totalCards,
                                            leadingInset: showTreeGutter ? 0 : 16,
                                            iconSlotWidth: showTreeGutter ? 16 : nil,
                                            onStudy: node.dueCount > 0 ? {
                                                appState.startStudy(deckId: deck.id)
                                            } : nil
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .hoverEffect(.highlight)
                                }
                                .padding(.leading, showTreeGutter ? CGFloat(min(node.depth, 4)) * 16 + 10 : 0)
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
                                        Label("Edit deck", systemImage: "slider.horizontal.3")
                                    }
                                    Button(role: .destructive) {
                                        pendingDelete = .deck(id: deck.id, copy: DeckTreeBuilder.describeDelete(node: node))
                                    } label: {
                                        Label(
                                            node.children.isEmpty ? "Delete deck" : "Delete deck & subdecks",
                                            systemImage: "trash"
                                        )
                                    }
                                }
                            } else {
                                VirtualDeckFolderRow(
                                    node: node,
                                    isCollapsed: appState.collapsedDeckPaths.contains(node.path)
                                ) {
                                    toggleCollapse(node.path)
                                }
                                .contextMenu {
                                    Button(role: .destructive) {
                                        pendingDelete = .tree(path: node.path, copy: DeckTreeBuilder.describeDelete(node: node))
                                    } label: {
                                        Label("Delete folder", systemImage: "trash")
                                    }
                                }
                            }

                            if !isLast {
                                Divider()
                                    .overlay(RemColor.border.opacity(0.65))
                                    .padding(.leading, showTreeGutter ? 46 : 32)
                            }
                        }
                        .background(
                            TodayDeckCardRowBackground(
                                isFirst: isFirst,
                                isLast: isLast,
                                colorScheme: colorScheme
                            )
                        )
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: isFirst ? RemRadius.lg : 0,
                                bottomLeadingRadius: isLast ? RemRadius.lg : 0,
                                bottomTrailingRadius: isLast ? RemRadius.lg : 0,
                                topTrailingRadius: isFirst ? RemRadius.lg : 0,
                                style: .continuous
                            )
                        )
                    }
                }
            }
        }
    }

    private func toggleCollapse(_ path: String) {
        withAnimation(.easeOut(duration: 0.16)) {
            appState.toggleDeckCollapse(path)
        }
    }

    private var subtitleText: String {
        let deckCount = appState.decks.count
        if deckCount == 0 {
            return "Ready when you are"
        }
        let due = appState.todaySummary?.totalDue ?? 0
        if due == 0 {
            return "All caught up across \(deckCount) \(deckCount == 1 ? "deck" : "decks")"
        }
        return "\(due) \(due == 1 ? "card" : "cards") due across \(deckCount) \(deckCount == 1 ? "deck" : "decks")"
    }

    private var formattedDate: String {
        Date.now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}

struct DeckSummaryRow: View {
    let deck: DeckSummaryDto
    var showChevron: Bool = true
    var insetPadding: Bool? = nil
    var displayName: String? = nil
    var highlightedName: AttributedString? = nil
    var depth: Int = 0
    var hasSubdecks: Bool = false
    var subdeckCount: Int = 0
    var dueOverride: UInt32? = nil
    var newDueOverride: UInt32? = nil
    var totalOverride: UInt32? = nil
    var leadingInset: CGFloat? = nil
    var iconSlotWidth: CGFloat? = nil
    var titleLineLimit: Int = 2
    var onStudy: (() -> Void)? = nil

    private var effectiveName: String { displayName ?? deck.name }
    private var effectiveDue: UInt32 { dueOverride ?? deck.dueCount }
    private var effectiveNewDue: UInt32 { newDueOverride ?? deck.newDueCount }
    private var effectiveTotal: UInt32 { totalOverride ?? deck.totalCards }
    private var useInsetPadding: Bool { insetPadding ?? showChevron }

    var body: some View {
        HStack(spacing: 8) {
            if depth > 0 {
                Color.clear
                    .frame(width: CGFloat(min(depth, 4)) * 16, height: 1)
            }

            if hasSubdecks {
                Image(systemName: "folder")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(hexString: deck.color))
                    .frame(width: iconSlotWidth ?? 16, alignment: .center)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(Color(hexString: deck.color))
                    .frame(width: 8, height: 8)
                    .frame(width: iconSlotWidth, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 3) {
                Group {
                    if let highlightedName {
                        Text(highlightedName)
                    } else {
                        Text(effectiveName)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RemColor.text)
                .lineLimit(titleLineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(RemColor.muted)
            }

            Spacer()

            HStack(spacing: 8) {
                if let onStudy, effectiveDue > 0 {
                    Button(action: onStudy) {
                        statusPill
                    }
                    .buttonStyle(.plain)
                    .contentShape(Capsule())
                    .hoverEffect(.lift)
                    .accessibilityLabel("Study \(effectiveDue) due in \(effectiveName)")
                } else {
                    statusPill
                }
                if showChevron {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RemColor.faint)
                }
            }
        }
        .padding(.leading, leadingInset ?? (useInsetPadding ? 14 : 0))
        .padding(.trailing, useInsetPadding ? 14 : 0)
        .padding(.vertical, useInsetPadding ? 13 : 4)
        .contentShape(Rectangle())
    }

    private var subtitleText: String {
        let countLabel = "\(effectiveTotal) \(effectiveTotal == 1 ? "card" : "cards")"
        var parts: [String] = []
        if subdeckCount > 0 {
            parts.append("\(subdeckCount) \(subdeckCount == 1 ? "subdeck" : "subdecks")")
        }
        parts.append(countLabel)
        if effectiveNewDue > 0 {
            parts.append("\(effectiveNewDue) new")
        }
        return parts.joined(separator: " · ")
    }

    private var statusPill: some View {
        if effectiveDue > 0 {
            return RemPillBadge(text: "\(effectiveDue) due", tone: .accent)
        }
        if effectiveTotal > 0 {
            return RemPillBadge(text: "✓ Done", tone: .good)
        }
        return RemPillBadge(text: "Empty", tone: .neutral)
    }
}

struct VirtualDeckFolderRow: View {
    let node: DeckTreeNode
    let isCollapsed: Bool
    var insetPadding: Bool = true
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(RemColor.faint)
                    .frame(width: 24, height: 32)

                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(RemColor.muted)
                        .frame(width: 16, alignment: .center)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(node.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RemColor.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        let countLabel = "\(node.totalCards) \(node.totalCards == 1 ? "card" : "cards")"
                        let newPart = node.newDueCount > 0 ? " · \(node.newDueCount) new" : ""
                        Text("\(countLabel)\(newPart)")
                            .font(.caption)
                            .foregroundStyle(RemColor.muted)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if node.dueCount > 0 {
                        RemPillBadge(text: "\(node.dueCount) due", tone: .accent)
                    } else if node.totalCards > 0 {
                        RemPillBadge(text: "✓ Done", tone: .good)
                    }
                    if insetPadding {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.leading, CGFloat(min(node.depth, 4)) * 16 + (insetPadding ? 10 : 0))
            .padding(.trailing, insetPadding ? 14 : 0)
            .padding(.vertical, insetPadding ? 13 : 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(isCollapsed ? "Expand \(node.label)" : "Collapse \(node.label)")
    }
}

struct SyncStatusChip: View {
    @Bindable var appState: AppState

    var body: some View {
        Button {
            if isCloud && !isPaused && !needsReauth {
                Task { await appState.syncNow(silent: false) }
            } else {
                appState.openSettings()
            }
        } label: {
            if needsAttention {
                statusLabel(font: .caption.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(bgColor)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.5))
            } else {
                statusLabel(font: .footnote.weight(.medium))
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .hoverEffect(.highlight)
        .accessibilityHint(
            needsReauth
                ? "Open settings to sign in again"
                : (isCloud && !isPaused ? "Sync now" : "Open sync settings")
        )
    }

    private func statusLabel(font: Font) -> some View {
        HStack(spacing: 5) {
            if appState.isSyncing {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            }
            Text(labelText)
                .font(font)
                .foregroundStyle(textColor)
        }
    }

    private var needsAttention: Bool {
        !appState.isSyncing && isCloud && (needsReauth || isPaused || appState.lastSyncError != nil)
    }

    private var isCloud: Bool {
        appState.syncStatus?.mode == .cloud && appState.syncStatus?.signedIn == true
    }

    private var needsReauth: Bool {
        isCloud && appState.needsReauth
    }

    private var isPaused: Bool {
        isCloud && (appState.isSyncPaused || appState.effectiveEntitlementState == .pastDue)
    }

    private var pendingCount: UInt64 {
        appState.syncStatus?.pendingOutboxCount ?? 0
    }

    private var labelText: String {
        if appState.isSyncing { return "Syncing…" }
        if !isCloud { return "Local only" }
        if needsReauth { return "Sign in again" }
        if isPaused { return "Sync paused" }
        if appState.lastSyncError != nil {
            return pendingCount > 0 ? "Offline · \(pendingCount) pending" : "Sync error · Retry"
        }
        if pendingCount > 0 {
            return "\(pendingCount) pending"
        }
        return "Synced"
    }

    private var dotColor: Color {
        if !isCloud { return RemColor.faint }
        if needsReauth { return RemColor.again }
        if isPaused { return RemColor.hard }
        if appState.lastSyncError != nil { return pendingCount > 0 ? RemColor.hard : RemColor.again }
        if pendingCount > 0 { return RemColor.hard }
        return RemColor.good
    }

    private var textColor: Color {
        if appState.isSyncing || !isCloud { return RemColor.muted }
        if needsReauth { return RemColor.again }
        if isPaused { return RemColor.hard }
        if appState.lastSyncError != nil {
            return pendingCount > 0 ? RemColor.hard : RemColor.again
        }
        return RemColor.muted
    }

    private var bgColor: Color {
        if needsReauth { return RemColor.againBg }
        if isPaused { return RemColor.hardBg }
        if appState.lastSyncError != nil {
            return pendingCount > 0 ? RemColor.hardBg : RemColor.againBg
        }
        return RemColor.bgInset
    }

    private var borderColor: Color {
        if needsReauth { return RemColor.again.opacity(0.3) }
        if isPaused { return RemColor.hard.opacity(0.3) }
        if appState.lastSyncError != nil {
            return (pendingCount > 0 ? RemColor.hard : RemColor.again).opacity(0.3)
        }
        return RemColor.border
    }
}

/// Per-row grouped card background used inside `TodayView`'s `LazyVStack` so large deck lists
/// keep the inset-grouped card look without wrapping all rows in an unbounded offscreen shadow
/// or exceeding Metal's 16,384px max 2D texture height.
private struct TodayDeckCardRowBackground: View {
    let isFirst: Bool
    let isLast: Bool
    let colorScheme: ColorScheme

    private var borderColor: Color {
        RemColor.border.opacity(colorScheme == .dark ? 0.72 : 0.65)
    }

    var body: some View {
        let radius = RemRadius.lg
        UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? radius : 0,
            bottomLeadingRadius: isLast ? radius : 0,
            bottomTrailingRadius: isLast ? radius : 0,
            topTrailingRadius: isFirst ? radius : 0,
            style: .continuous
        )
        .fill(RemColor.surface)
        .overlay {
            TodayDeckCardRowBorder(isFirst: isFirst, isLast: isLast, radius: radius)
                .stroke(borderColor, lineWidth: 0.5)
        }
    }
}

private struct TodayDeckCardRowBorder: Shape {
    let isFirst: Bool
    let isLast: Bool
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = 0.25
        let left = rect.minX + inset
        let right = rect.maxX - inset
        let top = rect.minY + (isFirst ? inset : 0)
        let bottom = rect.maxY - (isLast ? inset : 0)
        let r = min(radius, min(right - left, bottom - top) / 2)

        if isFirst && isLast {
            return Path(
                roundedRect: CGRect(x: left, y: top, width: max(0, right - left), height: max(0, bottom - top)),
                cornerRadius: r,
                style: .continuous
            )
        }

        var path = Path()
        if isFirst {
            path.move(to: CGPoint(x: left, y: bottom))
            path.addLine(to: CGPoint(x: left, y: top + r))
            path.addArc(
                center: CGPoint(x: left + r, y: top + r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: right - r, y: top))
            path.addArc(
                center: CGPoint(x: right - r, y: top + r),
                radius: r,
                startAngle: .degrees(270),
                endAngle: .degrees(0),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: right, y: bottom))
        } else if isLast {
            path.move(to: CGPoint(x: left, y: top))
            path.addLine(to: CGPoint(x: left, y: bottom - r))
            path.addArc(
                center: CGPoint(x: left + r, y: bottom - r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(90),
                clockwise: true
            )
            path.addLine(to: CGPoint(x: right - r, y: bottom))
            path.addArc(
                center: CGPoint(x: right - r, y: bottom - r),
                radius: r,
                startAngle: .degrees(90),
                endAngle: .degrees(0),
                clockwise: true
            )
            path.addLine(to: CGPoint(x: right, y: top))
        } else {
            path.move(to: CGPoint(x: left, y: top))
            path.addLine(to: CGPoint(x: left, y: bottom))
            path.move(to: CGPoint(x: right, y: top))
            path.addLine(to: CGPoint(x: right, y: bottom))
        }
        return path
    }
}
