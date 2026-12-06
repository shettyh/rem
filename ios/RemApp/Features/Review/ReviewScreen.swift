import SwiftUI
import UIKit

/// Focused Quiet Paper review screen driven by shared Rust `RemStudySession` (FSRS).
struct ReviewScreen: View {
    @Bindable var appState: AppState
    let deckId: String?
    let customStudy: CustomStudySpec?

    init(appState: AppState, deckId: String?, customStudy: CustomStudySpec? = nil) {
        self.appState = appState
        self.deckId = deckId
        self.customStudy = customStudy
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var session: RemStudySession?
    @State private var viewState: StudyViewDto?
    @State private var loadError: String?

    @State private var sessionPassedCount: UInt32 = 0
    @State private var lastGradedPassed: Bool?
    @State private var sessionStartedAt: Date = Date()
    @State private var sessionFinishedAt: Date?
    @State private var isMutating: Bool = false
    @State private var showCardInfo: Bool = false
    @State private var editingCard: CardDto?
    @State private var lightboxAsset: CachedAssetImage?
    @State private var completeBounceTrigger: Int = 0
    @State private var cardElapsedSeconds: Int = 0
    @State private var cardPresentationToken: Int = 0
    @State private var timerPresentationKey: String?

    private var isTimerPausedByOverlayOrBackground: Bool {
        scenePhase != .active || editingCard != nil || showCardInfo || lightboxAsset != nil
    }

    private var areReviewShortcutsEnabled: Bool {
        !isMutating && editingCard == nil && !showCardInfo && lightboxAsset == nil
    }

    private var canDismissWithEscape: Bool {
        editingCard == nil && !showCardInfo && lightboxAsset == nil
    }

    private var timerTaskId: String {
        let cardId = viewState?.current?.id ?? ""
        let revealed = viewState?.revealed ?? false
        let showTimer = viewState?.showTimer ?? false
        let paused = isTimerPausedByOverlayOrBackground
        return "\(cardId):\(cardPresentationToken):\(revealed):\(showTimer):\(paused)"
    }

    private var sessionProgress: (currentIndex: Int, total: Int, fraction: Double) {
        let total = max(1, Int((viewState?.reviewed ?? 0) + (viewState?.remaining ?? 0)))
        let currentIndex = min(total, Int(viewState?.reviewed ?? 0) + (viewState?.current == nil ? 0 : 1))
        let fraction = viewState?.current == nil ? 1.0 : Double(currentIndex) / Double(total)
        return (currentIndex, total, fraction)
    }

    private var currentDeckIcon: String? {
        guard let card = viewState?.current,
              let icon = appState.decks.first(where: { $0.id == card.deckId })?.icon
        else { return nil }
        return DeckIconInput.normalized(icon)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if let loadError {
                    ContentUnavailableView {
                        Label("Could not start session", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Done") { dismiss() }
                            .buttonStyle(.borderedProminent)
                            .tint(RemColor.accent)
                            .hoverEffect(.highlight)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let viewState {
                    if let card = viewState.current {
                        reviewCanvas(card: card, viewState: viewState)
                    } else {
                        sessionCompleteView(viewState: viewState)
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if viewState?.current != nil {
                    progressBar
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let viewState, viewState.current != nil {
                    bottomDock(viewState: viewState)
                }
            }
            .remToastOverlay(
                appState: appState,
                enabled: editingCard == nil && !showCardInfo,
                bottomPadding: viewState?.current != nil ? 92 : 16
            )
            .background(RemColor.bg.ignoresSafeArea())
            .background {
                reviewKeyboardShortcuts
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .tint(.primary)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("End session")
                }

                ToolbarItem(placement: .principal) {
                    let info = sessionProgress
                    VStack(spacing: 1) {
                        HStack(spacing: 6) {
                            if let icon = currentDeckIcon, viewState?.current != nil {
                                Text(icon)
                                    .font(.subheadline)
                                    .accessibilityHidden(true)
                            }
                            Text(principalTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(RemColor.text)
                                .lineLimit(1)
                        }
                        if viewState?.current != nil {
                            Text("\(info.currentIndex) / \(info.total)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(RemColor.muted)
                        }
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if viewState?.canUndo == true {
                        Button {
                            Task { await undoLastGrade() }
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .tint(.primary)
                        .disabled(!areReviewShortcutsEnabled)
                        .keyboardShortcut("z", modifiers: .command)
                        .hoverEffect(.highlight)
                        .accessibilityLabel("Undo last grade")
                        .accessibilityIdentifier("review.undoButton")
                    }

                    if viewState?.current != nil {
                        Menu {
                            Button {
                                editingCard = viewState?.current
                            } label: {
                                Label("Edit Card", systemImage: "pencil")
                            }

                            Button {
                                showCardInfo = true
                            } label: {
                                Label("Card Info", systemImage: "info.circle")
                            }

                            Menu {
                                Picker("Text Size", selection: $appState.cardTextSize) {
                                    ForEach(CardTextSize.allCases) { size in
                                        Text(size.menuLabel).tag(size)
                                    }
                                }
                            } label: {
                                Label("Text Size", systemImage: "textformat.size")
                            }

                            if viewState?.preview != true {
                                Divider()

                                Button {
                                    Task { await suspendCurrentCard() }
                                } label: {
                                    Label("Suspend Card", systemImage: "pause.circle")
                                }
                            }
                        } label: {
                            if #available(iOS 26.0, *) {
                                Image(systemName: "ellipsis")
                            } else {
                                Image(systemName: "ellipsis.circle")
                            }
                        }
                        .tint(.primary)
                        .disabled(isMutating)
                        .hoverEffect(.highlight)
                        .accessibilityLabel("Card and session options")
                        .popover(isPresented: $showCardInfo) {
                            if let card = viewState?.current {
                                ReviewCardInfoSheet(card: card, deckName: viewState?.deckName)
                                    .preferredColorScheme(appState.appearance.colorScheme)
                            }
                        }
                    }
                }
            }
        }
        .tint(RemColor.accent)
        .task { await startSession() }
        .task(id: timerTaskId) {
            guard let viewState, let card = viewState.current else {
                timerPresentationKey = nil
                cardElapsedSeconds = 0
                return
            }
            let key = "\(card.id):\(cardPresentationToken)"
            if timerPresentationKey != key {
                timerPresentationKey = key
                cardElapsedSeconds = 0
            }
            guard viewState.showTimer && !viewState.revealed && !isTimerPausedByOverlayOrBackground else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                cardElapsedSeconds += 1
            }
        }
        .sheet(item: $editingCard) { card in
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: card.deckId,
                editingCard: card,
                onSaved: {
                    Task { await reloadCurrentCard() }
                }
            )
            .preferredColorScheme(appState.appearance.colorScheme)
        }
        .fullScreenCover(item: $lightboxAsset) { asset in
            ImageLightboxView(asset: asset)
        }
    }

    @ViewBuilder
    private var reviewKeyboardShortcuts: some View {
        Group {
            if canDismissWithEscape {
                Button("Close review") { dismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            if areReviewShortcutsEnabled, let card = viewState?.current {
                Button("Edit Card") { editingCard = card }
                    .keyboardShortcut("e", modifiers: [])
                Button("Card Info") { showCardInfo = true }
                    .keyboardShortcut("i", modifiers: [])
                if viewState?.preview != true {
                    Button("Suspend Card") {
                        Task { await suspendCurrentCard() }
                    }
                    .keyboardShortcut("s", modifiers: [])
                }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private var principalTitle: String {
        guard let viewState else { return "Review" }
        if viewState.current == nil {
            if viewState.reviewed == 0 {
                return customStudy != nil ? "No matching cards" : "Nothing due"
            }
            return viewState.preview ? "Preview complete" : "Session complete"
        }
        return viewState.deckName.map(DeckTreeBuilder.leafName) ?? "Review"
    }

    private var progressBar: some View {
        let progress = sessionProgress.fraction
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(RemColor.border.opacity(0.65))
                Rectangle()
                    .fill(RemColor.accent)
                    .frame(width: geo.size.width * progress)
                    .animation(.easeOut(duration: 0.22), value: progress)
            }
        }
        .frame(height: 2.5)
    }

    private func reviewCanvas(card: CardDto, viewState: StudyViewDto) -> some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Color.clear
                            .frame(height: 0)
                            .id("card-top")

                        if let notice = viewState.leechNotice {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(RemColor.hard)
                                Text(notice == .suspended
                                     ? "Previous card was suspended as a leech."
                                     : "Previous card was tagged as a leech.")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(RemColor.hard)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RemColor.hardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        let isCloze = card.clozeIndex != nil
                        let hasBack = !card.back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                        questionEyebrow(card: card, viewState: viewState)

                        RemMarkdownView(
                            markdown: card.front,
                            store: appState.store,
                            baseFontSize: (!isCloze && viewState.revealed)
                                ? appState.cardTextSize.revealedQuestionSize
                                : appState.cardTextSize.questionSize,
                            codeFontSize: appState.cardTextSize.codeSize,
                            textColor: (!isCloze && viewState.revealed) ? RemColor.muted : RemColor.text,
                            baseWeight: (!isCloze && viewState.revealed) ? .regular : .medium,
                            clozeIndex: card.clozeIndex,
                            clozeRevealed: viewState.revealed,
                            onTapAssetImage: { asset in
                                lightboxAsset = asset
                            }
                        )

                        if viewState.revealed {
                            VStack(alignment: .leading, spacing: 14) {
                                if !isCloze || hasBack {
                                    Divider()
                                        .overlay(RemColor.border)
                                        .padding(.vertical, 6)
                                        .id("answer-section")

                                    Text(isCloze ? "EXTRA" : "ANSWER")
                                        .font(.caption2.weight(.bold))
                                        .tracking(0.9)
                                        .foregroundStyle(RemColor.faint)

                                    RemMarkdownView(
                                        markdown: card.back.isEmpty ? "_No answer recorded_" : card.back,
                                        store: appState.store,
                                        baseFontSize: appState.cardTextSize.answerSize,
                                        codeFontSize: appState.cardTextSize.codeSize,
                                        textColor: RemColor.text,
                                        baseWeight: .regular,
                                        onTapAssetImage: { asset in
                                            lightboxAsset = asset
                                        }
                                    )
                                } else {
                                    Color.clear
                                        .frame(height: 0)
                                        .id("answer-section")
                                }

                                if !card.tags.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 6) {
                                            ForEach(card.tags, id: \.self) { tag in
                                                Text("#\(tag)")
                                                    .font(.caption.weight(.medium))
                                                    .foregroundStyle(RemColor.muted)
                                                    .padding(.horizontal, 9)
                                                    .padding(.vertical, 4)
                                                    .background(RemColor.bgInset)
                                                    .clipShape(Capsule())
                                                    .overlay(Capsule().strokeBorder(RemColor.border.opacity(0.8), lineWidth: 0.5))
                                            }
                                        }
                                    }
                                    .padding(.top, 6)
                                }

                                if card.hasProvenance {
                                    CardProvenanceView(card: card, style: .disclosure)
                                        .padding(.top, 8)
                                }
                            }
                            .transition(.opacity.combined(with: .offset(y: 6)))
                        }
                    }
                    .id(card.id)
                    .frame(maxWidth: RemLayout.readingMeasure, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, viewState.revealed ? 20 : 28)
                    .padding(.bottom, viewState.revealed ? 28 : 48)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: viewport.size.height,
                        alignment: viewState.revealed ? .top : .center
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !viewState.revealed && !isMutating {
                            Task { await reveal() }
                        }
                    }
                }
                .environment(\.remViewportHeight, viewport.size.height)
                .onChange(of: card.id) { _, _ in
                    proxy.scrollTo("card-top", anchor: .top)
                }
                .onChange(of: viewState.revealed) { _, revealed in
                    if revealed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation(.easeOut(duration: 0.22)) {
                                proxy.scrollTo("answer-section")
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func questionEyebrow(card: CardDto, viewState: StudyViewDto) -> some View {
        let isOcclusion = ImageOcclusionParser.hasOcclusion(card.front)
        HStack(spacing: 6) {
            Text(card.clozeIndex != nil ? (isOcclusion ? "IMAGE OCCLUSION" : "CLOZE") : "QUESTION")
                .font(.caption2.weight(.bold))
                .tracking(0.9)
                .foregroundStyle(RemColor.faint)

            if let clozeIdx = card.clozeIndex {
                Text(isOcclusion ? "· #\(clozeIdx)" : "· c\(clozeIdx)")
                    .font(.caption2.weight(.bold).monospaced())
                    .foregroundStyle(RemColor.accent)
            }

            if card.state == 0 {
                Text("· NEW")
                    .font(.caption2.weight(.bold))
                    .tracking(0.7)
                    .foregroundStyle(RemColor.accent)
            } else if card.state == 1 || card.state == 3 {
                Text("· LEARNING")
                    .font(.caption2.weight(.bold))
                    .tracking(0.7)
                    .foregroundStyle(RemColor.hard)
            }

            Spacer(minLength: 8)

            if viewState.showTimer {
                Text(String(format: "%d:%02d", cardElapsedSeconds / 60, cardElapsedSeconds % 60))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(RemColor.muted)
                    .accessibilityLabel("Elapsed answer time")
            }
        }
    }

    @ViewBuilder
    private func bottomDock(viewState: StudyViewDto) -> some View {
        let isSingleAction = !viewState.revealed || viewState.preview
        let dockMaxWidth: CGFloat = {
            if isSingleAction && horizontalSizeClass == .regular {
                return 380
            }
            return RemLayout.readingMeasure
        }()

        Group {
            if !viewState.revealed {
                singleDockActionButton(
                    title: "Show answer",
                    identifier: "review.showAnswerButton"
                ) {
                    Task { await reveal() }
                }
            } else if viewState.preview {
                singleDockActionButton(
                    title: "Next card",
                    identifier: "review.nextCardButton"
                ) {
                    Task { await advancePreview() }
                }
            } else {
                let intervals = viewState.intervals
                HStack(spacing: 6) {
                    gradeButton(
                        .again,
                        title: "Again",
                        interval: intervals?.again ?? "",
                        color: RemColor.again,
                        bg: RemColor.againBg,
                        shortcut: "1"
                    )
                    gradeButton(
                        .hard,
                        title: "Hard",
                        interval: intervals?.hard ?? "",
                        color: RemColor.hard,
                        bg: RemColor.hardBg,
                        shortcut: "2"
                    )
                    gradeButton(
                        .good,
                        title: "Good",
                        interval: intervals?.good ?? "",
                        color: RemColor.good,
                        bg: RemColor.goodBg,
                        emphasized: true,
                        shortcut: "3"
                    )
                    gradeButton(
                        .easy,
                        title: "Easy",
                        interval: intervals?.easy ?? "",
                        color: RemColor.easy,
                        bg: RemColor.easyBg,
                        shortcut: "4"
                    )
                }
                .padding(7)
                .modifier(ReviewDockSurfaceModifier(
                    prefersOpaque: reduceTransparency,
                    colorScheme: colorScheme
                ))
            }
        }
        .frame(maxWidth: dockMaxWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func singleDockActionButton(
        title: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        let button = Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 42)
        }
        .tint(RemColor.accent)
        .controlSize(.large)
        .hoverEffect(.lift)
        .disabled(!areReviewShortcutsEnabled)
        .keyboardShortcut(.space, modifiers: [])
        .accessibilityIdentifier(identifier)

        if #available(iOS 26.0, *), !reduceTransparency {
            button
                .buttonStyle(.glassProminent)
        } else {
            button
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
    }

    private func gradeButton(
        _ grade: GradeDto,
        title: String,
        interval: String,
        color: Color,
        bg: Color,
        emphasized: Bool = false,
        shortcut: KeyEquivalent
    ) -> some View {
        Button {
            Task { await submitGrade(grade) }
        } label: {
            VStack(spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(interval)
                    .font(.caption2.weight(.medium).monospaced())
                    .foregroundStyle(RemColor.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 4)
        }
        .buttonStyle(RemGradeButtonStyle(tint: color, tintBg: bg, emphasized: emphasized))
        .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .hoverEffect(.highlight)
        .disabled(!areReviewShortcutsEnabled)
        .keyboardShortcut(shortcut, modifiers: [])
        .accessibilityLabel("\(title), next review in \(interval)")
        .accessibilityIdentifier("review.grade.\(title.lowercased())")
    }

    private func sessionCompleteView(viewState: StudyViewDto) -> some View {
        if viewState.reviewed == 0 {
            let emptyTitle = customStudy != nil ? "No matching cards" : "Nothing due"
            let emptyDescription: String = {
                if customStudy != nil {
                    return "No cards match this custom study filter right now."
                }
                return deckId != nil
                    ? "Nothing due in this deck right now."
                    : "Nothing due across your decks right now."
            }()
            return AnyView(
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: "checkmark.circle")
                } description: {
                    Text(emptyDescription)
                } actions: {
                    Button("Done") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(RemColor.accent)
                    .hoverEffect(.highlight)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            )
        }

        let recallPct = Int((Double(sessionPassedCount) / Double(viewState.reviewed) * 100.0).rounded())
        let elapsedSeconds = max(1, Int(((sessionFinishedAt ?? Date()).timeIntervalSince(sessionStartedAt)).rounded()))
        let syncNote: String = {
            if appState.syncStatus?.signedIn != true {
                return "Saved locally on this device."
            }
            if appState.needsReauth {
                return "Saved locally · sign in again to sync."
            }
            if appState.lastSyncError != nil {
                return "Saved locally · will sync when online."
            }
            return "Ready to sync with rem Cloud."
        }()

        return AnyView(
            GeometryReader { viewport in
                ScrollView {
                    VStack(spacing: 18) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(RemColor.goodBg)
                                .frame(width: 60, height: 60)
                            Image(systemName: "checkmark")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(RemColor.good)
                                .symbolEffect(.bounce, value: completeBounceTrigger)
                        }

                        VStack(spacing: 6) {
                            Text(viewState.preview ? "Preview complete." : "All caught up.")
                                .font(.title.bold())
                                .tracking(-0.5)
                                .foregroundStyle(RemColor.text)
                            Text(viewState.preview ? "No schedules were changed." : syncNote)
                                .font(.subheadline)
                                .foregroundStyle(RemColor.muted)
                                .multilineTextAlignment(.center)
                        }

                        RemCardSurface(padding: 14) {
                            HStack(spacing: 0) {
                                sessionStatColumn(
                                    value: "\(viewState.reviewed)",
                                    label: viewState.preview ? "Previewed" : "Reviewed"
                                )
                                if !viewState.preview {
                                    Divider().frame(height: 32).overlay(RemColor.border)
                                    sessionStatColumn(value: "\(recallPct)%", label: "Recall")
                                }
                                Divider().frame(height: 32).overlay(RemColor.border)
                                sessionStatColumn(value: Self.formatDuration(seconds: elapsedSeconds), label: "Time")
                            }
                        }
                        .padding(.top, 4)

                        Button {
                            dismiss()
                        } label: {
                            Text("Done")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(RemColor.accent)
                        .hoverEffect(.highlight)
                        .frame(maxWidth: 240)
                        .padding(.top, 6)
                    }
                    .frame(maxWidth: 460)
                    .padding(28)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                }
            }
            .onAppear {
                completeBounceTrigger += 1
            }
        )
    }

    private func sessionStatColumn(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(RemColor.text)
            Text(label)
                .font(.caption)
                .foregroundStyle(RemColor.muted)
        }
        .frame(maxWidth: .infinity)
    }

    static func formatDuration(seconds: Int) -> String {
        let clamped = max(1, seconds)
        if clamped < 60 { return "\(clamped)s" }
        let minutes = clamped / 60
        let remainder = clamped % 60
        return remainder == 0 ? "\(minutes)m" : "\(minutes)m \(remainder)s"
    }

    // MARK: - Actions

    private func startSession() async {
        do {
            let started: RemStudySession
            if let customStudy, let deckId {
                started = try await appState.store.startCustomStudy(
                    deckId: deckId,
                    mode: customStudy.mode,
                    amount: customStudy.amount
                )
            } else {
                started = try await appState.store.startStudy(deckId: deckId)
            }
            let initial = try await appState.store.studyCurrentView(session: started)
            self.session = started
            self.viewState = initial
            self.cardPresentationToken += 1
            self.sessionPassedCount = 0
            self.lastGradedPassed = nil
            self.sessionStartedAt = Date()
            self.sessionFinishedAt = initial.current == nil ? Date() : nil
        } catch {
            self.loadError = error.remDisplayMessage
        }
    }

    private func advancePreview() async {
        guard let session, !isMutating else { return }
        isMutating = true
        defer { isMutating = false }

        if appState.hapticsEnabled {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        do {
            let next = try await appState.store.studyAdvancePreview(session: session)
            if next.current == nil {
                sessionFinishedAt = Date()
            }
            withAnimation(.easeOut(duration: 0.16)) {
                self.viewState = next
                self.cardPresentationToken += 1
            }
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
    }

    private func reveal() async {
        guard let session, !isMutating else { return }
        isMutating = true
        defer { isMutating = false }

        if appState.hapticsEnabled {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        do {
            let next = try await appState.store.studyReveal(session: session)
            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                self.viewState = next
            }
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
    }

    private func submitGrade(_ grade: GradeDto) async {
        guard let session, !isMutating else { return }
        isMutating = true
        defer { isMutating = false }

        if appState.hapticsEnabled {
            UIImpactFeedbackGenerator(style: grade == .again ? .rigid : .medium).impactOccurred()
        }
        do {
            let outcome = try await appState.store.studyGrade(session: session, grade: grade)
            if outcome.conflictCardId != nil {
                appState.showToast("Skipped card edited elsewhere")
            } else {
                let passed = grade != .again
                lastGradedPassed = passed
                if passed {
                    sessionPassedCount += 1
                }
            }
            if outcome.view.current == nil {
                sessionFinishedAt = Date()
                if appState.hapticsEnabled && outcome.view.reviewed > 0 {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
            withAnimation(.easeOut(duration: 0.16)) {
                self.viewState = outcome.view
                self.cardPresentationToken += 1
            }
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
    }

    private func undoLastGrade() async {
        guard let session, !isMutating else { return }
        isMutating = true
        defer { isMutating = false }

        if appState.hapticsEnabled {
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        }
        do {
            let restored = try await appState.store.studyUndoLastGrade(session: session)
            if lastGradedPassed == true && sessionPassedCount > 0 {
                sessionPassedCount -= 1
            }
            lastGradedPassed = nil
            if sessionPassedCount > restored.reviewed {
                sessionPassedCount = restored.reviewed
            }
            sessionFinishedAt = nil
            withAnimation(.easeOut(duration: 0.18)) {
                self.viewState = restored
                self.cardPresentationToken += 1
            }
            appState.showToast("Restored previous card")
        } catch {
            lastGradedPassed = nil
            if let refreshed = try? await appState.store.studyCurrentView(session: session) {
                self.viewState = refreshed
            }
            appState.showToast(error.remDisplayMessage)
        }
    }

    private func suspendCurrentCard() async {
        guard let session, !isMutating else { return }
        isMutating = true
        defer { isMutating = false }

        do {
            let next = try await appState.store.studySuspendCurrent(session: session)
            lastGradedPassed = nil
            if next.current == nil {
                sessionFinishedAt = Date()
            }
            withAnimation(.easeOut(duration: 0.16)) {
                self.viewState = next
                self.cardPresentationToken += 1
            }
            appState.showToast("Card suspended")
        } catch {
            if let reloaded = try? await appState.store.studyReloadCurrent(session: session) {
                if reloaded.current == nil {
                    sessionFinishedAt = Date()
                }
                self.viewState = reloaded
            }
            appState.showToast(error.remDisplayMessage)
        }
    }

    private func reloadCurrentCard() async {
        guard let session, !isMutating else { return }
        isMutating = true
        defer { isMutating = false }

        do {
            let reloaded = try await appState.store.studyReloadCurrent(session: session)
            if reloaded.current == nil {
                sessionFinishedAt = Date()
            }
            self.viewState = reloaded
        } catch {
            appState.showToast(error.remDisplayMessage)
        }
    }
}

extension CardDto: Identifiable {}

private struct ReviewDockSurfaceModifier: ViewModifier {
    let prefersOpaque: Bool
    let colorScheme: ColorScheme

    private var dockShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
    }

    func body(content: Content) -> some View {
        if prefersOpaque {
            content
                .background(RemColor.surface, in: dockShape)
                .overlay(
                    dockShape
                        .strokeBorder(RemColor.borderStrong, lineWidth: 0.75)
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.10),
                    radius: 12,
                    y: 4
                )
        } else {
            glassSurface(content)
        }
    }

    @ViewBuilder
    private func glassSurface(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: dockShape)
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.08),
                    radius: 14,
                    y: 5
                )
        } else {
            content
                .background {
                    ZStack {
                        dockShape.fill(.ultraThinMaterial)
                        dockShape.fill(RemColor.chrome.opacity(colorScheme == .dark ? 0.62 : 0.76))
                    }
                }
                .overlay(
                    dockShape
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.13)
                                : RemColor.borderStrong.opacity(0.75),
                            lineWidth: 0.5
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.44 : 0.10),
                    radius: 16,
                    y: 6
                )
        }
    }
}
