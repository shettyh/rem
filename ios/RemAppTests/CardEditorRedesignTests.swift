import SwiftUI
import UIKit
import XCTest
@testable import rem

final class CardEditorRedesignTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UIView.setAnimationsEnabled(false)
    }

    override func tearDown() {
        UIView.setAnimationsEnabled(true)
        super.tearDown()
    }

    private func makeTempStore() throws -> (URL, RemStore) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rem-editor-redesign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("collection.sqlite3").path
        let store = try RemStore(dbPath: dbPath, credentialStore: InMemoryCredentialStore())
        addTeardownBlock { @MainActor [weak store] in
            for _ in 0..<40 where store != nil {
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? FileManager.default.removeItem(at: dir)
        }
        return (dir, store)
    }

    // MARK: - 1. TextKit 2 Live Markdown Engine & Incremental Performance

    @MainActor
    func testTextKit2LiveMarkdownStorageStylesMarkdownClozeMathCodeAndPreservesUndo() throws {
        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(basePointSize: 16, baseFontWeight: .regular)
        tv.frame = CGRect(x: 0, y: 0, width: 353, height: 260)
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }

        // Verify pure TextKit 2 stack (no accidental TextKit 1 fallback)
        XCTAssertTrue(tv.usesTextKit2, "PlaceholderTextView must run on native TextKit 2")
        XCTAssertNotNil(tv.textLayoutManager)
        let storage = try XCTUnwrap(tv.markdownStorage, "PlaceholderTextView must be backed by RemMarkdownTextStorage")

        let assetHash = String(repeating: "a", count: 64)
        let richDoc = """
        # Memory Model
        Use **atomic** ops with *Acquire*, ~~old~~, `fence()`, {{c1::SeqCst::strongest}}, $O(1)$, and {記憶|きおく}.
        - Bullet item
        > Quoted insight
        ```swift
        let count = 42 // comment
        ```
        ![Diagram](asset:\(assetHash))
        """
        tv.text = richDoc

        let ns = storage.string as NSString
        // Heading font must be larger than body font
        let headingLoc = ns.range(of: "Memory").location
        let headingFont = try XCTUnwrap(storage.attribute(.font, at: headingLoc, effectiveRange: nil) as? UIFont)
        XCTAssertGreaterThan(headingFont.pointSize, storage.theme.bodyFont.pointSize)

        // Bold inner word has bold symbolic trait; when unfocused (`activeRevealRange == nil`),
        // `**` syntax delimiter collapses cleanly (Bear 2–style WYSIWYG)
        let boldWordLoc = ns.range(of: "atomic").location
        let boldFont = try XCTUnwrap(storage.attribute(.font, at: boldWordLoc, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.traitBold))

        let boldMarkerLoc = ns.range(of: "**atomic").location
        let collapsedBoldFont = try XCTUnwrap(storage.attribute(.font, at: boldMarkerLoc, effectiveRange: nil) as? UIFont)
        let collapsedBoldColor = try XCTUnwrap(storage.attribute(.foregroundColor, at: boldMarkerLoc, effectiveRange: nil) as? UIColor)
        XCTAssertLessThan(collapsedBoldFont.pointSize, 1.0, "Inactive bold syntax marker must collapse")
        XCTAssertEqual(collapsedBoldColor, UIColor.clear, "Inactive bold syntax marker must be clear")

        // Moving activeRevealRange onto that paragraph reveals `**` softly dimmed
        storage.updateActiveRevealRange(NSRange(location: boldWordLoc, length: 0))
        let revealedBoldFont = try XCTUnwrap(storage.attribute(.font, at: boldMarkerLoc, effectiveRange: nil) as? UIFont)
        let revealedBoldColor = try XCTUnwrap(storage.attribute(.foregroundColor, at: boldMarkerLoc, effectiveRange: nil) as? UIColor)
        XCTAssertGreaterThanOrEqual(revealedBoldFont.pointSize, 1.0)
        XCTAssertEqual(revealedBoldColor, storage.theme.syntaxColor)
        storage.updateActiveRevealRange(nil)

        // Italic inner word has italic trait
        let italicLoc = ns.range(of: "Acquire").location
        let italicFont = try XCTUnwrap(storage.attribute(.font, at: italicLoc, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(italicFont.fontDescriptor.symbolicTraits.contains(.traitItalic))

        // Strikethrough applies single strikethrough style
        let strikeLoc = ns.range(of: "old").location
        let strikeVal = storage.attribute(.strikethroughStyle, at: strikeLoc, effectiveRange: nil) as? Int
        XCTAssertEqual(strikeVal, NSUnderlineStyle.single.rawValue)

        // Inline code gets monospace font + background tint
        let inlineCodeLoc = ns.range(of: "fence()").location
        let inlineCodeFont = try XCTUnwrap(storage.attribute(.font, at: inlineCodeLoc, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(inlineCodeFont, storage.theme.codeFont)
        XCTAssertNotNil(storage.attribute(.backgroundColor, at: inlineCodeLoc, effectiveRange: nil))

        // Cloze answer gets accent foreground + cloze tint background
        let clozeAnsLoc = ns.range(of: "SeqCst").location
        let clozeBg = storage.attribute(.backgroundColor, at: clozeAnsLoc, effectiveRange: nil) as? UIColor
        let clozeFg = storage.attribute(.foregroundColor, at: clozeAnsLoc, effectiveRange: nil) as? UIColor
        XCTAssertEqual(clozeBg, storage.theme.clozeBgColor)
        XCTAssertEqual(clozeFg, storage.theme.accentTextColor)

        // Inline math gets serif italic math font + math background
        let mathLoc = ns.range(of: "O(1)").location
        let mathFont = storage.attribute(.font, at: mathLoc, effectiveRange: nil) as? UIFont
        XCTAssertEqual(mathFont, storage.theme.mathFont)

        // Fenced code keyword `let` gets keyword color
        let kwLoc = ns.range(of: "let count").location
        let kwColor = storage.attribute(.foregroundColor, at: kwLoc, effectiveRange: nil) as? UIColor
        XCTAssertEqual(kwColor, storage.theme.codeKeywordColor)

        // Incremental dirtyRange stays scoped to a single paragraph in long plain documents
        let longPlain = (0..<50).map { "Paragraph \($0) with **bold** and `code`." }.joined(separator: "\n") as NSString
        let targetLoc = longPlain.range(of: "Paragraph 25").location
        let dirty = MarkdownLiveStyler.dirtyRange(for: NSRange(location: targetLoc, length: 1), in: longPlain)
        XCTAssertLessThan(dirty.length, 80, "Incremental styling must only dirty the enclosing paragraph")

        // Trait theme refresh updates colors cleanly for Dark mode
        let darkTheme = MarkdownEditorTheme(
            basePointSize: 16,
            baseWeight: .regular,
            traitCollection: UITraitCollection(userInterfaceStyle: .dark)
        )
        storage.updateTheme(darkTheme)
        XCTAssertEqual(storage.theme.key.userInterfaceStyle, .dark)

        // Native undoManager works cleanly with live styling + controller apply
        let controller = MarkdownFieldController()
        controller.textView = tv
        var text = "Hello world"
        let binding = Binding<String>(get: { text }, set: { text = $0 })
        tv.text = text
        tv.becomeFirstResponder()
        tv.selectedRange = NSRange(location: 0, length: 5)
        controller.apply(.bold, binding: binding)
        XCTAssertEqual(text, "**Hello** world")
        XCTAssertTrue(controller.canUndo)
        controller.undo(binding: binding)
        XCTAssertEqual(text, "Hello world")
    }

    @MainActor
    func testBearStyleSyntaxHidingCollapsesInactiveParagraphsRevealsCaretParagraphAndPreservesUndo() throws {
        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(basePointSize: 16, baseFontWeight: .regular)
        tv.frame = CGRect(x: 0, y: 0, width: 353, height: 260)
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }

        let storage = try XCTUnwrap(tv.markdownStorage)
        let doc = """
        ## Consensus Safety
        Use **quorum** checks with `term()` and {{c1::leader::elected}}.
        Plain trailing line.
        """
        tv.text = doc
        let ns = storage.string as NSString

        let h2MarkerRange = ns.range(of: "## ")
        let boldOpenLoc = ns.range(of: "**quorum").location
        let boldCloseLoc = ns.range(of: "quorum**").location + 6
        let codeOpenLoc = ns.range(of: "`term()`").location
        let clozeOpenLoc = ns.range(of: "{{c1::leader").location
        let clozeCloseLoc = ns.range(of: "elected}}").location + 7
        let bodyParagraphLoc = ns.range(of: "quorum").location
        let headingParagraphLoc = ns.range(of: "Consensus").location
        let trailingParagraphLoc = ns.range(of: "Plain trailing").location

        func assertCollapsed(_ loc: Int, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let font = try XCTUnwrap(storage.attribute(.font, at: loc, effectiveRange: nil) as? UIFont, file: file, line: line)
            let color = try XCTUnwrap(storage.attribute(.foregroundColor, at: loc, effectiveRange: nil) as? UIColor, file: file, line: line)
            XCTAssertLessThan(font.pointSize, 1.0, "\(label) should collapse font.pointSize < 1", file: file, line: line)
            XCTAssertEqual(color, UIColor.clear, "\(label) should use .clear foreground", file: file, line: line)
        }

        func assertRevealed(_ loc: Int, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let font = try XCTUnwrap(storage.attribute(.font, at: loc, effectiveRange: nil) as? UIFont, file: file, line: line)
            let color = try XCTUnwrap(storage.attribute(.foregroundColor, at: loc, effectiveRange: nil) as? UIColor, file: file, line: line)
            XCTAssertGreaterThanOrEqual(font.pointSize, 1.0, "\(label) should reveal readable font size", file: file, line: line)
            XCTAssertEqual(color, storage.theme.syntaxColor, "\(label) should reveal with softly dimmed syntaxColor", file: file, line: line)
        }

        // 1. Unfocused (`activeRevealRange == nil`): all syntax markers collapse cleanly
        XCTAssertNil(storage.activeRevealRange)
        try assertCollapsed(h2MarkerRange.location, "## ")
        try assertCollapsed(boldOpenLoc, "opening **")
        try assertCollapsed(boldCloseLoc, "closing **")
        try assertCollapsed(codeOpenLoc, "inline code `")
        try assertCollapsed(clozeOpenLoc, "{{c1::")
        try assertCollapsed(clozeCloseLoc, "}}")
        XCTAssertEqual(tv.text, doc, "Raw Markdown backing text must remain 100% lossless")

        // 2. Move activeRevealRange onto paragraph 2 -> reveals `**`, `` ` ``, `{{c1::`, `}}`, keeps `## ` collapsed
        XCTAssertTrue(storage.updateActiveRevealRange(NSRange(location: bodyParagraphLoc, length: 0)))
        try assertCollapsed(h2MarkerRange.location, "##  on inactive line 1")
        try assertRevealed(boldOpenLoc, "opening ** on active line 2")
        try assertRevealed(boldCloseLoc, "closing ** on active line 2")
        try assertRevealed(codeOpenLoc, "inline code ` on active line 2")
        try assertRevealed(clozeOpenLoc, "{{c1:: on active line 2")
        try assertRevealed(clozeCloseLoc, "}} on active line 2")
        XCTAssertEqual(tv.text, doc)

        // 3. Move activeRevealRange onto heading line 1 -> reveals `## `, collapses line 2 markers again
        XCTAssertTrue(storage.updateActiveRevealRange(NSRange(location: headingParagraphLoc, length: 0)))
        try assertRevealed(h2MarkerRange.location, "##  on active line 1")
        try assertCollapsed(boldOpenLoc, "opening ** after leaving line 2")
        try assertCollapsed(codeOpenLoc, "inline code ` after leaving line 2")
        try assertCollapsed(clozeOpenLoc, "{{c1:: after leaving line 2")
        try assertCollapsed(clozeCloseLoc, "}} after leaving line 2")

        // 4. Move activeRevealRange onto trailing paragraph 3 -> both lines 1 and 2 collapse
        XCTAssertTrue(storage.updateActiveRevealRange(NSRange(location: trailingParagraphLoc, length: 0)))
        try assertCollapsed(h2MarkerRange.location, "##  after leaving line 1")
        try assertCollapsed(boldOpenLoc, "opening ** on inactive line 2")
        XCTAssertEqual(tv.text, doc)

        // 5. Verify native undoManager stays intact across reveal/hide transitions
        let controller = MarkdownFieldController()
        controller.textView = tv
        var text = doc
        let binding = Binding<String>(get: { text }, set: { text = $0 })
        tv.becomeFirstResponder()
        let wordRange = (doc as NSString).range(of: "Plain")
        tv.selectedRange = wordRange
        storage.updateActiveRevealRange(wordRange)
        controller.apply(.italic, binding: binding)
        XCTAssertTrue(text.contains("*Plain*"))
        XCTAssertTrue(controller.canUndo)
        storage.updateActiveRevealRange(nil)
        controller.undo(binding: binding)
        XCTAssertEqual(text, doc, "Undo must restore exact raw Markdown after syntax reveal/hide transitions")
    }

    // MARK: - 2. MarkdownFormatter Toggle-Off, Smart Enter, and Extended Active Marks

    func testMarkdownFormatterToggleOffSmartNewlineAndExtendedActiveMarks() {
        // Bold wrap -> toggle off (including surrounding delimiters)
        let boldOn = MarkdownFormatter.apply(.bold, to: "Hello world", selectedRange: NSRange(location: 0, length: 5))
        XCTAssertEqual(boldOn.text, "**Hello** world")
        let boldOffInside = MarkdownFormatter.apply(.bold, to: boldOn.text, selectedRange: NSRange(location: 2, length: 5))
        XCTAssertEqual(boldOffInside.text, "Hello world")
        let boldOffOuter = MarkdownFormatter.apply(.bold, to: boldOn.text, selectedRange: NSRange(location: 0, length: 9))
        XCTAssertEqual(boldOffOuter.text, "Hello world")

        // Italic toggle off does not confuse **bold**
        let italicOn = MarkdownFormatter.apply(.italic, to: "term", selectedRange: NSRange(location: 0, length: 4))
        XCTAssertEqual(italicOn.text, "*term*")
        let italicOff = MarkdownFormatter.apply(.italic, to: italicOn.text, selectedRange: NSRange(location: 1, length: 4))
        XCTAssertEqual(italicOff.text, "term")

        // Strikethrough & inline code toggle off
        let strikeOff = MarkdownFormatter.apply(.strikethrough, to: "~~old~~", selectedRange: NSRange(location: 2, length: 3))
        XCTAssertEqual(strikeOff.text, "old")
        let codeOff = MarkdownFormatter.apply(.inlineCode, to: "`foo`", selectedRange: NSRange(location: 1, length: 3))
        XCTAssertEqual(codeOff.text, "foo")

        // Bullet, ordered, blockquote, heading toggles
        let bulletOff = MarkdownFormatter.apply(.bulletList, to: "- Item", selectedRange: NSRange(location: 6, length: 0))
        XCTAssertEqual(bulletOff.text, "Item")
        let orderedOff = MarkdownFormatter.apply(.orderedList, to: "1. First", selectedRange: NSRange(location: 8, length: 0))
        XCTAssertEqual(orderedOff.text, "First")
        let quoteOff = MarkdownFormatter.apply(.blockquote, to: "> Note", selectedRange: NSRange(location: 6, length: 0))
        XCTAssertEqual(quoteOff.text, "Note")
        let h2FromH1 = MarkdownFormatter.apply(.heading(level: 2), to: "# Title", selectedRange: NSRange(location: 7, length: 0))
        XCTAssertEqual(h2FromH1.text, "## Title")
        let h2Off = MarkdownFormatter.apply(.heading(level: 2), to: "## Title", selectedRange: NSRange(location: 8, length: 0))
        XCTAssertEqual(h2Off.text, "Title")

        // New actions: clozeWithHint, furigana, mathBlock
        let clozeHint = MarkdownFormatter.apply(.clozeWithHint(index: 1), to: "Paris", selectedRange: NSRange(location: 0, length: 5))
        XCTAssertEqual(clozeHint.text, "{{c1::Paris::hint}}")
        let ruby = MarkdownFormatter.apply(.furigana, to: "記憶", selectedRange: NSRange(location: 0, length: 2))
        XCTAssertEqual(ruby.text, "{記憶|reading}")
        let mathBlk = MarkdownFormatter.apply(.mathBlock, to: "a^2 + b^2", selectedRange: NSRange(location: 0, length: 9))
        XCTAssertEqual(mathBlk.text, "$$\na^2 + b^2\n$$\n")

        // Smart newline continuation & exit
        let bulletCont = MarkdownFormatter.smartNewlinePatch(in: "- First", at: NSRange(location: 7, length: 0))
        XCTAssertEqual(bulletCont?.replacement, "\n- ")
        let bulletExit = MarkdownFormatter.smartNewlinePatch(in: "- ", at: NSRange(location: 2, length: 0))
        XCTAssertEqual(bulletExit?.replacement, "")
        XCTAssertEqual(bulletExit?.replaceRange, NSRange(location: 0, length: 2))

        let numCont = MarkdownFormatter.smartNewlinePatch(in: "1. Step one", at: NSRange(location: 11, length: 0))
        XCTAssertEqual(numCont?.replacement, "\n2. ")
        let numExit = MarkdownFormatter.smartNewlinePatch(in: "2. ", at: NSRange(location: 3, length: 0))
        XCTAssertEqual(numExit?.replacement, "")

        let quoteCont = MarkdownFormatter.smartNewlinePatch(in: "> Quoted", at: NSRange(location: 8, length: 0))
        XCTAssertEqual(quoteCont?.replacement, "\n> ")
        let quoteExit = MarkdownFormatter.smartNewlinePatch(in: "> ", at: NSRange(location: 2, length: 0))
        XCTAssertEqual(quoteExit?.replacement, "")

        XCTAssertNil(MarkdownFormatter.smartNewlinePatch(in: "Plain paragraph", at: NSRange(location: 15, length: 0)))

        // Extended activeMarks detection
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "## Heading", at: NSRange(location: 5, length: 0)).contains(.heading))
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "1. Item", at: NSRange(location: 5, length: 0)).contains(.orderedList))
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "> Quote", at: NSRange(location: 4, length: 0)).contains(.blockquote))
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "~~del~~", at: NSRange(location: 3, length: 0)).contains(.strikethrough))
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "$x^2$", at: NSRange(location: 2, length: 0)).contains(.inlineMath))
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "{{c1::ans}}", at: NSRange(location: 7, length: 0)).contains(.cloze))
    }

    // MARK: - 3. CardEditorViewModel Lifecycle, Dirty Guard, Save & Add Another, Tags & Suspend

    @MainActor
    func testCardEditorViewModelLifecycleDirtyGuardSaveAndAddAnotherDeckTagsAndSuspend() async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Systems::Rust", color: "#5a47e8", nowMs: now - 100)
        let seedCard = try await store.createCard(
            deckId: deck.id,
            front: "Existing prompt",
            back: "Existing answer",
            tags: ["rust", "memory", "leech"],
            nowMs: now - 50
        )

        let appState = AppState(store: store)
        await appState.refreshAll()

        // 1. New card workflow + dirty tracking + deck tag suggestions + Save & Add Another
        let newVM = CardEditorViewModel(initialDeckId: deck.id, editingCard: nil)
        newVM.configureIfNeeded(decks: appState.decks)
        XCTAssertFalse(newVM.hasUnsavedChanges)
        XCTAssertFalse(newVM.canSave)

        await newVM.loadDeckTagPoolIfNeeded(store: store)
        XCTAssertEqual(newVM.suggestedDeckTags, ["memory", "rust"], "System tag 'leech' must be excluded from suggestions")

        newVM.front = "What does {{c1::Pin<P>}} guarantee?"
        newVM.back = "The pointee cannot move unless `Unpin`."
        XCTAssertTrue(newVM.hasUnsavedChanges)
        XCTAssertTrue(newVM.isClozeNote)
        XCTAssertEqual(newVM.clozeIndices, [1])
        XCTAssertTrue(newVM.canSave)

        // Comma-delimited tag input commits immediately & filters out of suggestions
        newVM.handleTagDraftChanged("rust, async")
        XCTAssertEqual(newVM.tags, ["rust"])
        XCTAssertEqual(newVM.newTagText, "async")
        XCTAssertEqual(newVM.suggestedDeckTags, [], "Needle 'async' filters out 'memory'")
        newVM.commitTagDraft()
        XCTAssertEqual(newVM.tags, ["rust", "async"])
        XCTAssertEqual(newVM.suggestedDeckTags, ["memory"])

        let saveAnotherOutcome = await newVM.save(addAnother: true, appState: appState, onSaved: nil)
        XCTAssertEqual(saveAnotherOutcome, .savedAndReset, "Save & Add Another must return .savedAndReset and keep sheet open")
        XCTAssertEqual(newVM.sessionSavedCount, 1)
        XCTAssertEqual(newVM.selectedDeckId, deck.id)
        XCTAssertEqual(newVM.front, "")
        XCTAssertEqual(newVM.back, "")
        XCTAssertTrue(newVM.tags.isEmpty)
        XCTAssertFalse(newVM.hasUnsavedChanges)
        XCTAssertFalse(newVM.hasTextSelection)
        XCTAssertFalse(newVM.isFormatPanelPresented)
        XCTAssertFalse(newVM.frontController.canUndo)
        XCTAssertFalse(newVM.frontController.canRedo)
        XCTAssertTrue(newVM.frontController.activeMarks.isEmpty)
        XCTAssertEqual(newVM.frontController.lastSelectedRange, NSRange(location: 0, length: 0))
        XCTAssertFalse(newVM.backController.canUndo)
        XCTAssertFalse(newVM.backController.canRedo)
        XCTAssertTrue(newVM.backController.activeMarks.isEmpty)
        XCTAssertEqual(newVM.backController.lastSelectedRange, NSRange(location: 0, length: 0))

        // Preview mode transitions: compact vs regular width
        newVM.togglePreview(isRegularWidth: false)
        XCTAssertEqual(newVM.previewMode, .preview)
        newVM.togglePreview(isRegularWidth: false)
        XCTAssertEqual(newVM.previewMode, .write)

        newVM.togglePreview(isRegularWidth: true)
        XCTAssertEqual(newVM.previewMode, .split)
        newVM.adaptPreviewModeForWidth(isRegularWidth: false)
        XCTAssertEqual(newVM.previewMode, .preview, "Shrinking from iPad regular to compact degrades split -> preview")
        newVM.adaptPreviewModeForWidth(isRegularWidth: true)
        XCTAssertEqual(newVM.previewMode, .split, "Expanding back to iPad regular restores preview -> split")

        // Audio MIME helper
        XCTAssertEqual(CardEditorViewModel.resolveAudioMime(for: URL(fileURLWithPath: "/tmp/a.mp3")), "audio/mpeg")
        XCTAssertEqual(CardEditorViewModel.resolveAudioMime(for: URL(fileURLWithPath: "/tmp/a.m4a")), "audio/mp4")
        XCTAssertEqual(CardEditorViewModel.resolveAudioMime(for: URL(fileURLWithPath: "/tmp/a.wav")), "audio/wav")

        // 2. Edit card workflow: suspend toggle, system leech tag separation & dirty detection
        var cardWithLeech = seedCard
        cardWithLeech.tags = ["rust", "memory", "leech"]
        let editVM = CardEditorViewModel(initialDeckId: deck.id, editingCard: cardWithLeech)
        editVM.configureIfNeeded(decks: appState.decks)
        XCTAssertFalse(editVM.hasUnsavedChanges)
        XCTAssertEqual(editVM.systemTags, ["leech"])
        XCTAssertEqual(editVM.userTags, ["rust", "memory"])
        XCTAssertEqual(editVM.reviewMetaSummary, "New card")

        await editVM.toggleSuspended(appState: appState, onSaved: nil)
        XCTAssertTrue(editVM.suspended)
        let reloaded = try await store.getCard(id: seedCard.id)
        XCTAssertEqual(reloaded?.suspended, true)
    }

    @MainActor
    func testBottomToolbarAndMediaMenuContextPolicies() {
        // 1. Bottom editor toolbar hides when no text field is active (e.g., Tags focused or unfocused)
        XCTAssertFalse(
            QuickCaptureSheet.shouldShowBottomToolbar(
                isEditingOcclusionMasks: false,
                isFullPreview: false,
                activeEditorField: nil
            ),
            "Toolbar must stay hidden when neither Front nor Back is active (including when Tags is focused)"
        )
        XCTAssertTrue(
            QuickCaptureSheet.shouldShowBottomToolbar(
                isEditingOcclusionMasks: false,
                isFullPreview: false,
                activeEditorField: .front
            )
        )
        XCTAssertTrue(
            QuickCaptureSheet.shouldShowBottomToolbar(
                isEditingOcclusionMasks: false,
                isFullPreview: false,
                activeEditorField: .back
            )
        )
        XCTAssertFalse(
            QuickCaptureSheet.shouldShowBottomToolbar(
                isEditingOcclusionMasks: false,
                isFullPreview: true,
                activeEditorField: .front,
                isFormatPanelPresented: true
            ),
            "Toolbar must hide in full preview mode"
        )
        XCTAssertTrue(
            QuickCaptureSheet.shouldShowBottomToolbar(
                isEditingOcclusionMasks: false,
                isFullPreview: false,
                activeEditorField: nil,
                isFormatPanelPresented: true
            ),
            "Toolbar remains visible while the Aa format panel is presented"
        )
        XCTAssertTrue(
            QuickCaptureSheet.shouldShowBottomToolbar(
                isEditingOcclusionMasks: true,
                isFullPreview: true,
                activeEditorField: nil
            ),
            "Occlusion mask editing toolbar must always show while editing masks"
        )

        // 2. Image Occlusion… in `+` media menu is restricted to new non-occlusion Front only
        XCTAssertTrue(
            QuickCaptureSheet.canShowImageOcclusionInMediaMenu(
                activeEditorField: .front,
                isEditing: false,
                isOcclusionNote: false
            )
        )
        XCTAssertFalse(
            QuickCaptureSheet.canShowImageOcclusionInMediaMenu(
                activeEditorField: .back,
                isEditing: false,
                isOcclusionNote: false
            ),
            "Image Occlusion must not appear in `+` media menu while Back/Answer is focused"
        )
        XCTAssertFalse(
            QuickCaptureSheet.canShowImageOcclusionInMediaMenu(
                activeEditorField: nil,
                isEditing: false,
                isOcclusionNote: false
            )
        )
        XCTAssertFalse(
            QuickCaptureSheet.canShowImageOcclusionInMediaMenu(
                activeEditorField: .front,
                isEditing: true,
                isOcclusionNote: false
            )
        )
        XCTAssertFalse(
            QuickCaptureSheet.canShowImageOcclusionInMediaMenu(
                activeEditorField: .front,
                isEditing: false,
                isOcclusionNote: true
            )
        )
        XCTAssertFalse(
            QuickCaptureSheet.canShowImageOcclusionInMediaMenu(
                activeEditorField: .front,
                isEditing: false,
                isOcclusionNote: false,
                isClozeNote: true
            ),
            "Image Occlusion must be hidden in `+` media menu on Cloze notes"
        )
    }

    // MARK: - 3b. Adversarial Review Regression Suite (TextKit 2, Formatter & ViewModel)

    @MainActor
    func testRefreshThemeForCurrentTraitsPreservesLiveMarkdownStylingWhenKeyUnchanged() throws {
        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(basePointSize: 16, baseFontWeight: .regular)
        tv.frame = CGRect(x: 0, y: 0, width: 353, height: 220)
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }

        let storage = try XCTUnwrap(tv.markdownStorage)
        tv.text = "# Heading\nUse **bold** and {{c1::cloze}}."
        let ns = storage.string as NSString
        let headingLoc = ns.range(of: "Heading").location
        let boldLoc = ns.range(of: "bold").location
        let clozeLoc = ns.range(of: "cloze").location

        // Verify styled before refresh
        let initialHeadingFont = try XCTUnwrap(storage.attribute(.font, at: headingLoc, effectiveRange: nil) as? UIFont)
        XCTAssertGreaterThan(initialHeadingFont.pointSize, storage.theme.bodyFont.pointSize)

        // Calling refreshThemeForCurrentTraits() with unchanged traits (e.g. sheet window attach)
        // must NOT overwrite storage attributes or wipe live Markdown styling.
        tv.refreshThemeForCurrentTraits()

        let afterHeadingFont = try XCTUnwrap(storage.attribute(.font, at: headingLoc, effectiveRange: nil) as? UIFont)
        let afterBoldFont = try XCTUnwrap(storage.attribute(.font, at: boldLoc, effectiveRange: nil) as? UIFont)
        let afterClozeBg = storage.attribute(.backgroundColor, at: clozeLoc, effectiveRange: nil) as? UIColor
        XCTAssertGreaterThan(afterHeadingFont.pointSize, storage.theme.bodyFont.pointSize, "Heading font must survive unchanged trait refresh")
        XCTAssertTrue(afterBoldFont.fontDescriptor.symbolicTraits.contains(.traitBold), "Bold styling must survive unchanged trait refresh")
        XCTAssertEqual(afterClozeBg, storage.theme.clozeBgColor, "Cloze highlight must survive unchanged trait refresh")

        // When trait collection genuinely changes to Dark mode, styling re-applies cleanly for Dark theme.
        tv.overrideUserInterfaceStyle = .dark
        tv.updateTraitsIfNeeded()
        tv.refreshThemeForCurrentTraits()
        XCTAssertEqual(storage.theme.key.userInterfaceStyle, .dark)
        let darkBoldFont = try XCTUnwrap(storage.attribute(.font, at: boldLoc, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(darkBoldFont.fontDescriptor.symbolicTraits.contains(.traitBold), "Bold styling must remain intact after Dark theme refresh")
    }

    func testSmartNewlinePatchIntMaxGuardNonEmptyMarkersAndFencedCodeBlocks() {
        // 1. Int.max ordered list must never trap with arithmetic overflow
        let maxLine = "\(Int.max). Overflow guard"
        let maxPatch = MarkdownFormatter.smartNewlinePatch(
            in: maxLine,
            at: NSRange(location: (maxLine as NSString).length, length: 0)
        )
        XCTAssertNil(maxPatch, "Int.max ordered list must return nil instead of overflowing")

        // 2. Caret immediately after marker on a NON-EMPTY line must split/continue, NOT delete marker
        let bulletMid = MarkdownFormatter.smartNewlinePatch(in: "- Hello world", at: NSRange(location: 2, length: 0))
        XCTAssertEqual(bulletMid?.replacement, "\n- ", "Pressing Return at `- |Hello world` must continue bullet")
        XCTAssertEqual(bulletMid?.replaceRange, NSRange(location: 2, length: 0))

        let orderedMid = MarkdownFormatter.smartNewlinePatch(in: "1. First", at: NSRange(location: 3, length: 0))
        XCTAssertEqual(orderedMid?.replacement, "\n2. ", "Pressing Return at `1. |First` must continue ordered list")
        XCTAssertEqual(orderedMid?.replaceRange, NSRange(location: 3, length: 0))

        let quoteMid = MarkdownFormatter.smartNewlinePatch(in: "> Quote", at: NSRange(location: 2, length: 0))
        XCTAssertEqual(quoteMid?.replacement, "\n> ", "Pressing Return at `> |Quote` must continue blockquote")
        XCTAssertEqual(quoteMid?.replaceRange, NSRange(location: 2, length: 0))

        // 3. Inside fenced code blocks (backtick & tilde), smart newline must NOT fire
        let fencedBacktick = "```markdown\n- item"
        XCTAssertNil(
            MarkdownFormatter.smartNewlinePatch(
                in: fencedBacktick,
                at: NSRange(location: (fencedBacktick as NSString).length, length: 0)
            ),
            "Smart newline must not fire inside ``` fenced code block"
        )
        let fencedTilde = "~~~\n1. step"
        XCTAssertNil(
            MarkdownFormatter.smartNewlinePatch(
                in: fencedTilde,
                at: NSRange(location: (fencedTilde as NSString).length, length: 0)
            ),
            "Smart newline must not fire inside ~~~ fenced code block"
        )
    }

    @MainActor
    func testIMECompositionPreservesMarkedTextAttributesAndFlushesOnUnmark() throws {
        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(basePointSize: 16, baseFontWeight: .regular)
        tv.frame = CGRect(x: 0, y: 0, width: 353, height: 200)
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }

        let storage = try XCTUnwrap(tv.markdownStorage)
        tv.text = "**pre** "
        tv.becomeFirstResponder()
        tv.selectedRange = NSRange(location: 8, length: 0)

        // Simulate active IME composition directly through UITextInput (`setMarkedText`)
        tv.setMarkedText("**kanji**", selectedRange: NSRange(location: 9, length: 0))
        XCTAssertTrue(storage.isComposingMarkedText, "Storage must track active IME composition")

        // Attach a sentinel marked-text underline attribute and trigger a character edit inside composition:
        // `processEditing()` must NOT wipe the marked-text underline while composition is active.
        let sentinelKey = NSAttributedString.Key("RemTestIMEMarkedSentinel")
        let markedStart = 8
        storage.beginEditing()
        storage.addAttribute(sentinelKey, value: true, range: NSRange(location: markedStart, length: 9))
        storage.endEditing()

        storage.replaceCharacters(in: NSRange(location: markedStart + 9, length: 0), with: "a")
        let preserved = storage.attribute(sentinelKey, at: markedStart, effectiveRange: nil) as? Bool
        XCTAssertEqual(preserved, true, "processEditing() must not wipe marked-text attributes during IME composition")

        // Ending composition (`unmarkText`) flushes deferred paragraph styling cleanly.
        tv.unmarkText()
        XCTAssertFalse(storage.isComposingMarkedText)
        XCTAssertNil(storage.markedTextRange)
        let kanjiLoc = (storage.string as NSString).range(of: "kanji").location
        let styledFont = try XCTUnwrap(storage.attribute(.font, at: kanjiLoc, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(styledFont.fontDescriptor.symbolicTraits.contains(.traitBold), "Deferred Markdown styling must flush cleanly when IME composition ends")
    }

    @MainActor
    func testIncrementalDirtyRangeCodeFenceAndMathBlockDeletionCutBackspaceUndoRecovery() throws {
        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(basePointSize: 16, baseFontWeight: .regular)
        tv.frame = CGRect(x: 0, y: 0, width: 353, height: 260)
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }

        let storage = try XCTUnwrap(tv.markdownStorage)

        // 1. Backspacing one backtick from an unclosed fence ` ```\n**bold** ` -> ` ``\n**bold** `
        // must expand dirtyRange to EOF and immediately restore bold styling on trailing lines.
        tv.text = "```\n**bold**"
        let boldLocBefore = (storage.string as NSString).range(of: "bold").location
        let fontInsideFence = try XCTUnwrap(storage.attribute(.font, at: boldLocBefore, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(fontInsideFence, storage.theme.codeFont, "Line after opening ``` must start styled as code")

        // Backspace the 3rd backtick
        storage.replaceCharacters(in: NSRange(location: 2, length: 1), with: "")
        let boldLocAfter = (storage.string as NSString).range(of: "bold").location
        let fontAfterBackspace = try XCTUnwrap(storage.attribute(.font, at: boldLocAfter, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(
            fontAfterBackspace.fontDescriptor.symbolicTraits.contains(.traitBold),
            "Deleting opening fence must immediately re-style trailing **bold** text"
        )
        XCTAssertNotEqual(fontAfterBackspace, storage.theme.codeFont)

        // 2. Cutting/deleting opening fence line via UITextView + Undo recovers code styling cleanly
        let controller = MarkdownFieldController()
        controller.textView = tv
        var doc = "```swift\nlet x = 1\n```\n**after**"
        let binding = Binding<String>(get: { doc }, set: { doc = $0 })
        tv.text = doc
        tv.becomeFirstResponder()

        let xLoc0 = (storage.string as NSString).range(of: "x = 1").location
        XCTAssertEqual(storage.attribute(.font, at: xLoc0, effectiveRange: nil) as? UIFont, storage.theme.codeFont)

        // Delete line 1 (` ```swift\n `) using undo-tracked UITextInput replace
        if let start = tv.position(from: tv.beginningOfDocument, offset: 0),
           let end = tv.position(from: start, offset: 9),
           let range = tv.textRange(from: start, to: end)
        {
            tv.replace(range, withText: "")
            doc = tv.text ?? ""
        }
        // Now line 2 (` ``` `) opens a fence, so `**after**` becomes code!
        let afterLocCut = (storage.string as NSString).range(of: "after").location
        XCTAssertEqual(
            storage.attribute(.font, at: afterLocCut, effectiveRange: nil) as? UIFont,
            storage.theme.codeFont,
            "After deleting opening fence line, trailing **after** falls inside remaining fence"
        )

        // Undo restores opening fence -> `**after**` recovers bold styling
        controller.undo(binding: binding)
        XCTAssertEqual(doc, "```swift\nlet x = 1\n```\n**after**")
        let afterLocUndo = (storage.string as NSString).range(of: "after").location
        let afterUndoFont = try XCTUnwrap(storage.attribute(.font, at: afterLocUndo, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(afterUndoFont.fontDescriptor.symbolicTraits.contains(.traitBold), "Undo of fence deletion must restore bold styling")

        // 3. Multi-line `$$` math block deletion also recovers trailing Markdown styling
        tv.text = "$$\nE = mc^2\n**bold**"
        let mathBoldLoc = (storage.string as NSString).range(of: "bold").location
        XCTAssertEqual(storage.attribute(.font, at: mathBoldLoc, effectiveRange: nil) as? UIFont, storage.theme.mathFont)
        storage.replaceCharacters(in: NSRange(location: 0, length: 3), with: "")
        let recoveredBoldLoc = (storage.string as NSString).range(of: "bold").location
        let recoveredBoldFont = try XCTUnwrap(storage.attribute(.font, at: recoveredBoldLoc, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(recoveredBoldFont.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    @MainActor
    func testMultiAttributeToggleInlineWrapperAndHeadingLevelZeroSingleUndo() throws {
        // 1. Multi-attribute stacking: select "Hello" -> Bold -> Italic -> ***Hello*** -> Bold toggle-off -> *Hello*
        let step1Patch = MarkdownFormatter.editPatch(for: .bold, to: "Hello world", selectedRange: NSRange(location: 0, length: 5))
        XCTAssertFalse(step1Patch.isPlaceholderSelection)
        let step1 = MarkdownFormatter.apply(.bold, to: "Hello world", selectedRange: NSRange(location: 0, length: 5))
        XCTAssertEqual(step1.text, "**Hello** world")
        XCTAssertEqual(step1.selectedRange, NSRange(location: 2, length: 5), "Wrapping selection must keep inner text selected")
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: step1.text, at: step1.selectedRange).contains(.bold))

        let step2 = MarkdownFormatter.apply(.italic, to: step1.text, selectedRange: step1.selectedRange)
        XCTAssertEqual(step2.text, "***Hello*** world")
        XCTAssertEqual(step2.selectedRange, NSRange(location: 3, length: 5))
        let stackedMarks = MarkdownFormatter.activeMarks(in: step2.text, at: step2.selectedRange)
        XCTAssertTrue(stackedMarks.contains(.bold))
        XCTAssertTrue(stackedMarks.contains(.italic))

        let step3 = MarkdownFormatter.apply(.bold, to: step2.text, selectedRange: step2.selectedRange)
        XCTAssertEqual(step3.text, "*Hello* world")
        XCTAssertEqual(step3.selectedRange, NSRange(location: 1, length: 5))

        // 2. Toggling off `.italic` on `***word***` (inner selection & outer selection) produces `**word**`
        let italicOffInner = MarkdownFormatter.apply(.italic, to: "***word***", selectedRange: NSRange(location: 3, length: 4))
        XCTAssertEqual(italicOffInner.text, "**word**")
        XCTAssertEqual(italicOffInner.selectedRange, NSRange(location: 2, length: 4))

        let italicOffOuter = MarkdownFormatter.apply(.italic, to: "***word***", selectedRange: NSRange(location: 0, length: 10))
        XCTAssertEqual(italicOffOuter.text, "**word**")

        // 3. `toggleHeading` with active single-line selection rewrites prefix in-place without splitting line
        let hSel = MarkdownFormatter.apply(.heading(level: 1), to: "## Hello world", selectedRange: NSRange(location: 3, length: 5))
        XCTAssertEqual(hSel.text, "# Hello world")
        XCTAssertEqual(hSel.selectedRange, NSRange(location: 2, length: 5), "Selection inside heading line must shift cleanly")

        let plainSelToH2 = MarkdownFormatter.apply(.heading(level: 2), to: "Hello world", selectedRange: NSRange(location: 6, length: 5))
        XCTAssertEqual(plainSelToH2.text, "## Hello world")
        XCTAssertEqual(plainSelToH2.selectedRange, NSRange(location: 9, length: 5))

        // 4. `heading(level: 0)` clears any H1–H6 in a SINGLE undo step, and is a no-op on plain text
        for level in 1...6 {
            let prefix = String(repeating: "#", count: level) + " "
            let input = "\(prefix)Heading \(level)"
            let cleared = MarkdownFormatter.apply(.heading(level: 0), to: input, selectedRange: NSRange(location: (input as NSString).length, length: 0))
            XCTAssertEqual(cleared.text, "Heading \(level)", "heading(level: 0) must clear H\(level)")
        }

        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(basePointSize: 16, baseFontWeight: .regular)
        tv.frame = CGRect(x: 0, y: 0, width: 353, height: 180)
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }

        let controller = MarkdownFieldController()
        controller.textView = tv
        var text = "#### Deep heading"
        let binding = Binding<String>(get: { text }, set: { text = $0 })
        tv.text = text
        tv.becomeFirstResponder()
        tv.selectedRange = NSRange(location: 5, length: 4) // "Deep"
        controller.apply(.heading(level: 0), binding: binding)
        XCTAssertEqual(text, "Deep heading")
        XCTAssertTrue(controller.canUndo)
        controller.undo(binding: binding)
        XCTAssertEqual(text, "#### Deep heading", "Single undo step must restore H4 prefix")

        // No-op on plain text must not push a bogus undo action
        tv.undoManager?.removeAllActions()
        text = "Plain body"
        tv.text = text
        tv.selectedRange = NSRange(location: 0, length: 5)
        controller.refreshUndoState()
        XCTAssertFalse(controller.canUndo)
        controller.apply(.heading(level: 0), binding: binding)
        XCTAssertEqual(text, "Plain body")
        XCTAssertFalse(controller.canUndo, "heading(level: 0) on plain line must not push an empty undo action")
    }

    @MainActor
    func testMultilineMathBlockStylingHeadingItalicAndActiveMarksParity() throws {
        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(basePointSize: 16, baseFontWeight: .regular)
        tv.frame = CGRect(x: 0, y: 0, width: 353, height: 300)
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }
        let storage = try XCTUnwrap(tv.markdownStorage)

        let doc = """
        # *Italic Heading*
        -  
        $$
        E = mc^2
        *not italic*
        $$
        $$x^2$$   
        **after**
        """
        tv.text = doc
        let ns = storage.string as NSString

        // 1. Heading italic preserves heading point size
        let headingItalicLoc = ns.range(of: "Italic Heading").location
        let headingItalicFont = try XCTUnwrap(storage.attribute(.font, at: headingItalicLoc, effectiveRange: nil) as? UIFont)
        XCTAssertGreaterThan(headingItalicFont.pointSize, storage.theme.bodyFont.pointSize, "Italic inside H1 must preserve H1 point size")
        XCTAssertTrue(headingItalicFont.fontDescriptor.symbolicTraits.contains(.traitItalic))

        // 2. `"-  "` stays a bullet item (not horizontal rule requiring >= 3 markers)
        let bulletLineLoc = ns.range(of: "-  ").location
        XCTAssertEqual(
            storage.attribute(.foregroundColor, at: bulletLineLoc, effectiveRange: nil) as? UIColor,
            storage.theme.accentColor,
            "`-  ` must style as a bullet marker, not a horizontal rule"
        )

        // 3. Multi-line `$$` math block styles interior with mathFont/mathBgColor without inline italic corruption
        let eqLoc = ns.range(of: "E = mc^2").location
        let starInMathLoc = ns.range(of: "not italic").location
        XCTAssertEqual(storage.attribute(.font, at: eqLoc, effectiveRange: nil) as? UIFont, storage.theme.mathFont)
        XCTAssertEqual(storage.attribute(.backgroundColor, at: eqLoc, effectiveRange: nil) as? UIColor, storage.theme.mathBgColor)
        XCTAssertEqual(storage.attribute(.font, at: starInMathLoc, effectiveRange: nil) as? UIFont, storage.theme.mathFont)

        // 4. Single-line `$$x^2$$   ` with trailing spaces styles as display math
        let singleMathLoc = ns.range(of: "x^2").location
        XCTAssertEqual(storage.attribute(.font, at: singleMathLoc, effectiveRange: nil) as? UIFont, storage.theme.mathFont)

        // 5. Trailing `**after**` after closing `$$` styles normally as bold
        let afterLoc = ns.range(of: "after").location
        let afterFont = try XCTUnwrap(storage.attribute(.font, at: afterLoc, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(afterFont.fontDescriptor.symbolicTraits.contains(.traitBold))

        // 6. `activeMarks` parity checks
        let codeDoc = "```swift\n# comment\n- bullet\n*italic*\n```"
        let commentLoc = (codeDoc as NSString).range(of: "comment").location
        let codeBulletLoc = (codeDoc as NSString).range(of: "bullet").location
        let codeItalicLoc = (codeDoc as NSString).range(of: "italic").location
        XCTAssertEqual(MarkdownFormatter.activeMarks(in: codeDoc, at: NSRange(location: commentLoc, length: 0)), [.codeBlock])
        XCTAssertEqual(MarkdownFormatter.activeMarks(in: codeDoc, at: NSRange(location: codeBulletLoc, length: 0)), [.codeBlock])
        XCTAssertEqual(MarkdownFormatter.activeMarks(in: codeDoc, at: NSRange(location: codeItalicLoc, length: 0)), [.codeBlock])

        // Inline code suppresses bold/italic/math
        let inlineCodeDoc = "Use `**bold** $x^2$` here"
        let innerCodeLoc = (inlineCodeDoc as NSString).range(of: "bold").location
        XCTAssertEqual(MarkdownFormatter.activeMarks(in: inlineCodeDoc, at: NSRange(location: innerCodeLoc, length: 0)), [.inlineCode])

        // Currency `$5 and $10` must NOT report `.inlineMath`
        let currency = "Costs $5 and $10 total"
        let andLoc = (currency as NSString).range(of: "and").location
        XCTAssertFalse(
            MarkdownFormatter.activeMarks(in: currency, at: NSRange(location: andLoc, length: 0)).contains(.inlineMath),
            "Currency `$5 and $10` must not trigger .inlineMath"
        )

        // Full-token selection `**word**`, `*word*`, `***word***`, `~~word~~`
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "**word**", at: NSRange(location: 0, length: 8)).contains(.bold))
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "*word*", at: NSRange(location: 0, length: 6)).contains(.italic))
        let tripleFull = MarkdownFormatter.activeMarks(in: "***word***", at: NSRange(location: 0, length: 10))
        XCTAssertTrue(tripleFull.contains(.bold) && tripleFull.contains(.italic))
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: "~~word~~", at: NSRange(location: 0, length: 8)).contains(.strikethrough))

        // Bare `>\n` reports `.blockquote`
        XCTAssertTrue(MarkdownFormatter.activeMarks(in: ">\n", at: NSRange(location: 1, length: 0)).contains(.blockquote))
    }

    @MainActor
    func testViewModelRegressionsSuspendPreservationUppercaseOcclusionGuardsAndColdLaunchDecks() async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Systems::Kernel", color: "#5a47e8", nowMs: now - 200)
        let card = try await store.createCard(
            deckId: deck.id,
            front: "Original front",
            back: "Original back",
            tags: ["kernel"],
            nowMs: now - 100
        )

        let appState = AppState(store: store)
        await appState.refreshAll()

        // 1. Edit-mode `save()` must pass `suspended: nil` so concurrent suspend state is NOT clobbered
        let editVM = CardEditorViewModel(initialDeckId: deck.id, editingCard: card)
        editVM.configureIfNeeded(decks: appState.decks)
        XCTAssertFalse(editVM.suspended)

        // Simulate concurrent suspend from another device directly in store
        _ = try await store.updateCard(
            id: card.id,
            front: nil,
            back: nil,
            tags: nil,
            suspended: true,
            nowMs: now - 50
        )

        editVM.front = "Updated front"
        let editOutcome = await editVM.save(addAnother: false, appState: appState, onSaved: nil)
        XCTAssertEqual(editOutcome, .dismiss)
        let reloaded = try await store.getCard(id: card.id)
        XCTAssertEqual(reloaded?.front, "Updated front")
        XCTAssertEqual(reloaded?.suspended, true, "Edit-mode save() must pass suspended: nil and never clobber concurrent suspend state")

        // 2. Uppercase `REM-OCCLUSION` fence recognition & `applyFormat` guard on occlusion front
        let hash = String(repeating: "b", count: 64)
        let upperOccDoc = """
        Diagram Title

        ```REM-OCCLUSION
        {"v":1,"image":"asset:\(hash)","mode":"hide_all","masks":[{"id":1,"type":"rect","x":0.1,"y":0.1,"w":0.2,"h":0.2}]}
        ```
        """
        let occVM = CardEditorViewModel(initialDeckId: deck.id, editingCard: nil)
        occVM.configureIfNeeded(decks: appState.decks)
        occVM.front = upperOccDoc
        XCTAssertTrue(occVM.isOcclusionNote, "Uppercase REM-OCCLUSION fence must be recognized")
        XCTAssertNotNil(occVM.occlusionDoc)
        XCTAssertEqual(occVM.occlusionIndices, [1])

        // `applyFormat` must be guarded on occlusion front so JSON fence can never be corrupted
        occVM.activeEditorField = .front
        occVM.lastActiveField = .front
        let frontBeforeFormat = occVM.front
        occVM.applyFormat(.bold)
        XCTAssertEqual(occVM.front, frontBeforeFormat, "applyFormat must not mutate front on occlusion notes")

        // 3. `cancelOcclusionMaskEditing` after replacing image leaves no ghost attachment
        let doc = try XCTUnwrap(occVM.occlusionDoc)
        occVM.attachedAssetHashes = [hash]
        occVM.openInSheetOcclusion(doc: doc)
        let occState = try XCTUnwrap(occVM.occlusionEditorState)
        let replacementHash = String(repeating: "c", count: 64)
        occState.replaceImage(hash: replacementHash)
        occVM.cancelOcclusionMaskEditing(store: store)
        XCTAssertNil(occVM.occlusionEditorState)
        XCTAssertEqual(occVM.attachedAssetHashes, [hash], "Cancelling occlusion photo replacement must leave no ghost attachment")

        // 4. Cold-launch `updateAvailableDecks` populates `selectedDeckId` without falsely marking dirty
        let coldVM = CardEditorViewModel(initialDeckId: nil, editingCard: nil)
        coldVM.configureIfNeeded(decks: [])
        XCTAssertTrue(coldVM.didConfigure)
        XCTAssertEqual(coldVM.selectedDeckId, "")
        XCTAssertFalse(coldVM.hasUnsavedChanges)
        coldVM.updateAvailableDecks(appState.decks)
        XCTAssertEqual(coldVM.selectedDeckId, appState.decks.first?.id, "updateAvailableDecks must populate selectedDeckId when decks arrive")
        XCTAssertFalse(coldVM.selectedDeckId.isEmpty)
        XCTAssertFalse(coldVM.hasUnsavedChanges, "Populating selectedDeckId on cold launch must not mark card dirty")

        // 5. `deleteCard` `isSaving` concurrency guard
        let deleteGuardVM = CardEditorViewModel(initialDeckId: deck.id, editingCard: card)
        deleteGuardVM.configureIfNeeded(decks: appState.decks)
        deleteGuardVM.isSaving = true
        let blockedDelete = await deleteGuardVM.deleteCard(appState: appState, onSaved: nil)
        XCTAssertFalse(blockedDelete, "deleteCard must refuse to run while isSaving == true")
        let stillThere = try await store.getCard(id: card.id)
        XCTAssertNotNil(stillThere, "Card must still exist when deleteCard was guarded by isSaving")

        // 6. Unfocused Format Panel keeps `effectiveController` & Undo/Redo working
        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(basePointSize: 16, baseFontWeight: .regular)
        tv.frame = CGRect(x: 0, y: 0, width: 353, height: 180)
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }
        let panelVM = CardEditorViewModel(initialDeckId: deck.id, editingCard: nil)
        panelVM.configureIfNeeded(decks: appState.decks)
        panelVM.frontController.textView = tv
        panelVM.front = "Hello world"
        tv.text = panelVM.front
        tv.becomeFirstResponder()
        tv.selectedRange = NSRange(location: 0, length: 5)
        panelVM.activeEditorField = .front
        panelVM.lastActiveField = .front
        panelVM.applyFormat(.bold)
        XCTAssertEqual(panelVM.front, "**Hello** world")

        // Dismiss keyboard while opening Format Panel -> activeEditorField becomes nil, but effectiveController stays frontController
        tv.resignFirstResponder()
        panelVM.activeEditorField = nil
        panelVM.isFormatPanelPresented = true
        XCTAssertEqual(panelVM.effectiveEditorField, .front)
        XCTAssertTrue(panelVM.activeCanUndo, "Undo must stay enabled while Format Panel is open with keyboard dismissed")
        panelVM.performUndo()
        XCTAssertEqual(panelVM.front, "Hello world", "performUndo must work while Format Panel is open")
        XCTAssertTrue(panelVM.activeCanRedo, "Redo must become enabled after undo while Format Panel is open")
        panelVM.performRedo()
        XCTAssertEqual(panelVM.front, "**Hello** world", "performRedo must work while Format Panel is open")
    }

    // MARK: - 4. Visual Render Matrix: iPhone Cloze/Preview, iPad Split Live Preview, Slide Over & AX-XL

    @MainActor
    func testRedesignedCardEditorRendersCleanlyAcrossIPhonePreviewIPadSplitAndSlideOver() async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Systems::Consensus", color: "#5a47e8", nowMs: now - 200)
        _ = try await store.createCard(
            deckId: deck.id,
            front: "Seed tag host",
            back: "Seed back",
            tags: ["raft", "distributed", "quorum"],
            nowMs: now - 150
        )
        let clozeCards = try await store.createCardOrCloze(
            deckId: deck.id,
            front: "## Election Safety\nIn Raft, a candidate wins only if its log is at least as {{c1::up-to-date::term + length}} as a majority, compared by {{c2::last term, then log length}}.",
            back: "Prevents a stale follower from overwriting **committed entries** (`§5.4.1`) with $O(n)$ messages.",
            tags: ["raft"],
            nowMs: now - 100
        )
        let clozeCard = try XCTUnwrap(clozeCards.first)

        let appState = AppState(store: store)
        await appState.refreshAll()

        let iPhoneSize = CGSize(width: 393, height: 852)
        let iPhone375Size = CGSize(width: 375, height: 667)
        let formatPanelSize = CGSize(width: 393, height: 390)
        let iPadSplitSize = CGSize(width: 960, height: 820)
        let slideOverSize = CGSize(width: 320, height: 852)

        // 1. iPhone Cloze Edit with Active Zero-Scroll Liquid Glass Toolbar & Bear-Style WYSIWYG (Light & Dark)
        let phoneToolbarLight = try await renderView(
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: deck.id,
                editingCard: clozeCard,
                onSaved: nil,
                initialActiveField: .front
            ),
            size: iPhoneSize,
            style: .light,
            horizontalSizeClass: .compact
        )
        let phoneToolbarDark = try await renderView(
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: deck.id,
                editingCard: clozeCard,
                onSaved: nil,
                initialActiveField: .front
            ),
            size: iPhoneSize,
            style: .dark,
            horizontalSizeClass: .compact
        )
        assertNonBlankRenderedImage(phoneToolbarLight, label: "iPhone toolbar light")
        assertNonBlankRenderedImage(phoneToolbarDark, label: "iPhone toolbar dark")
        XCTAssertGreaterThan(meanLuminance(of: phoneToolbarLight), meanLuminance(of: phoneToolbarDark) + 60)
        exportIfConfigured(phoneToolbarLight, filename: "redesign-iphone-toolbar-light.png")
        exportIfConfigured(phoneToolbarDark, filename: "redesign-iphone-toolbar-dark.png")

        // 1b. 375pt iPhone SE/mini worst-case compact toolbar: activeCanRedo == true AND software keyboard visible
        let compactMetrics375 = RemViewportMetrics(
            width: iPhone375Size.width,
            unobstructedHeight: iPhone375Size.height
        )
        let worstCaseToolbar375 = RemUnifiedCapsuleToolbar(
            metrics: compactMetrics375,
            accessibilityLabel: "Editor toolbar",
            centerScrollsOnCompact: true
        ) {
            HStack(spacing: 0) {
                RemToolbarIconButton(systemName: "arrow.uturn.backward", label: "Undo", barHeight: compactMetrics375.barHeight, compact: true) {}
                RemToolbarIconButton(systemName: "arrow.uturn.forward", label: "Redo", barHeight: compactMetrics375.barHeight, compact: true) {}
            }
        } center: {
            HStack(spacing: 2) {
                RemToolbarIconButton(text: "Aa", label: "Format text", barHeight: compactMetrics375.barHeight, compact: true) {}
                RemToolbarIconButton(text: "[…]", monospaced: true, label: "Insert cloze deletion", barHeight: compactMetrics375.barHeight, compact: true) {}
                RemToolbarIconButton(systemName: "plus", label: "Insert media", barHeight: compactMetrics375.barHeight, compact: true) {}
            }
        } trailing: {
            HStack(spacing: 0) {
                RemToolbarDivider()
                RemToolbarPillButton(title: nil, systemImage: "arrow.down", accessibilityLabel: "Jump to Answer", barHeight: compactMetrics375.barHeight) {}
                RemToolbarIconButton(systemName: "keyboard.chevron.compact.down", label: "Hide keyboard", barHeight: compactMetrics375.barHeight, compact: true) {}
            }
        }
        let toolbar375Image = try await renderView(
            VStack {
                Spacer()
                worstCaseToolbar375
            }
            .background(RemColor.bg),
            size: CGSize(width: 375, height: 120),
            style: .light,
            horizontalSizeClass: .compact,
            disableSafeArea: true
        )
        assertNonBlankRenderedImage(toolbar375Image, label: "375pt worst-case toolbar (Undo+Redo+Aa+Cloze+Plus+Jump+HideKB)")
        exportIfConfigured(toolbar375Image, filename: "redesign-iphone-375-toolbar-redo-light.png")

        // 2. Tactile Apple Notes–Style Aa Format Panel (Light, Dark, and .xxLarge Dynamic Type)
        let panelVM = CardEditorViewModel(initialDeckId: deck.id, editingCard: clozeCard)
        panelVM.configureIfNeeded(decks: appState.decks)
        panelVM.activeEditorField = .front
        panelVM.lastActiveField = .front
        panelVM.isFormatPanelPresented = true
        panelVM.front = "## **Election Safety**\nIn Raft, a candidate wins only if its log is at least as {{c1::up-to-date::term + length}} as a majority."
        panelVM.frontController.refreshActiveMarks(text: panelVM.front, range: NSRange(location: 8, length: 0))

        let formatPanelLight = try await renderView(
            CardEditorFormatPanel(viewModel: panelVM),
            size: formatPanelSize,
            style: .light,
            horizontalSizeClass: .compact,
            disableSafeArea: true
        )
        let formatPanelDark = try await renderView(
            CardEditorFormatPanel(viewModel: panelVM),
            size: formatPanelSize,
            style: .dark,
            horizontalSizeClass: .compact,
            disableSafeArea: true
        )
        let formatPanelXXLarge = try await renderView(
            CardEditorFormatPanel(viewModel: panelVM),
            size: CGSize(width: 375, height: 430),
            style: .light,
            horizontalSizeClass: .compact,
            contentSizeCategory: .extraExtraLarge,
            dynamicTypeSize: .xxLarge,
            disableSafeArea: true
        )
        assertNonBlankRenderedImage(formatPanelLight, label: "Format Panel light")
        assertNonBlankRenderedImage(formatPanelDark, label: "Format Panel dark")
        assertNonBlankRenderedImage(formatPanelXXLarge, label: "Format Panel xxLarge (375pt)")
        XCTAssertGreaterThan(meanLuminance(of: formatPanelLight), meanLuminance(of: formatPanelDark) + 60)
        exportIfConfigured(formatPanelLight, filename: "redesign-iphone-format-panel-light.png")
        exportIfConfigured(formatPanelDark, filename: "redesign-iphone-format-panel-dark.png")
        exportIfConfigured(formatPanelXXLarge, filename: "redesign-iphone-format-panel-xxl-light.png")

        // 3. iPhone Interactive Preview (Light)
        let phonePreviewLight = try await renderView(
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: deck.id,
                editingCard: clozeCard,
                onSaved: nil,
                initialPreviewMode: .preview
            ),
            size: iPhoneSize,
            style: .light,
            horizontalSizeClass: .compact
        )
        assertNonBlankRenderedImage(phonePreviewLight, label: "iPhone interactive preview light")
        exportIfConfigured(phonePreviewLight, filename: "redesign-iphone-preview-light.png")

        // 4. iPad Side-by-Side Live Split Preview with Centered Liquid Glass Toolbar (Light & Dark)
        let iPadSplitLight = try await renderView(
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: deck.id,
                editingCard: clozeCard,
                onSaved: nil,
                initialPreviewMode: .split,
                initialActiveField: .front
            ),
            size: iPadSplitSize,
            style: .light,
            horizontalSizeClass: .regular
        )
        let iPadSplitDark = try await renderView(
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: deck.id,
                editingCard: clozeCard,
                onSaved: nil,
                initialPreviewMode: .split,
                initialActiveField: .front
            ),
            size: iPadSplitSize,
            style: .dark,
            horizontalSizeClass: .regular
        )
        assertNonBlankRenderedImage(iPadSplitLight, label: "iPad split light")
        assertNonBlankRenderedImage(iPadSplitDark, label: "iPad split dark")
        XCTAssertGreaterThan(meanLuminance(of: iPadSplitLight), meanLuminance(of: iPadSplitDark) + 60)
        exportIfConfigured(iPadSplitLight, filename: "redesign-ipad-split-light.png")
        exportIfConfigured(iPadSplitDark, filename: "redesign-ipad-split-dark.png")

        // 5. iPad Slide Over (320pt, with active narrow toolbar) & AX-XL Dynamic Type WITH active field
        let slideOverLight = try await renderView(
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: deck.id,
                editingCard: clozeCard,
                onSaved: nil,
                initialActiveField: .front
            ),
            size: slideOverSize,
            style: .light,
            horizontalSizeClass: .compact
        )
        assertNonBlankRenderedImage(slideOverLight, label: "iPad Slide Over 320pt light")
        exportIfConfigured(slideOverLight, filename: "redesign-slideover-light.png")

        let axXlLight = try await renderView(
            QuickCaptureSheet(
                appState: appState,
                initialDeckId: deck.id,
                editingCard: clozeCard,
                onSaved: nil,
                initialActiveField: .front
            ),
            size: iPhone375Size,
            style: .light,
            horizontalSizeClass: .compact,
            contentSizeCategory: .accessibilityExtraLarge,
            dynamicTypeSize: .accessibility2
        )
        assertNonBlankRenderedImage(axXlLight, label: "iPhone 375pt AX-XL with active field")
        exportIfConfigured(axXlLight, filename: "redesign-iphone-axxl-light.png")
    }

    // MARK: - Hosting & Image Inspection Helpers

    @MainActor
    private func renderView<V: View>(
        _ view: V,
        size: CGSize,
        style: UIUserInterfaceStyle,
        horizontalSizeClass: UIUserInterfaceSizeClass,
        contentSizeCategory: UIContentSizeCategory = .large,
        dynamicTypeSize: DynamicTypeSize = .large,
        disableSafeArea: Bool = false
    ) async throws -> UIImage {
        let wrapped = view
            .environment(\.horizontalSizeClass, horizontalSizeClass == .regular ? .regular : .compact)
            .environment(\.colorScheme, style == .dark ? .dark : .light)
            .environment(\.dynamicTypeSize, dynamicTypeSize)

        let controller = UIHostingController(rootView: wrapped)
        if disableSafeArea {
            controller.safeAreaRegions = []
        }
        controller.overrideUserInterfaceStyle = style
        controller.traitOverrides.userInterfaceStyle = style
        controller.traitOverrides.horizontalSizeClass = horizontalSizeClass
        controller.traitOverrides.preferredContentSizeCategory = contentSizeCategory

        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let hostSize = disableSafeArea
            ? CGSize(width: max(size.width, 393), height: max(size.height + 240, 852))
            : size
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(origin: .zero, size: hostSize))
        window.frame = CGRect(origin: .zero, size: hostSize)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.userInterfaceStyle = style
        window.traitOverrides.horizontalSizeClass = horizontalSizeClass
        window.traitOverrides.preferredContentSizeCategory = contentSizeCategory

        let captureView: UIView
        if disableSafeArea {
            let container = UIViewController()
            container.overrideUserInterfaceStyle = style
            container.traitOverrides.userInterfaceStyle = style
            container.traitOverrides.horizontalSizeClass = horizontalSizeClass
            container.traitOverrides.preferredContentSizeCategory = contentSizeCategory
            container.view.frame = CGRect(origin: .zero, size: hostSize)
            container.addChild(controller)
            controller.view.frame = CGRect(x: 0, y: 140, width: size.width, height: size.height)
            container.view.addSubview(controller.view)
            controller.didMove(toParent: container)
            window.rootViewController = container
            captureView = controller.view
        } else {
            window.rootViewController = controller
            controller.view.frame = CGRect(origin: .zero, size: size)
            captureView = window
        }

        window.makeKeyAndVisible()
        defer {
            controller.view.endEditing(true)
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
            CATransaction.flush()
        }

        window.setNeedsLayout()
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(260))
        window.setNeedsLayout()
        window.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            if !captureView.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true) {
                captureView.layer.render(in: ctx.cgContext)
            }
        }
        XCTAssertEqual(image.size.width, size.width, accuracy: 2.0)
        XCTAssertEqual(image.size.height, size.height, accuracy: 2.0)
        return image
    }

    private func meanLuminance(of image: UIImage) -> Double {
        guard let cgImage = image.cgImage else { return 0 }
        let sampleW = min(64, cgImage.width)
        let sampleH = min(64, cgImage.height)
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
        var sum = 0.0
        let count = sampleW * sampleH
        for i in 0..<count {
            let o = i * 4
            sum += 0.2126 * Double(pixels[o]) + 0.7152 * Double(pixels[o + 1]) + 0.0722 * Double(pixels[o + 2])
        }
        return count > 0 ? sum / Double(count) : 0
    }

    private func assertNonBlankRenderedImage(
        _ image: UIImage,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let cgImage = image.cgImage else {
            XCTFail("\(label): missing CGImage", file: file, line: line)
            return
        }
        let sampleW = min(64, cgImage.width)
        let sampleH = min(64, cgImage.height)
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("\(label): failed to create sampling CGContext", file: file, line: line)
            return
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
        let count = sampleW * sampleH
        var minLum = 255.0
        var maxLum = 0.0
        var sum = 0.0
        var sumSq = 0.0
        for i in 0..<count {
            let o = i * 4
            let lum = 0.2126 * Double(pixels[o]) + 0.7152 * Double(pixels[o + 1]) + 0.0722 * Double(pixels[o + 2])
            minLum = min(minLum, lum)
            maxLum = max(maxLum, lum)
            sum += lum
            sumSq += lum * lum
        }
        let mean = sum / Double(max(1, count))
        let stdDev = sqrt(max(0, (sumSq / Double(max(1, count))) - (mean * mean)))
        XCTAssertGreaterThan(maxLum - minLum, 25.0, "\(label): rendered image appears blank or flat (range=\(maxLum - minLum))", file: file, line: line)
        XCTAssertGreaterThan(stdDev, 4.0, "\(label): rendered image lacks expected visual content variance (stdDev=\(stdDev))", file: file, line: line)
    }

    private func exportIfConfigured(_ image: UIImage, filename: String) {
        guard let dir = ProcessInfo.processInfo.environment["REM_RENDER_SCREENSHOT_DIR"],
              !dir.isEmpty,
              let png = image.pngData() else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? png.write(to: url.appendingPathComponent(filename), options: .atomic)
    }
}
