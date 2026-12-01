import XCTest

final class RemAppUITests: XCTestCase {
    private static let uiTimeout: TimeInterval = 8

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Launch & Navigation Helpers

    private func launchApp(arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(
            app.windows.firstMatch.waitForExistence(timeout: Self.uiTimeout),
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

    /// Finds the sidebar list container in regular-width `.tabViewStyle(.sidebarAdaptable)`.
    private func sidebarContainer(in app: XCUIApplication) -> XCUIElement {
        for collection in app.collectionViews.allElementsBoundByIndex {
            if collection.exists
                && collection.frame.minX < 40
                && collection.frame.width >= 180
                && collection.frame.width <= 420
                && collection.frame.height >= 240
            {
                return collection
            }
        }
        for outline in app.outlines.allElementsBoundByIndex {
            if outline.exists
                && outline.frame.minX < 40
                && outline.frame.width >= 180
                && outline.frame.width <= 420
            {
                return outline
            }
        }
        return app.collectionViews.firstMatch
    }

    private func isSidebarOpen(in app: XCUIApplication) -> Bool {
        let newDeckAnchor = app.descendants(matching: .any)["sidebar.newDeckButton"].firstMatch
        if newDeckAnchor.exists && newDeckAnchor.isHittable && newDeckAnchor.frame.maxX <= 440 {
            return true
        }
        let rustDeckAnchor = app.descendants(matching: .any)["sidebar.deck.Rust"].firstMatch
        if rustDeckAnchor.exists && rustDeckAnchor.isHittable && rustDeckAnchor.frame.maxX <= 440 {
            return true
        }
        for collection in app.collectionViews.allElementsBoundByIndex {
            if collection.exists
                && collection.isHittable
                && collection.frame.minX < 40
                && collection.frame.width >= 180
                && collection.frame.width <= 420
                && collection.frame.height >= 240
                && collection.staticTexts["Decks"].exists
            {
                return true
            }
        }
        return false
    }

    /// Ensures the iPad / regular-width `.sidebarAdaptable` sidebar is visible before interacting with sidebar deck items.
    @discardableResult
    private func ensureSidebarVisible(in app: XCUIApplication) -> XCUIElement {
        if isSidebarOpen(in: app) {
            return sidebarContainer(in: app)
        }

        let toggleCandidates: [XCUIElement] = [
            app.buttons["Show Sidebar"],
            app.buttons["Toggle Sidebar"],
            app.buttons["ToggleSidebar"],
            app.buttons["Sidebar"],
            app.buttons.matching(
                NSPredicate(format: "label CONTAINS[cd] 'sidebar' OR identifier CONTAINS[cd] 'sidebar'")
            ).firstMatch,
        ]

        var toggled = false
        for toggle in toggleCandidates {
            if toggle.exists && toggle.isHittable {
                toggle.tap()
                toggled = true
                break
            }
        }

        if !toggled {
            // Fall back to the leading top-bar button (system `.sidebarAdaptable` sidebar toggle).
            if let leadingNavButton = app.navigationBars.buttons.allElementsBoundByIndex.first(where: {
                $0.exists && $0.isHittable && $0.frame.minX < 120
            }) {
                leadingNavButton.tap()
                toggled = true
            }
        }

        let sidebarAnchor = app.descendants(matching: .any)["sidebar.newDeckButton"].firstMatch
        if !toggled || !sidebarAnchor.waitForExistence(timeout: 3) {
            // Final fallback: edge-swipe from left to reveal the floating sidebar.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end)
        }

        let deadline = Date().addingTimeInterval(Self.uiTimeout)
        while Date() < deadline {
            if isSidebarOpen(in: app) {
                return sidebarContainer(in: app)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(
            isSidebarOpen(in: app),
            "Sidebar should open and expose the sidebar Decks section"
        )
        return sidebarContainer(in: app)
    }

    private func tapSidebarItem(
        in app: XCUIApplication,
        identifier: String,
        fallbackLabel: String
    ) {
        let sidebar = ensureSidebarVisible(in: app)
        if sidebar.exists {
            let byId = sidebar.descendants(matching: .any)[identifier].firstMatch
            if byId.exists && byId.isHittable {
                byId.tap()
                return
            }
            let byLabel = sidebar.staticTexts.matching(
                NSPredicate(format: "label CONTAINS[cd] %@", fallbackLabel)
            ).firstMatch
            if byLabel.exists && byLabel.isHittable {
                byLabel.tap()
                return
            }
        }

        let globalById = app.descendants(matching: .any)[identifier].firstMatch
        if globalById.waitForExistence(timeout: 2) && globalById.isHittable {
            globalById.tap()
            return
        }

        let sidebarLabelMatches = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[cd] %@", fallbackLabel)
        ).allElementsBoundByIndex
        if let inSidebarColumn = sidebarLabelMatches.first(where: { $0.exists && $0.isHittable && $0.frame.maxX <= 420 }) {
            inSidebarColumn.tap()
            return
        }

        let anyLabel = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[cd] %@", fallbackLabel)
        ).firstMatch
        XCTAssertTrue(
            anyLabel.waitForExistence(timeout: Self.uiTimeout),
            "Sidebar item '\(fallbackLabel)' should exist"
        )
        anyLabel.tap()
    }

    /// Selects a primary tab (`Today`, `Decks`, `Stats`, `Search`) across both compact bottom
    /// tab bar and regular-width floating top tab bar pill / sidebar.
    private func tapPrimaryTab(
        in app: XCUIApplication,
        identifier: String,
        label: String
    ) {
        let candidates: [XCUIElement] = [
            app.tabBars.buttons[label],
            app.tabBars.buttons[identifier],
            app.buttons[identifier],
            app.buttons[label],
            app.descendants(matching: .any)[identifier].firstMatch,
        ]
        for candidate in candidates {
            if candidate.exists && candidate.isHittable {
                candidate.tap()
                return
            }
        }

        if isRegularLayout(app) {
            // In iPadOS floating top tab bar pills, tabs may surface as static texts or buttons near the top edge.
            let topBarMatches = app.buttons.matching(
                NSPredicate(format: "label ==[cd] %@ OR identifier == %@", label, identifier)
            ).allElementsBoundByIndex
            if let topButton = topBarMatches.first(where: { $0.exists && $0.isHittable && $0.frame.minY < 140 }) {
                topButton.tap()
                return
            }
            let topTextMatches = app.staticTexts.matching(identifier: label).allElementsBoundByIndex
            if let topText = topTextMatches.first(where: { $0.exists && $0.isHittable && $0.frame.minY < 140 }) {
                topText.tap()
                return
            }
            // Fallback: select from the `.sidebarAdaptable` sidebar.
            tapSidebarItem(in: app, identifier: identifier, fallbackLabel: label)
            return
        }

        let tabButton = app.tabBars.buttons[label]
        XCTAssertTrue(
            tabButton.waitForExistence(timeout: Self.uiTimeout),
            "Primary tab '\(label)' should exist"
        )
        tabButton.tap()
    }

    private func openSettingsSheet(in app: XCUIApplication) {
        let byId = app.buttons["toolbar.settingsButton"].firstMatch
        if byId.waitForExistence(timeout: Self.uiTimeout) && byId.isHittable {
            byId.tap()
            return
        }
        let fallback = app.navigationBars.buttons["Settings"].firstMatch
        XCTAssertTrue(
            fallback.waitForExistence(timeout: Self.uiTimeout),
            "Trailing Settings toolbar button should exist"
        )
        fallback.tap()
    }

    private func dismissSettingsSheet(in app: XCUIApplication) {
        let doneById = app.buttons["settings.doneButton"].firstMatch
        if doneById.waitForExistence(timeout: Self.uiTimeout) && doneById.isHittable {
            doneById.tap()
            return
        }
        let fallback = app.navigationBars.buttons["Done"].firstMatch
        XCTAssertTrue(
            fallback.waitForExistence(timeout: Self.uiTimeout),
            "Settings sheet Done button should exist"
        )
        fallback.tap()
    }

    private func assertNoErrorToast(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let toastText = app.staticTexts["rem.toastMessage"]
        if toastText.exists {
            let message = toastText.label
            let lowered = message.lowercased()
            XCTAssertFalse(
                lowered.contains("unique") || lowered.contains("failed"),
                "Unexpected error toast displayed: \(message)",
                file: file,
                line: line
            )
        }
        let uniqueToast = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[cd] 'UNIQUE' OR label CONTAINS[cd] 'failed'")
        ).firstMatch
        XCTAssertFalse(
            uniqueToast.exists,
            "Unexpected error text displayed: \(uniqueToast.exists ? uniqueToast.label : "")",
            file: file,
            line: line
        )
    }

    private func elementHasKeyboardFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) == true
    }

    private func waitForKeyboardFocus(on element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if elementHasKeyboardFocus(element) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return elementHasKeyboardFocus(element)
    }

    // MARK: - 1. Create Deck Sheet E2E

    func testCreateDeckSheetNotCollapsedAndCreatesDeck() {
        let app = launchApp(arguments: ["--uitesting", "--empty-db"])

        let createFirstDeck = app.buttons["today.createFirstDeckButton"]
        if createFirstDeck.waitForExistence(timeout: Self.uiTimeout) {
            createFirstDeck.tap()
        } else {
            let fallback = app.buttons["Create first deck"]
            XCTAssertTrue(
                fallback.waitForExistence(timeout: Self.uiTimeout),
                "Expected 'Create first deck' button on empty DB launch"
            )
            fallback.tap()
        }

        let nameField = app.textFields["newDeck.nameField"]
        XCTAssertTrue(
            nameField.waitForExistence(timeout: Self.uiTimeout),
            "New deck name TextField should appear in sheet"
        )
        XCTAssertTrue(nameField.isHittable, "New deck name TextField should be hittable")
        XCTAssertGreaterThanOrEqual(
            nameField.frame.width,
            240,
            "NewDeckSheet name TextField collapsed to \(nameField.frame.width)pt"
        )

        if isRegularLayout(app) {
            let formCandidates: [XCUIElement] = [
                app.collectionViews["newDeck.form"],
                app.tables["newDeck.form"],
                app.scrollViews["newDeck.form"],
                app.otherElements["newDeck.form"],
                app.navigationBars["New deck"],
            ]
            let sheetWidth = formCandidates
                .filter { $0.exists }
                .map { $0.frame.width }
                .max() ?? 0
            XCTAssertGreaterThanOrEqual(
                sheetWidth,
                480,
                "NewDeckSheet container collapsed on iPad (width=\(sheetWidth)pt, expected >= 480pt)"
            )
        }

        nameField.tap()
        nameField.typeText("Biology")

        let createButton = app.buttons["newDeck.createButton"]
        XCTAssertTrue(createButton.waitForExistence(timeout: Self.uiTimeout))
        XCTAssertTrue(createButton.isEnabled, "Create button should be enabled after entering deck name")
        createButton.tap()

        let biologyLabel = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'Biology'")
        ).firstMatch
        XCTAssertTrue(
            biologyLabel.waitForExistence(timeout: Self.uiTimeout),
            "Newly created 'Biology' deck should appear after dismissing sheet"
        )
    }

    // MARK: - 2. Search 1-Tap Focus & Results

    func testSearchFocusAndResults() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        tapPrimaryTab(in: app, identifier: "tab.search", label: "Search")

        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(
            searchField.waitForExistence(timeout: Self.uiTimeout),
            "Search field should appear immediately after selecting Search tab"
        )
        XCTAssertTrue(searchField.isHittable, "Search field should be hittable on Search tab")

        if isRegularLayout(app) {
            if !waitForKeyboardFocus(on: searchField, timeout: 2) {
                searchField.tap()
            }
            XCTAssertTrue(
                waitForKeyboardFocus(on: searchField, timeout: 4),
                "Search field should acquire focus on regular-width Search tab"
            )
        } else {
            XCTAssertTrue(
                waitForKeyboardFocus(on: searchField, timeout: 4),
                "Search field should focus automatically on first tap of Search tab without requiring a second tap"
            )
        }
        searchField.typeText("Pin")

        let matchingResult = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[cd] 'Pin<P>' OR label CONTAINS[cd] 'Rust'")
        ).firstMatch
        XCTAssertTrue(
            matchingResult.waitForExistence(timeout: Self.uiTimeout),
            "Search for 'Pin' should display matching card/deck result"
        )
    }

    // MARK: - 3. iPad SidebarAdaptable & DeckDetail No Clipping

    func testIPadSplitViewAndDeckDetailNoClipping() throws {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        guard isRegularLayout(app) else {
            throw XCTSkip("SidebarAdaptable sidebar + detail clipping check applies to regular-width iPad layouts")
        }

        tapSidebarItem(in: app, identifier: "sidebar.deck.Rust", fallbackLabel: "Rust")

        let firstCard = app.buttons["deckDetail.cardRow"].firstMatch
        XCTAssertTrue(
            firstCard.waitForExistence(timeout: Self.uiTimeout),
            "Rust deck cards should load in DeckDetailView"
        )
        XCTAssertTrue(firstCard.isHittable, "First card row should be hittable")
        XCTAssertGreaterThan(firstCard.frame.width, 200, "Card row should have full readable width")

        let sidebar = sidebarContainer(in: app)
        if isSidebarOpen(in: app) && sidebar.exists && sidebar.isHittable && sidebar.frame.width >= 180 {
            XCTAssertGreaterThanOrEqual(
                firstCard.frame.minX,
                sidebar.frame.maxX - 2,
                "Card row (minX=\(firstCard.frame.minX)) is clipped behind sidebar (maxX=\(sidebar.frame.maxX))"
            )
        }

        // Verify modern DeckDetailView toolbar actions are present.
        XCTAssertTrue(
            app.buttons["deckDetail.studyButton"].firstMatch.waitForExistence(timeout: Self.uiTimeout),
            "Prominent Study toolbar button should appear in DeckDetailView"
        )
        XCTAssertTrue(
            app.buttons["deckDetail.newCardButton"].firstMatch.exists,
            "New card toolbar button should appear in DeckDetailView"
        )

        // Unified native `.searchable` (minimized on iOS 26+ regular width): at most 1 search bar.
        XCTAssertLessThanOrEqual(
            app.searchFields.count,
            1,
            "Expected at most 1 navigation search bar in DeckDetailView (found \(app.searchFields.count))"
        )

        var filterField = app.searchFields.firstMatch
        if !filterField.exists || !filterField.isHittable {
            let minimizedSearchButton = app.navigationBars.buttons.matching(
                NSPredicate(format: "label CONTAINS[cd] 'search' OR label CONTAINS[cd] 'filter'")
            ).firstMatch
            if minimizedSearchButton.waitForExistence(timeout: 3) && minimizedSearchButton.isHittable {
                minimizedSearchButton.tap()
            } else {
                let anySearchButton = app.buttons.matching(
                    NSPredicate(format: "label == 'Search' OR label CONTAINS[cd] 'Filter cards'")
                ).allElementsBoundByIndex.last(where: { $0.exists && $0.isHittable })
                anySearchButton?.tap()
            }
            filterField = app.searchFields.firstMatch
        }

        XCTAssertTrue(
            filterField.waitForExistence(timeout: Self.uiTimeout),
            "Native DeckDetailView search field should appear when filtering cards"
        )
        XCTAssertTrue(filterField.isHittable, "DeckDetailView search field should be hittable")
        filterField.tap()
        filterField.typeText("Pin")

        let pinCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'Pin'")
        ).firstMatch
        XCTAssertTrue(
            pinCard.waitForExistence(timeout: Self.uiTimeout),
            "Card matching 'Pin' should remain visible after filtering"
        )

        let sendCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'Send differ'")
        ).firstMatch
        let filteredOut = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: filteredOut, object: sendCard)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: Self.uiTimeout),
            .completed,
            "Non-matching card should be filtered out by deck search"
        )
    }

    // MARK: - 4. Study E2E Grade & Undo with Pre-Existing UUID daily_stats

    func testStudyGradeAndUndoSucceeds() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        let startReview = app.buttons["today.startReviewButton"].firstMatch
        XCTAssertTrue(
            startReview.waitForExistence(timeout: Self.uiTimeout),
            "Start review button should appear on Today with seeded due cards"
        )
        startReview.tap()

        let showAnswer = app.buttons["review.showAnswerButton"]
        let goodButton = app.buttons["review.grade.good"]
        let againButton = app.buttons["review.grade.again"]
        let hardButton = app.buttons["review.grade.hard"]
        let easyButton = app.buttons["review.grade.easy"]
        let undoButton = app.buttons["review.undoButton"]

        // Reveal and grade first card with Good (hits pre-existing UUID-keyed daily_stats row).
        XCTAssertTrue(showAnswer.waitForExistence(timeout: Self.uiTimeout), "Show answer button should appear")
        XCTAssertTrue(showAnswer.isHittable)
        showAnswer.tap()

        for button in [againButton, hardButton, goodButton, easyButton] {
            XCTAssertTrue(button.waitForExistence(timeout: Self.uiTimeout), "Grade button should exist")
            XCTAssertTrue(button.isHittable, "Grade button '\(button.identifier)' must be hittable")
        }
        assertNoErrorToast(in: app)
        goodButton.tap()

        // Wait for next card's Show answer button and ensure no UNIQUE / failed toast appeared.
        XCTAssertTrue(
            showAnswer.waitForExistence(timeout: Self.uiTimeout),
            "Next card should advance after grading Good"
        )
        assertNoErrorToast(in: app)

        // Exercise Undo against the pre-existing UUID-keyed daily_stats row.
        XCTAssertTrue(undoButton.waitForExistence(timeout: Self.uiTimeout), "Undo button should appear after grading")
        XCTAssertTrue(undoButton.isHittable, "Undo button should be hittable")
        undoButton.tap()

        XCTAssertTrue(
            showAnswer.waitForExistence(timeout: Self.uiTimeout),
            "Card should return to unrevealed state after Undo"
        )
        assertNoErrorToast(in: app)

        // Grade three cards across Good, Again, Easy to verify repeated updates and hittability.
        let gradesToTest: [XCUIElement] = [goodButton, againButton, easyButton]
        for gradeButton in gradesToTest {
            XCTAssertTrue(showAnswer.waitForExistence(timeout: Self.uiTimeout))
            XCTAssertTrue(showAnswer.isHittable)
            showAnswer.tap()

            for button in [againButton, hardButton, goodButton, easyButton] {
                XCTAssertTrue(button.waitForExistence(timeout: Self.uiTimeout))
                XCTAssertTrue(button.isHittable, "Grade button '\(button.identifier)' must remain hittable")
            }
            assertNoErrorToast(in: app)
            gradeButton.tap()
            assertNoErrorToast(in: app)
        }

        // Wait briefly for the final grade commit to settle and re-check for error toasts.
        _ = showAnswer.waitForExistence(timeout: 2)
        assertNoErrorToast(in: app)
    }

    // MARK: - 5. Settings Sheet & Stats Layout

    func testSettingsAuthButtonWidthAndStatsRender() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        // Open Settings sheet from the trailing toolbar gear button.
        openSettingsSheet(in: app)

        let appleButton = app.buttons["settings.signInAppleButton"]
        let googleButton = app.buttons["settings.signInGoogleButton"]
        XCTAssertTrue(
            appleButton.waitForExistence(timeout: Self.uiTimeout),
            "Continue with Apple button should exist in Settings sheet"
        )
        XCTAssertTrue(
            googleButton.waitForExistence(timeout: Self.uiTimeout),
            "Continue with Google button should exist in Settings sheet"
        )

        if isRegularLayout(app) {
            XCTAssertLessThanOrEqual(
                appleButton.frame.width,
                375,
                "Continue with Apple button stretched too wide on iPad (\(appleButton.frame.width)pt > 375pt)"
            )
            XCTAssertLessThanOrEqual(
                googleButton.frame.width,
                375,
                "Continue with Google button stretched too wide on iPad (\(googleButton.frame.width)pt > 375pt)"
            )
            XCTAssertGreaterThanOrEqual(appleButton.frame.width, 200)
            XCTAssertGreaterThanOrEqual(googleButton.frame.width, 200)
        }

        // Dismiss Settings sheet via Done button.
        dismissSettingsSheet(in: app)

        let dismissed = NSPredicate(format: "exists == false")
        let dismissExpectation = XCTNSPredicateExpectation(predicate: dismissed, object: appleButton)
        XCTAssertEqual(
            XCTWaiter.wait(for: [dismissExpectation], timeout: Self.uiTimeout),
            .completed,
            "Settings sheet should dismiss after tapping Done"
        )

        // Navigate to Stats via the primary tab bar / floating pill.
        tapPrimaryTab(in: app, identifier: "tab.stats", label: "Stats")

        let emptyHistoryTitle = app.staticTexts["No review history yet"]
        let reviewsLabel = app.staticTexts["Reviews"]
        if emptyHistoryTitle.waitForExistence(timeout: Self.uiTimeout) {
            XCTAssertGreaterThan(emptyHistoryTitle.frame.width, 80)
        } else {
            let recallLabel = app.staticTexts["Recall rate"]
            let activityLabel = app.staticTexts["Review activity"]
            let gradeDistLabel = app.staticTexts["Grade distribution"]

            XCTAssertTrue(reviewsLabel.waitForExistence(timeout: Self.uiTimeout), "Reviews KPI should render")
            XCTAssertTrue(recallLabel.waitForExistence(timeout: Self.uiTimeout), "Recall rate KPI should render")
            XCTAssertTrue(activityLabel.waitForExistence(timeout: Self.uiTimeout), "Review activity card should render")
            XCTAssertTrue(gradeDistLabel.waitForExistence(timeout: Self.uiTimeout), "Grade distribution card should render")
            XCTAssertGreaterThan(activityLabel.frame.width, 40)
        }

        XCTAssertTrue(
            app.buttons["toolbar.settingsButton"].firstMatch.waitForExistence(timeout: Self.uiTimeout),
            "Settings toolbar button should remain accessible from Stats"
        )
    }
}
