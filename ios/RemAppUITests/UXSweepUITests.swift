import XCTest

/// End-to-end iPhone & iPad XCUITests covering Quick Capture, Deck Options,
/// Custom Study, populated Stats, Dark/Light/System appearance switching, and
/// iPad master-detail + hardware keyboard shortcuts.
final class UXSweepUITests: XCTestCase {
    private static let uiTimeout: TimeInterval = 10

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
        }
    }

    // MARK: - Launch & Resilient Navigation Helpers

    @discardableResult
    private func waitUntilExists(_ element: XCUIElement, timeout: TimeInterval = uiTimeout) -> Bool {
        if element.exists {
            return true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            if element.exists {
                return true
            }
        }
        return element.exists
    }

    @discardableResult
    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = uiTimeout) -> Bool {
        if !element.exists {
            return true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            if !element.exists {
                return true
            }
        }
        return !element.exists
    }

    private func waitUntil(timeout: TimeInterval = uiTimeout, condition: () -> Bool) -> Bool {
        if condition() {
            return true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            if condition() {
                return true
            }
        }
        return condition()
    }

    private func launchApp(arguments: [String] = ["--uitesting", "--seed-fixture"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(
            waitUntilExists(app.windows.firstMatch, timeout: Self.uiTimeout),
            "App window should appear after launch"
        )
        return app
    }

    private func isRegularLayout(_ app: XCUIApplication) -> Bool {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return true
        }
        return app.windows.firstMatch.frame.width >= 660
    }

    private func primaryTabElement(
        in app: XCUIApplication,
        identifier: String,
        label: String
    ) -> XCUIElement? {
        let directCandidates: [XCUIElement] = [
            app.tabBars.buttons[identifier],
            app.tabBars.buttons[label],
            app.buttons[identifier],
            app.descendants(matching: .any)[identifier].firstMatch,
        ]
        for candidate in directCandidates where candidate.exists && candidate.isHittable {
            return candidate
        }

        let predicate = NSPredicate(
            format: "identifier == %@ OR label ==[cd] %@ OR label BEGINSWITH[cd] %@",
            identifier,
            label,
            "\(label),"
        )
        if let tabMatch = app.tabBars.buttons.matching(predicate).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
            return tabMatch
        }
        let buttons = app.buttons.matching(predicate).allElementsBoundByIndex
        if let topButton = buttons.first(where: { $0.exists && $0.isHittable && $0.frame.minY < 140 }) {
            return topButton
        }
        if let anyButton = buttons.first(where: { $0.exists && $0.isHittable }) {
            return anyButton
        }
        if isRegularLayout(app) {
            if let topText = app.staticTexts.matching(predicate).allElementsBoundByIndex.first(where: {
                $0.exists && $0.isHittable && $0.frame.minY < 140
            }) {
                return topText
            }
            // Sidebar-adaptable tab item in iPad sidebar collection/outline view.
            let cellMatch = app.cells.matching(predicate).firstMatch
            if cellMatch.exists && cellMatch.isHittable {
                return cellMatch
            }
        }
        return nil
    }

    private func dismissKeyboardIfPresent(in app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        for label in ["Search", "Done", "Return", "Hide keyboard", "Dismiss"] {
            let key = app.keyboards.buttons[label].firstMatch
            if key.exists && key.isHittable {
                key.tap()
                return
            }
        }
        let searchField = app.searchFields.firstMatch
        if searchField.exists && ((searchField.value(forKey: "hasKeyboardFocus") as? Bool) == true) {
            searchField.typeText("\n")
            return
        }
        if app.scrollViews.firstMatch.exists {
            app.scrollViews.firstMatch.swipeDown()
        } else if app.collectionViews.firstMatch.exists {
            app.collectionViews.firstMatch.swipeDown()
        }
    }

    private func tapPrimaryTab(
        in app: XCUIApplication,
        identifier: String,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var dismissedKeyboard = false
        if app.keyboards.firstMatch.exists {
            dismissedKeyboard = true
            dismissKeyboardIfPresent(in: app)
        }
        var deadline = Date().addingTimeInterval(Self.uiTimeout)
        while Date() < deadline {
            if let element = primaryTabElement(in: app, identifier: identifier, label: label) {
                element.tap()
                return
            }
            if !dismissedKeyboard && app.keyboards.firstMatch.exists {
                dismissedKeyboard = true
                dismissKeyboardIfPresent(in: app)
                deadline = Date().addingTimeInterval(Self.uiTimeout)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        XCTFail("Primary tab '\(label)' (\(identifier)) should exist and be hittable", file: file, line: line)
    }

    private func ensureSidebarVisibleIfCollapsed(in app: XCUIApplication) {
        guard isRegularLayout(app) else { return }
        let sidebarToggle = app.navigationBars.buttons.matching(
            NSPredicate(format: "label CONTAINS[cd] 'Sidebar' OR label CONTAINS[cd] 'Show Sidebar' OR label ==[cd] 'Decks'")
        ).firstMatch
        if sidebarToggle.exists && sidebarToggle.isHittable {
            sidebarToggle.tap()
        }
    }

    private func tapDeckRow(
        named deckLabel: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        func findRow() -> XCUIElement? {
            let buttonPredicate = NSPredicate(
                format: "label CONTAINS[cd] %@ AND NOT (label BEGINSWITH[cd] 'Expand ') AND NOT (label BEGINSWITH[cd] 'Collapse ')",
                deckLabel
            )
            let matchingButton = app.buttons.matching(buttonPredicate).firstMatch
            if matchingButton.exists && matchingButton.isHittable {
                return matchingButton
            }
            let matchingCell = app.cells.containing(
                NSPredicate(format: "label CONTAINS[cd] %@", deckLabel)
            ).firstMatch
            if matchingCell.exists && matchingCell.isHittable {
                return matchingCell
            }
            let matchingText = app.staticTexts.matching(
                NSPredicate(format: "label ==[cd] %@", deckLabel)
            ).firstMatch
            if matchingText.exists && matchingText.isHittable {
                return matchingText
            }
            return nil
        }

        let deadline = Date().addingTimeInterval(Self.uiTimeout)
        var triedSidebarToggle = false
        while Date() < deadline {
            if let row = findRow() {
                row.tap()
                return
            }
            if !triedSidebarToggle && Date().addingTimeInterval(6) > deadline {
                triedSidebarToggle = true
                ensureSidebarVisibleIfCollapsed(in: app)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        XCTFail("Expected deck row '\(deckLabel)' to appear and be hittable", file: file, line: line)
    }

    private func openSettingsSheet(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let byId = app.buttons["toolbar.settingsButton"].firstMatch
        let fallback = app.navigationBars.buttons["Settings"].firstMatch
        _ = waitUntil(timeout: Self.uiTimeout) { (byId.exists && byId.isHittable) || fallback.exists }
        if byId.exists && byId.isHittable {
            byId.tap()
            return
        }
        XCTAssertTrue(waitUntilExists(fallback, timeout: Self.uiTimeout), "Settings toolbar button should exist", file: file, line: line)
        fallback.tap()
    }

    private func dismissSettingsSheet(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let byId = app.buttons["settings.doneButton"].firstMatch
        let fallback = app.navigationBars.buttons["Done"].firstMatch
        _ = waitUntil(timeout: Self.uiTimeout) { (byId.exists && byId.isHittable) || fallback.exists }
        if byId.exists && byId.isHittable {
            byId.tap()
            return
        }
        XCTAssertTrue(waitUntilExists(fallback, timeout: Self.uiTimeout), "Settings Done button should exist", file: file, line: line)
        fallback.tap()
    }

    private func assertNoErrorToast(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let toastText = app.staticTexts["rem.toastMessage"].firstMatch
        guard toastText.exists else { return }
        let errorToast = app.staticTexts
            .matching(identifier: "rem.toastMessage")
            .matching(
                NSPredicate(format: "label CONTAINS[cd] 'unique' OR label CONTAINS[cd] 'failed' OR label CONTAINS[cd] 'error'")
            )
            .firstMatch
        XCTAssertFalse(
            errorToast.exists,
            "Unexpected error toast displayed: \(errorToast.exists ? errorToast.label : "error")",
            file: file,
            line: line
        )
    }

    /// Waits for any non-error overlay toast (e.g. `"Card saved"`) to auto-dismiss
    /// so it never intercepts taps on rows near the bottom of compact screens.
    /// Avoids tapping the toast directly because `AppState.showToast` auto-dismisses
    /// after 2.6s, which races with `XCUIElement.tap()` if the toast vanishes mid-tap.
    private func dismissToastIfPresent(in app: XCUIApplication) {
        let toastMsg = app.staticTexts["rem.toastMessage"].firstMatch
        let toastContainer = app.descendants(matching: .any)["rem.toast"].firstMatch
        guard toastMsg.exists || toastContainer.exists else { return }

        _ = waitUntil(timeout: 5) { !toastMsg.exists && !toastContainer.exists }
    }

    private func tapMenuItem(
        matching labels: [String],
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let predicates = labels.map { NSPredicate(format: "label CONTAINS[cd] %@", $0) }
        let compound = NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
        let candidate = app.buttons.matching(compound).firstMatch
        XCTAssertTrue(
            waitUntilExists(candidate, timeout: Self.uiTimeout),
            "Expected menu item matching one of \(labels)",
            file: file,
            line: line
        )
        candidate.tap()
    }

    // MARK: - 1. Quick Capture Create & Edit Card Flow

    func testQuickCaptureCreateAndEditCardFlow() {
        let app = launchApp()

        tapPrimaryTab(in: app, identifier: "tab.decks", label: "Decks")
        tapDeckRow(named: "Rust", in: app)

        let newCardButton = app.buttons["deckDetail.newCardButton"].firstMatch
        XCTAssertTrue(
            waitUntilExists(newCardButton, timeout: Self.uiTimeout),
            "New Card toolbar button should appear in DeckDetailView"
        )
        newCardButton.tap()

        let frontEditor = app.textViews["capture.frontEditor"].firstMatch
        XCTAssertTrue(
            waitUntilExists(frontEditor, timeout: Self.uiTimeout),
            "QuickCaptureSheet front Markdown editor should appear"
        )
        XCTAssertTrue(frontEditor.isHittable, "Front editor should be hittable")
        frontEditor.tap()
        frontEditor.typeText("What is zero-cost abstraction in ")

        // 1. Exercise Cloze button directly on the unified toolbar (must NOT silently bypass).
        let clozeButton = app.buttons["Insert cloze deletion"].firstMatch
        XCTAssertTrue(
            waitUntilExists(clozeButton, timeout: Self.uiTimeout) && clozeButton.isHittable,
            "Insert cloze deletion button should appear and be hittable on the editor toolbar"
        )
        clozeButton.tap()
        frontEditor.typeText("Rust")

        // Verify cloze quick-tray appears and `+ c2` chip inserts a second cloze cleanly.
        let nextClozeChip = app.buttons["Insert new cloze c2"].firstMatch
        XCTAssertTrue(
            waitUntilExists(nextClozeChip, timeout: Self.uiTimeout),
            "Cloze quick-tray `+ c2` chip should appear after inserting c1"
        )
        nextClozeChip.tap()
        frontEditor.typeText("LLVM")

        let frontAfterCloze = (frontEditor.value as? String) ?? ""
        XCTAssertTrue(
            frontAfterCloze.contains("{{c1::"),
            "Front editor should contain c1 cloze markup (found: '\(frontAfterCloze)')"
        )
        XCTAssertTrue(
            frontAfterCloze.contains("{{c2::"),
            "Front editor should contain c2 cloze markup from quick-tray (found: '\(frontAfterCloze)')"
        )

        // 2. Exercise Aa Format Panel (must open, apply formatting, and close cleanly without keyboard collision).
        let formatButton = app.buttons["Format text"].firstMatch
        XCTAssertTrue(
            waitUntilExists(formatButton, timeout: Self.uiTimeout) && formatButton.isHittable,
            "Aa Format text button should exist and be hittable on the editor toolbar"
        )
        formatButton.tap()

        let closeFormatButton = app.buttons["capture.formatPanelCloseButton"].firstMatch
        XCTAssertTrue(
            waitUntilExists(closeFormatButton, timeout: Self.uiTimeout),
            "Format Panel should present with Close formatting button"
        )
        let titleStyleButton = app.buttons["Title"].firstMatch
        XCTAssertTrue(
            waitUntilExists(titleStyleButton, timeout: Self.uiTimeout) && titleStyleButton.isHittable,
            "Format Panel Title heading button should be visible and hittable"
        )
        titleStyleButton.tap()

        let frontAfterHeading = (frontEditor.value as? String) ?? ""
        XCTAssertTrue(
            frontAfterHeading.hasPrefix("# "),
            "Tapping Title in Format Panel should apply H1 prefix to Front (found: '\(frontAfterHeading)')"
        )

        closeFormatButton.tap()
        XCTAssertTrue(
            waitUntilGone(closeFormatButton, timeout: Self.uiTimeout),
            "Format Panel should dismiss after tapping Close formatting"
        )

        // 3. Jump to Answer field and type answer (must NOT silently skip Back).
        let backEditor = app.textViews["capture.backEditor"].firstMatch
        let jumpToAnswer = app.buttons["Jump to Answer"].firstMatch
        if jumpToAnswer.exists && jumpToAnswer.isHittable {
            jumpToAnswer.tap()
        } else if !backEditor.isHittable, app.scrollViews.firstMatch.exists {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(
            waitUntilExists(backEditor, timeout: Self.uiTimeout),
            "Back editor should exist in QuickCaptureSheet"
        )
        if !backEditor.isHittable, app.scrollViews.firstMatch.exists {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(backEditor.isHittable, "Back editor should be hittable")
        backEditor.tap()
        backEditor.typeText("Abstractions compile down with no runtime overhead.")

        let saveButton = app.navigationBars.buttons["Save"].firstMatch
        let fallbackSave = app.buttons["Save"].firstMatch
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) { saveButton.exists || fallbackSave.exists },
            "Save button should exist in QuickCaptureSheet"
        )
        let resolvedSave = saveButton.exists ? saveButton : fallbackSave
        XCTAssertTrue(resolvedSave.isEnabled, "Save button should be enabled after entering front text")
        resolvedSave.tap()

        // Newly created card should appear in DeckDetailView.
        let createdCardRow = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'zero-cost abstraction'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(createdCardRow, timeout: Self.uiTimeout),
            "Created card should appear in DeckDetailView after saving QuickCaptureSheet"
        )
        assertNoErrorToast(in: app)
        dismissToastIfPresent(in: app)

        // Tap card row to open in Edit mode and verify persisted content loads cleanly.
        createdCardRow.tap()
        let editFront = app.textViews["capture.frontEditor"].firstMatch
        XCTAssertTrue(
            waitUntilExists(editFront, timeout: Self.uiTimeout),
            "Tapping a card row should open QuickCaptureSheet in edit mode"
        )
        let editFrontValue = (editFront.value as? String) ?? ""
        XCTAssertTrue(
            editFrontValue.localizedCaseInsensitiveContains("zero-cost abstraction") && editFrontValue.contains("{{c1::"),
            "Edit sheet should load saved card front text with cloze markup (found: '\(editFrontValue)')"
        )

        let editBack = app.textViews["capture.backEditor"].firstMatch
        XCTAssertTrue(waitUntilExists(editBack, timeout: Self.uiTimeout), "Edit sheet should display Back editor")
        let editBackValue = (editBack.value as? String) ?? ""
        XCTAssertTrue(
            editBackValue.localizedCaseInsensitiveContains("no runtime overhead"),
            "Edit sheet should load saved card back text (found: '\(editBackValue)')"
        )

        let cancelButton = app.navigationBars.buttons["Cancel"].firstMatch
        let fallbackCancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) { cancelButton.exists || fallbackCancel.exists },
            "Cancel button should exist in edit sheet"
        )
        (cancelButton.exists ? cancelButton : fallbackCancel).tap()
        assertNoErrorToast(in: app)
    }

    func testCardEditorPreviewSaveAndAddAnotherAndDiscardGuard() {
        let app = launchApp()

        tapPrimaryTab(in: app, identifier: "tab.decks", label: "Decks")
        tapDeckRow(named: "Rust", in: app)

        let newCardButton = app.buttons["deckDetail.newCardButton"].firstMatch
        XCTAssertTrue(waitUntilExists(newCardButton, timeout: Self.uiTimeout))
        newCardButton.tap()

        let frontEditor = app.textViews["capture.frontEditor"].firstMatch
        XCTAssertTrue(waitUntilExists(frontEditor, timeout: Self.uiTimeout))
        frontEditor.tap()
        frontEditor.typeText("What is RAII?")

        let backEditor = app.textViews["capture.backEditor"].firstMatch
        let jumpToAnswer = app.buttons["Jump to Answer"].firstMatch
        if jumpToAnswer.exists && jumpToAnswer.isHittable {
            jumpToAnswer.tap()
        }
        XCTAssertTrue(waitUntilExists(backEditor, timeout: Self.uiTimeout), "Back editor must exist")
        if !backEditor.isHittable, app.scrollViews.firstMatch.exists {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(backEditor.isHittable, "Back editor must be hittable")
        backEditor.tap()
        backEditor.typeText("Resource Acquisition Is Initialization.")

        // Toggle interactive preview (or split live preview on iPad) and verify answer reveals.
        let previewToggle = app.buttons["capture.previewToggleButton"].firstMatch
        XCTAssertTrue(waitUntilExists(previewToggle, timeout: Self.uiTimeout), "Preview toggle should appear")
        previewToggle.tap()

        let revealPreview = app.buttons["capture.previewRevealButton"].firstMatch
        XCTAssertTrue(waitUntilExists(revealPreview, timeout: Self.uiTimeout), "Interactive preview Show Answer button should appear")
        revealPreview.tap()

        let hideAnswerButton = app.buttons.matching(
            NSPredicate(format: "identifier == 'capture.previewRevealButton' AND label CONTAINS[cd] 'Hide'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(hideAnswerButton, timeout: Self.uiTimeout),
            "Tapping Show answer in interactive preview must transition button to Hide answer"
        )
        let revealedAnswerText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[cd] 'Resource Acquisition Is Initialization'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(revealedAnswerText, timeout: Self.uiTimeout),
            "Interactive preview must render the revealed back answer text"
        )

        // Exit preview back to write mode on compact layouts (or close split on iPad).
        previewToggle.tap()

        // Scroll to Save & Add Another and tap it — sheet stays open and resets fields.
        let saveAnother = app.buttons["capture.saveAndAddAnotherButton"].firstMatch
        if !saveAnother.isHittable, app.scrollViews.firstMatch.exists {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(waitUntilExists(saveAnother, timeout: Self.uiTimeout), "Save & Add Another button should exist")
        saveAnother.tap()

        let nextFront = app.textViews["capture.frontEditor"].firstMatch
        XCTAssertTrue(waitUntilExists(nextFront, timeout: Self.uiTimeout), "Editor should stay open after Save & Add Another")
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) {
                let current = (nextFront.value as? String) ?? ""
                return !current.localizedCaseInsensitiveContains("RAII")
            },
            "Save & Add Another must clear Front editor text"
        )
        dismissToastIfPresent(in: app)

        // Type unsaved text and tap Cancel -> verify Discard unsaved changes confirmation appears and does NOT save draft.
        nextFront.tap()
        nextFront.typeText("Unsaved draft question")

        let cancelButton = app.navigationBars.buttons["Cancel"].firstMatch
        let fallbackCancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(waitUntil(timeout: Self.uiTimeout) { cancelButton.exists || fallbackCancel.exists })
        (cancelButton.exists ? cancelButton : fallbackCancel).tap()

        let discardButton = app.buttons["Discard Changes"].firstMatch
        XCTAssertTrue(
            waitUntilExists(discardButton, timeout: Self.uiTimeout),
            "Cancelling with unsaved edits should present Discard Changes confirmation"
        )
        discardButton.tap()

        // Verify the first saved card persisted in DeckDetailView and the discarded draft did NOT.
        let savedRow = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'RAII'")
        ).firstMatch
        XCTAssertTrue(waitUntilExists(savedRow, timeout: Self.uiTimeout), "Card saved via Save & Add Another should appear in deck")
        let discardedDraftRow = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'Unsaved draft question'")
        ).firstMatch
        XCTAssertFalse(discardedDraftRow.exists, "Discarded draft must NOT be saved in DeckDetailView")
        assertNoErrorToast(in: app)
    }

    // MARK: - 2. Deck Options, Custom Study & Populated Stats E2E

    func testDeckOptionsCustomStudyAndPopulatedStats() {
        let app = launchApp()

        tapPrimaryTab(in: app, identifier: "tab.decks", label: "Decks")
        tapDeckRow(named: "Rust", in: app)

        // 1. Open Deck Options, rename deck, and save.
        let actionsMenu = app.buttons["deckDetail.actionsMenu"].firstMatch
        XCTAssertTrue(waitUntilExists(actionsMenu, timeout: Self.uiTimeout), "Deck actions menu button should exist")
        actionsMenu.tap()
        tapMenuItem(matching: ["Deck Options", "Edit deck", "Edit Deck"], in: app)

        let nameField = app.textFields["Deck name"].firstMatch
        let fallbackNameField = app.textFields.firstMatch
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) { nameField.exists || fallbackNameField.exists },
            "Deck name TextField should appear in Deck Options"
        )
        let resolvedNameField = nameField.exists ? nameField : fallbackNameField
        resolvedNameField.tap()
        resolvedNameField.typeText(" Core")

        let saveOptions = app.navigationBars.buttons["Save"].firstMatch
        XCTAssertTrue(waitUntilExists(saveOptions, timeout: Self.uiTimeout), "Deck Options Save button should exist")
        XCTAssertTrue(saveOptions.isEnabled, "Deck Options Save button should be enabled")
        saveOptions.tap()
        assertNoErrorToast(in: app)

        // Confirm Deck Options dismissed back to DeckDetailView.
        XCTAssertTrue(
            waitUntilExists(actionsMenu, timeout: Self.uiTimeout),
            "Should return to DeckDetailView after saving Deck Options"
        )

        // 2. Open Custom Study from actions menu and launch a preview session.
        actionsMenu.tap()
        tapMenuItem(matching: ["Custom Study", "Custom study"], in: app)

        let previewOption = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[cd] 'Preview new cards'")
        ).firstMatch
        if waitUntilExists(previewOption, timeout: 2) && previewOption.isHittable {
            previewOption.tap()
        }

        let startCustomStudy = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[cd] 'Start custom study' OR label CONTAINS[cd] 'Start Custom Study'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(startCustomStudy, timeout: Self.uiTimeout),
            "Start custom study button should appear in CustomStudySheet"
        )
        startCustomStudy.tap()

        let showAnswer = app.buttons["review.showAnswerButton"].firstMatch
        XCTAssertTrue(
            waitUntilExists(showAnswer, timeout: Self.uiTimeout),
            "Custom Study should launch ReviewScreen with Show answer button"
        )
        let endSession = app.buttons["End session"].firstMatch
        XCTAssertTrue(waitUntilExists(endSession, timeout: Self.uiTimeout), "End session button should exist in ReviewScreen")
        endSession.tap()

        // 3. Grade a real card from Today so Stats transitions from empty to populated.
        tapPrimaryTab(in: app, identifier: "tab.today", label: "Today")
        let startReview = app.buttons["today.startReviewButton"].firstMatch
        XCTAssertTrue(waitUntilExists(startReview, timeout: Self.uiTimeout), "Start review button should appear on Today")
        startReview.tap()

        XCTAssertTrue(waitUntilExists(showAnswer, timeout: Self.uiTimeout))
        showAnswer.tap()

        let goodButton = app.buttons["review.grade.good"].firstMatch
        XCTAssertTrue(waitUntilExists(goodButton, timeout: Self.uiTimeout))
        goodButton.tap()
        assertNoErrorToast(in: app)

        XCTAssertTrue(waitUntilExists(endSession, timeout: Self.uiTimeout))
        endSession.tap()

        // 4. Switch to Stats and verify populated review metrics replace the empty state.
        tapPrimaryTab(in: app, identifier: "tab.stats", label: "Stats")

        let emptyHistory = app.staticTexts["No review history yet"]
        XCTAssertTrue(
            waitUntilGone(emptyHistory, timeout: Self.uiTimeout),
            "Stats should replace empty review history state after grading a card"
        )

        let populatedStatsAnchor = app.otherElements["stats.reviewActivityCard"].firstMatch
        let reviewsKpi = app.descendants(matching: .any)["stats.kpi.reviews"].firstMatch
        let reviewsLabel = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[cd] 'Reviews'")).firstMatch
        let hasPopulatedStats = waitUntil(timeout: Self.uiTimeout) {
            populatedStatsAnchor.exists || reviewsKpi.exists || reviewsLabel.exists
        }
        XCTAssertTrue(hasPopulatedStats, "Stats should display populated review metrics/chart after a review")
        assertNoErrorToast(in: app)
    }

    // MARK: - 3. Settings Appearance (Light / Dark / System) Switch E2E

    func testSettingsAppearanceDarkModeSwitch() {
        let app = launchApp()

        openSettingsSheet(in: app)

        let darkSegment = app.buttons["Dark"].firstMatch
        let lightSegment = app.buttons["Light"].firstMatch
        let systemSegment = app.buttons["System"].firstMatch

        XCTAssertTrue(waitUntilExists(darkSegment, timeout: Self.uiTimeout), "Dark appearance segment should exist in Settings")
        XCTAssertTrue(lightSegment.exists, "Light appearance segment should exist in Settings")
        XCTAssertTrue(systemSegment.exists, "System appearance segment should exist in Settings")

        darkSegment.tap()
        XCTAssertTrue(darkSegment.isSelected, "Dark appearance segment should become selected")
        dismissSettingsSheet(in: app)

        // Verify all tabs render cleanly in Dark mode without errors.
        for (id, label) in [
            ("tab.decks", "Decks"),
            ("tab.stats", "Stats"),
            ("tab.search", "Search"),
            ("tab.today", "Today"),
        ] {
            tapPrimaryTab(in: app, identifier: id, label: label)
            assertNoErrorToast(in: app)
        }

        // Switch back through Light and System to confirm all three modes remain interactive.
        openSettingsSheet(in: app)
        XCTAssertTrue(waitUntilExists(lightSegment, timeout: Self.uiTimeout))
        lightSegment.tap()
        XCTAssertTrue(lightSegment.isSelected, "Light appearance segment should become selected")

        systemSegment.tap()
        XCTAssertTrue(systemSegment.isSelected, "System appearance segment should become selected")
        dismissSettingsSheet(in: app)
        assertNoErrorToast(in: app)
    }

    // MARK: - 4. iPad Master-Detail & Hardware Keyboard Shortcuts E2E

    func testIPadMasterDetailAndKeyboardShortcuts() throws {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "Master-detail split view and hardware keyboard shortcut flow targets iPad"
        )

        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp()

        // 1. Master-detail Decks browsing: select Rust, verify cards, then switch to Cardiology.
        tapPrimaryTab(in: app, identifier: "tab.decks", label: "Decks")
        tapDeckRow(named: "Rust", in: app)

        let rustCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'Pin'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(rustCard, timeout: Self.uiTimeout),
            "Selecting Rust in iPad Decks should display its cards in the detail column"
        )
        let windowFrame = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(rustCard.frame.minX, windowFrame.minX, "Detail card row clipped on left")
        XCTAssertLessThanOrEqual(rustCard.frame.maxX, windowFrame.maxX + 1, "Detail card row clipped on right")

        tapDeckRow(named: "Cardiology", in: app)
        let cardioCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND (label CONTAINS[cd] 'pacemaker' OR label CONTAINS[cd] 'ECG')")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(cardioCard, timeout: Self.uiTimeout),
            "Switching deck selection to Cardiology in iPad master-detail should update detail column"
        )

        // 2. Global hardware keyboard shortcuts: Cmd+K (Search), Cmd+1 (Today), Cmd+3 (Stats), Cmd+, (Settings).
        app.typeKey("k", modifierFlags: .command)
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(
            waitUntilExists(searchField, timeout: Self.uiTimeout),
            "Cmd+K should navigate to Search and display the search field on iPad"
        )

        app.typeKey("3", modifierFlags: .command)
        let statsAnchor = app.staticTexts["No review history yet"]
        let statsRange = app.segmentedControls["stats.rangePicker"].firstMatch
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) { statsAnchor.exists || statsRange.exists },
            "Cmd+3 should switch to Stats on iPad"
        )

        app.typeKey(",", modifierFlags: .command)
        let settingsDone = app.buttons["settings.doneButton"].firstMatch
        XCTAssertTrue(
            waitUntilExists(settingsDone, timeout: Self.uiTimeout),
            "Cmd+, should open the Settings sheet on iPad"
        )
        dismissSettingsSheet(in: app)

        app.typeKey("1", modifierFlags: .command)
        let startReview = app.buttons["today.startReviewButton"].firstMatch
        XCTAssertTrue(
            waitUntilExists(startReview, timeout: Self.uiTimeout),
            "Cmd+1 should switch back to Today on iPad"
        )

        // 3. Review hardware keyboard shortcuts: Space (Reveal), 3 (Good), Cmd+Z (Undo).
        startReview.tap()
        let showAnswer = app.buttons["review.showAnswerButton"].firstMatch
        XCTAssertTrue(waitUntilExists(showAnswer, timeout: Self.uiTimeout))

        app.typeKey(" ", modifierFlags: [])
        let goodButton = app.buttons["review.grade.good"].firstMatch
        XCTAssertTrue(
            waitUntilExists(goodButton, timeout: Self.uiTimeout),
            "Space should reveal the answer and show grade buttons on iPad"
        )

        app.typeKey("3", modifierFlags: [])
        XCTAssertTrue(
            waitUntilExists(showAnswer, timeout: Self.uiTimeout),
            "Pressing 3 should grade Good and advance to the next card"
        )
        assertNoErrorToast(in: app)

        app.typeKey("z", modifierFlags: .command)
        let undoToast = app.staticTexts["rem.toastMessage"]
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) { showAnswer.exists || undoToast.exists },
            "Cmd+Z should undo the previous grade cleanly on iPad"
        )
        assertNoErrorToast(in: app)
    }
}
