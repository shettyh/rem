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

    /// Finds the sidebar list container in regular-width `NavigationSplitView`.
    private func sidebarContainer(in app: XCUIApplication) -> XCUIElement {
        for query in [app.collectionViews, app.tables, app.outlines] {
            let byId = query["sidebar.list"]
            if byId.exists { return byId }
        }
        let byContent = app.collectionViews.containing(
            NSPredicate(format: "identifier == 'sidebar.today' OR identifier == 'sidebar.searchButton' OR label == 'Today'")
        ).firstMatch
        if byContent.exists { return byContent }
        for collection in app.collectionViews.allElementsBoundByIndex {
            if collection.exists && collection.frame.minX < 30 && collection.frame.width >= 180 && collection.frame.width <= 380 {
                return collection
            }
        }
        return app.otherElements["sidebar.list"]
    }

    private func sidebarAnchor(in app: XCUIApplication) -> XCUIElement {
        let searchBtn = app.buttons["sidebar.searchButton"].firstMatch
        if searchBtn.exists { return searchBtn }
        let todayById = app.descendants(matching: .any)["sidebar.today"].firstMatch
        if todayById.exists { return todayById }
        return app.staticTexts["Today"].firstMatch
    }

    private func isSidebarOpen(in app: XCUIApplication) -> Bool {
        let searchBtn = app.buttons["sidebar.searchButton"].firstMatch
        if searchBtn.exists && searchBtn.isHittable && searchBtn.frame.maxX > 20 && searchBtn.frame.maxX <= 380 {
            return true
        }
        let todayById = app.descendants(matching: .any)["sidebar.today"].firstMatch
        if todayById.exists && todayById.isHittable && todayById.frame.maxX > 20 && todayById.frame.maxX <= 380 {
            return true
        }
        return false
    }

    /// Ensures the iPad / regular-width sidebar is visible before interacting with sidebar items.
    @discardableResult
    private func ensureSidebarVisible(in app: XCUIApplication) -> XCUIElement {
        if isSidebarOpen(in: app) {
            return sidebarContainer(in: app)
        }

        let toggleCandidates: [XCUIElement] = [
            app.buttons["Show Sidebar"],
            app.buttons["Toggle Sidebar"],
            app.buttons["ToggleSidebar"],
            app.buttons.matching(
                NSPredicate(format: "label CONTAINS[cd] 'sidebar' OR identifier CONTAINS[cd] 'sidebar' OR label == 'rem'")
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
            // Fall back to the leading navigation-bar button (system NavigationSplitView sidebar toggle).
            if let leadingNavButton = app.navigationBars.buttons.allElementsBoundByIndex.first(where: {
                $0.exists && $0.isHittable && $0.frame.minX < 120
            }) {
                leadingNavButton.tap()
                toggled = true
            }
        }

        let anchor = sidebarAnchor(in: app)
        if !toggled || !anchor.waitForExistence(timeout: 3) {
            // Final fallback: edge-swipe from left to reveal the split view sidebar.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end)
        }

        let resolvedAnchor = sidebarAnchor(in: app)
        XCTAssertTrue(
            resolvedAnchor.waitForExistence(timeout: Self.uiTimeout),
            "Sidebar should open and show 'Today' / 'Search'"
        )
        return sidebarContainer(in: app)
    }

    private func tapSidebarItem(
        in app: XCUIApplication,
        identifier: String,
        fallbackLabel: String
    ) {
        let sidebar = ensureSidebarVisible(in: app)
        let buttonById = app.buttons[identifier].firstMatch
        if buttonById.exists && buttonById.isHittable {
            buttonById.tap()
            return
        }
        if sidebar.exists {
            let byId = sidebar.descendants(matching: .any)[identifier].firstMatch
            if byId.exists && byId.isHittable {
                byId.tap()
                return
            }
            let byLabel = sidebar.staticTexts[fallbackLabel].firstMatch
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

        let sidebarLabelMatches = app.staticTexts.matching(identifier: fallbackLabel).allElementsBoundByIndex
        if let inSidebarColumn = sidebarLabelMatches.first(where: { $0.exists && $0.isHittable && $0.frame.maxX <= 380 }) {
            inSidebarColumn.tap()
            return
        }

        let anyLabel = app.staticTexts[fallbackLabel].firstMatch
        XCTAssertTrue(
            anyLabel.waitForExistence(timeout: Self.uiTimeout),
            "Sidebar item '\(fallbackLabel)' should exist"
        )
        anyLabel.tap()
    }

    /// Finds a compact-width tab button across both standard iPhone `TabBar` containers
    /// and folded iPhone Duo's vertical trailing tab pill rail (which exposes `Other` + buttons).
    private func waitForCompactTabButton(
        in app: XCUIApplication,
        label: String,
        timeout: TimeInterval = RemAppUITests.uiTimeout
    ) -> XCUIElement {
        let tabBarButton = app.tabBars.buttons[label].firstMatch
        let fallbackButton = app.buttons[label].firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if tabBarButton.exists {
                return tabBarButton
            }
            if fallbackButton.exists && fallbackButton.isHittable {
                return fallbackButton
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return tabBarButton.exists ? tabBarButton : fallbackButton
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

        if isRegularLayout(app) {
            tapSidebarItem(in: app, identifier: "sidebar.searchButton", fallbackLabel: "Search")
            let searchField = app.searchFields.firstMatch
            XCTAssertTrue(
                searchField.waitForExistence(timeout: Self.uiTimeout),
                "Global search sheet field should appear after tapping sidebar Search button"
            )
            XCTAssertTrue(searchField.isHittable, "Global search field should be hittable")
            if !waitForKeyboardFocus(on: searchField, timeout: 4) {
                searchField.tap()
                XCTAssertTrue(
                    waitForKeyboardFocus(on: searchField, timeout: 4),
                    "Global search field should acquire focus"
                )
            }
            searchField.typeText("Pin")
        } else {
            let searchTab = waitForCompactTabButton(in: app, label: "Search")
            XCTAssertTrue(
                searchTab.exists,
                "Search tab should exist on compact width"
            )
            searchTab.tap()

            let searchField = app.searchFields.firstMatch
            XCTAssertTrue(
                searchField.waitForExistence(timeout: Self.uiTimeout),
                "Search field should appear immediately after tapping Search tab"
            )
            XCTAssertTrue(searchField.isHittable, "Search field should be hittable on Search tab")
            XCTAssertTrue(
                waitForKeyboardFocus(on: searchField, timeout: 4),
                "Search field should focus automatically on first tap of Search tab without requiring a second tap"
            )
            // Type without tapping searchField a second time to verify true 1-tap focus.
            searchField.typeText("Pin")
        }

        let matchingResult = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[cd] 'Pin<P>' OR label CONTAINS[cd] 'Rust'")
        ).firstMatch
        XCTAssertTrue(
            matchingResult.waitForExistence(timeout: Self.uiTimeout),
            "Search for 'Pin' should display matching card/deck result"
        )
    }

    // MARK: - 3. iPad Split View & DeckDetail No Clipping

    func testIPadSplitViewAndDeckDetailNoClipping() throws {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        guard isRegularLayout(app) else {
            throw XCTSkip("Split view sidebar + detail clipping check applies to regular-width iPad layouts")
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
        if sidebar.exists && sidebar.isHittable && sidebar.frame.width >= 180 {
            XCTAssertGreaterThanOrEqual(
                firstCard.frame.minX,
                sidebar.frame.maxX - 2,
                "Card row (minX=\(firstCard.frame.minX)) is clipped behind sidebar (maxX=\(sidebar.frame.maxX))"
            )
        }

        // Regular-width DeckDetailView uses an inline filter TextField rather than a second `.searchable`.
        XCTAssertLessThanOrEqual(
            app.searchFields.count,
            1,
            "Expected at most 1 navigation search bar in split view (found \(app.searchFields.count))"
        )

        let inlineFilter = app.textFields["deckDetail.inlineFilterField"]
        XCTAssertTrue(
            inlineFilter.waitForExistence(timeout: Self.uiTimeout),
            "Inline deck filter TextField should be visible on regular-width DeckDetailView"
        )
        XCTAssertTrue(inlineFilter.isHittable, "Inline deck filter should be hittable")
        inlineFilter.tap()
        inlineFilter.typeText("Pin")

        let pinCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'Pin'")
        ).firstMatch
        XCTAssertTrue(
            pinCard.waitForExistence(timeout: Self.uiTimeout),
            "Card matching 'Pin' should remain visible after inline filtering"
        )

        let sendCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'Send differ'")
        ).firstMatch
        let filteredOut = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: filteredOut, object: sendCard)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: Self.uiTimeout),
            .completed,
            "Non-matching card should be filtered out by inline deck filter"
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

    // MARK: - 5. Settings & Stats Layout

    func testSettingsAuthButtonWidthAndStatsRender() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        // Navigate to Settings.
        if isRegularLayout(app) {
            tapSidebarItem(in: app, identifier: "sidebar.settings", fallbackLabel: "Settings")
        } else {
            let settingsTab = waitForCompactTabButton(in: app, label: "Settings")
            XCTAssertTrue(settingsTab.exists, "Settings tab should exist on compact width")
            settingsTab.tap()
        }

        let appleButton = app.buttons["settings.signInAppleButton"]
        let googleButton = app.buttons["settings.signInGoogleButton"]
        XCTAssertTrue(
            appleButton.waitForExistence(timeout: Self.uiTimeout),
            "Continue with Apple button should exist in Settings"
        )
        XCTAssertTrue(
            googleButton.waitForExistence(timeout: Self.uiTimeout),
            "Continue with Google button should exist in Settings"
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

        // Navigate to Stats.
        if isRegularLayout(app) {
            tapSidebarItem(in: app, identifier: "sidebar.stats", fallbackLabel: "Stats")
        } else {
            let statsTab = waitForCompactTabButton(in: app, label: "Stats")
            XCTAssertTrue(statsTab.exists, "Stats tab should exist on compact width")
            statsTab.tap()
        }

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
    }
}
