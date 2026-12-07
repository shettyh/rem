import XCTest

final class RemAppUITests: XCTestCase {
    private static let uiTimeout: TimeInterval = 10

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
        }
    }

    // MARK: - Launch & Navigation Helpers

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

    private func launchApp(arguments: [String]) -> XCUIApplication {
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

    /// Finds a primary tab (`Today`, `Decks`, `Stats`, `Search`) across both compact bottom
    /// tab bar and regular-width floating top tab bar pill / rail.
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
        for candidate in directCandidates {
            if candidate.exists && candidate.isHittable {
                return candidate
            }
        }

        // On iPadOS / regular-width floating top tab bar pills, tabs may surface as buttons or
        // static texts inside the top tab chrome (`minY < 140`) or tab bar with a badge suffix
        // (e.g. "Today, 99+").
        let predicate = NSPredicate(
            format: "identifier == %@ OR label ==[cd] %@ OR label BEGINSWITH[cd] %@",
            identifier,
            label,
            "\(label),"
        )
        let tabBarMatches = app.tabBars.buttons.matching(predicate).allElementsBoundByIndex
        if let match = tabBarMatches.first(where: { $0.exists && $0.isHittable }) {
            return match
        }

        let buttonMatches = app.buttons.matching(predicate).allElementsBoundByIndex
        if let topButton = buttonMatches.first(where: { $0.exists && $0.isHittable && $0.frame.minY < 140 }) {
            return topButton
        }
        if let anyButton = buttonMatches.first(where: { $0.exists && $0.isHittable }) {
            return anyButton
        }

        if isRegularLayout(app) {
            let textMatches = app.staticTexts.matching(predicate).allElementsBoundByIndex
            if let topText = textMatches.first(where: { $0.exists && $0.isHittable && $0.frame.minY < 140 }) {
                return topText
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
        if searchField.exists && elementHasKeyboardFocus(searchField) {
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
        XCTFail(
            "Primary tab '\(label)' (\(identifier)) should exist and be hittable",
            file: file,
            line: line
        )
    }

    private func assertFourTopLevelTabsWithoutOverflow(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let requiredTabs: [(id: String, label: String)] = [
            ("tab.today", "Today"),
            ("tab.decks", "Decks"),
            ("tab.stats", "Stats"),
            ("tab.search", "Search"),
        ]
        var dismissedKeyboard = false
        if app.keyboards.firstMatch.exists {
            dismissedKeyboard = true
            dismissKeyboardIfPresent(in: app)
        }
        for tab in requiredTabs {
            var deadline = Date().addingTimeInterval(Self.uiTimeout)
            var found = false
            while Date() < deadline {
                if primaryTabElement(in: app, identifier: tab.id, label: tab.label) != nil {
                    found = true
                    break
                }
                if !dismissedKeyboard && app.keyboards.firstMatch.exists {
                    dismissedKeyboard = true
                    dismissKeyboardIfPresent(in: app)
                    deadline = Date().addingTimeInterval(Self.uiTimeout)
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            }
            XCTAssertTrue(
                found,
                "Expected top-level tab '\(tab.label)' (\(tab.id)) to be visible and hittable",
                file: file,
                line: line
            )
        }

        // Strictly no `More` overflow tab anywhere in tab chrome.
        let moreTabButton = app.tabBars.buttons["More"]
        XCTAssertFalse(
            moreTabButton.exists,
            "Tab bar must never overflow into a 'More' tab",
            file: file,
            line: line
        )
        let moreTopButton = app.buttons.matching(
            NSPredicate(format: "label ==[cd] 'More'")
        ).allElementsBoundByIndex.first(where: { $0.exists && $0.frame.minY < 140 })
        XCTAssertNil(
            moreTopButton,
            "Top tab bar must never show a 'More' overflow button",
            file: file,
            line: line
        )

        // If a UITabBar is surfaced, it must have at most 4 buttons and never inject dynamic deck tabs.
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists {
            let tabBarButtons = tabBar.buttons.allElementsBoundByIndex
            XCTAssertLessThanOrEqual(
                tabBarButtons.count,
                4,
                "UITabBar must have at most 4 top-level tabs (found \(tabBarButtons.count): \(tabBarButtons.map(\.label)))",
                file: file,
                line: line
            )
            for button in tabBarButtons {
                let lowered = button.label.lowercased()
                XCTAssertFalse(
                    lowered.contains("anatomy") || lowered.contains("muscles") || lowered.contains("greys"),
                    "Dynamic deck tab '\(button.label)' leaked into top-level UITabBar",
                    file: file,
                    line: line
                )
            }
        }
    }

    private func assertSettingsButtonReachable(
        in app: XCUIApplication,
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let byId = app.buttons["toolbar.settingsButton"].firstMatch
        let fallback = app.navigationBars.buttons["Settings"].firstMatch
        let hittable = waitUntil(timeout: Self.uiTimeout) {
            (byId.exists && byId.isHittable) || (fallback.exists && fallback.isHittable)
        }
        if !hittable {
            XCTAssertTrue(
                byId.exists || fallback.exists,
                "Settings toolbar button must be reachable on \(context)",
                file: file,
                line: line
            )
            XCTFail(
                "Settings toolbar button must be hittable on \(context)",
                file: file,
                line: line
            )
        }
    }

    private func openSettingsSheet(in app: XCUIApplication) {
        let byId = app.buttons["toolbar.settingsButton"].firstMatch
        let fallback = app.navigationBars.buttons["Settings"].firstMatch
        _ = waitUntil(timeout: Self.uiTimeout) { (byId.exists && byId.isHittable) || fallback.exists }
        if byId.exists && byId.isHittable {
            byId.tap()
            return
        }
        XCTAssertTrue(
            waitUntilExists(fallback, timeout: Self.uiTimeout),
            "Trailing Settings toolbar button should exist"
        )
        fallback.tap()
    }

    private func dismissSettingsSheet(in app: XCUIApplication) {
        let doneById = app.buttons["settings.doneButton"].firstMatch
        let fallback = app.navigationBars.buttons["Done"].firstMatch
        _ = waitUntil(timeout: Self.uiTimeout) { (doneById.exists && doneById.isHittable) || fallback.exists }
        if doneById.exists && doneById.isHittable {
            doneById.tap()
            return
        }
        XCTAssertTrue(
            waitUntilExists(fallback, timeout: Self.uiTimeout),
            "Settings sheet Done button should exist"
        )
        fallback.tap()
    }

    private func tapDeckRow(
        named deckLabel: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let buttonPredicate = NSPredicate(
            format: "label CONTAINS[cd] %@ AND NOT (label BEGINSWITH[cd] 'Expand ') AND NOT (label BEGINSWITH[cd] 'Collapse ')",
            deckLabel
        )
        let matchingButton = app.buttons.matching(buttonPredicate).firstMatch
        let matchingCell = app.cells.containing(
            NSPredicate(format: "label CONTAINS[cd] %@", deckLabel)
        ).firstMatch
        let matchingText = app.staticTexts.matching(
            NSPredicate(format: "label ==[cd] %@", deckLabel)
        ).firstMatch

        let deadline = Date().addingTimeInterval(Self.uiTimeout)
        while Date() < deadline {
            if matchingButton.exists && matchingButton.isHittable {
                matchingButton.tap()
                return
            }
            if matchingCell.exists && matchingCell.isHittable {
                matchingCell.tap()
                return
            }
            if matchingText.exists && matchingText.isHittable {
                matchingText.tap()
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        XCTAssertTrue(
            matchingText.exists,
            "Expected deck row '\(deckLabel)' to appear",
            file: file,
            line: line
        )
        matchingText.tap()
    }

    private func assertNoErrorToast(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        // Scope to the toast accessibility identifier instead of scanning all
        // StaticText nodes across the hierarchy, which can time out snapshotting
        // dense iPad review views during transitions.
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
        let fallbackCreate = app.buttons["Create first deck"]
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) { createFirstDeck.exists || fallbackCreate.exists },
            "Expected 'Create first deck' button on empty DB launch"
        )
        (createFirstDeck.exists ? createFirstDeck : fallbackCreate).tap()

        let nameField = app.textFields["newDeck.nameField"]
        XCTAssertTrue(
            waitUntilExists(nameField, timeout: Self.uiTimeout),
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
                app.navigationBars["New Deck"],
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
        XCTAssertTrue(waitUntilExists(createButton, timeout: Self.uiTimeout))
        XCTAssertTrue(createButton.isEnabled, "Create button should be enabled after entering deck name")
        createButton.tap()

        let biologyLabel = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'Biology'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(biologyLabel, timeout: Self.uiTimeout),
            "Newly created 'Biology' deck should appear after dismissing sheet"
        )
    }

    /// Selects an emoji via the deck emoji picker button (using either the fallback curated popover
    /// when opened directly, the keyboard accessory toolbar's Browse button, or the icon button's context menu).
    private func selectDeckEmoji(
        _ emoji: String,
        using iconButton: XCUIElement,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let quickPickButton = app.buttons["deckEmoji.quickPick.\(emoji)"].firstMatch
        let browseToolbarButton = app.buttons["deckEmoji.toolbarBrowseButton"].firstMatch
        let doneToolbarButton = app.buttons["deckEmoji.toolbarDoneButton"].firstMatch

        iconButton.tap()

        let appeared = waitUntil(timeout: 3) {
            quickPickButton.exists || browseToolbarButton.exists || doneToolbarButton.exists
        }
        if browseToolbarButton.exists && browseToolbarButton.isHittable {
            browseToolbarButton.tap()
        } else if !quickPickButton.exists {
            if appeared && doneToolbarButton.exists && doneToolbarButton.isHittable {
                doneToolbarButton.tap()
            }
            // Fallback for headless simulator environments where the inputAccessoryView is suppressed:
            // open the curated popover from the button's context menu.
            iconButton.press(forDuration: 0.9)
            let browseMenuAction = app.buttons["Browse Emojis"].firstMatch
            XCTAssertTrue(
                waitUntilExists(browseMenuAction, timeout: Self.uiTimeout),
                "Expected Browse Emojis context menu action when keyboard toolbar is unavailable",
                file: file,
                line: line
            )
            browseMenuAction.tap()
        }

        XCTAssertTrue(
            waitUntilExists(quickPickButton, timeout: Self.uiTimeout),
            "Expected curated emoji quick-pick button for '\(emoji)'",
            file: file,
            line: line
        )
        quickPickButton.tap()
        XCTAssertTrue(
            waitUntilGone(quickPickButton, timeout: Self.uiTimeout),
            "Emoji popover should dismiss after picking '\(emoji)'",
            file: file,
            line: line
        )
    }

    func testNewDeckSheetEmojiInputAndClearFlow() {
        let app = launchApp(arguments: ["--uitesting", "--empty-db"])

        let createFirstDeck = app.buttons["today.createFirstDeckButton"]
        let fallbackCreate = app.buttons["Create first deck"]
        XCTAssertTrue(waitUntil(timeout: Self.uiTimeout) { createFirstDeck.exists || fallbackCreate.exists })
        (createFirstDeck.exists ? createFirstDeck : fallbackCreate).tap()

        // No Color section should exist in the redesigned NewDeckSheet.
        XCTAssertFalse(app.staticTexts["Color"].exists, "Color section must be removed from NewDeckSheet")

        let iconButton = app.buttons["newDeck.iconButton"]
        XCTAssertTrue(waitUntilExists(iconButton, timeout: Self.uiTimeout), "Deck icon button should exist")
        XCTAssertGreaterThanOrEqual(iconButton.frame.width, 43.5, "Deck icon button must meet 44pt HIG width")
        XCTAssertGreaterThanOrEqual(iconButton.frame.height, 43.5, "Deck icon button must meet 44pt HIG height")

        // Hidden EmojiKeyboardField must not surface as a duplicate interactive accessibility text field.
        XCTAssertFalse(
            app.textFields["deckEmoji.inputField"].exists,
            "Hidden EmojiKeyboardField must remain accessibility-hidden behind the SwiftUI Button"
        )

        selectDeckEmoji("🧬", using: iconButton, in: app)

        let clearButton = app.buttons["newDeck.clearIconButton"]
        XCTAssertTrue(waitUntilExists(clearButton, timeout: Self.uiTimeout), "Clear icon button should appear after selecting an emoji")
        XCTAssertGreaterThanOrEqual(clearButton.frame.width, 43.5, "Clear icon button must meet 44pt HIG width")
        XCTAssertGreaterThanOrEqual(clearButton.frame.height, 43.5, "Clear icon button must meet 44pt HIG height")
        XCTAssertTrue(
            iconButton.label.contains("🧬"),
            "Icon button accessibility label should reflect selected emoji '🧬', got '\(iconButton.label)'"
        )

        // Verify clearing works and setting another emoji replaces cleanly.
        clearButton.tap()
        XCTAssertTrue(waitUntilGone(clearButton, timeout: Self.uiTimeout), "Clear icon button should hide after clearing emoji")

        selectDeckEmoji("🔬", using: iconButton, in: app)
        XCTAssertTrue(waitUntilExists(clearButton, timeout: Self.uiTimeout))
        XCTAssertTrue(
            iconButton.label.contains("🔬"),
            "Icon button accessibility label should reflect replacement emoji '🔬', got '\(iconButton.label)'"
        )

        let nameField = app.textFields["newDeck.nameField"]
        nameField.tap()
        nameField.typeText("Molecular Bio")

        let createButton = app.buttons["newDeck.createButton"]
        XCTAssertTrue(createButton.isEnabled)
        createButton.tap()

        let createdLabel = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'Molecular Bio'")
        ).firstMatch
        XCTAssertTrue(waitUntilExists(createdLabel, timeout: Self.uiTimeout), "Created deck with emoji should appear")

        // Navigate into the newly created deck and verify the persisted "🔬" icon renders in DeckDetailView.
        tapPrimaryTab(in: app, identifier: "tab.decks", label: "Decks")
        tapDeckRow(named: "Molecular Bio", in: app)

        let detailWithEmoji = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS '🔬' AND label CONTAINS 'Molecular Bio'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(detailWithEmoji, timeout: Self.uiTimeout),
            "Persisted '🔬' deck icon must render in DeckDetailView navigation title after Create"
        )
    }

    func testDeckOptionsSheetEditAndClearDeckEmoji() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        tapPrimaryTab(in: app, identifier: "tab.decks", label: "Decks")
        tapDeckRow(named: "Rust", in: app)

        let actionsMenu = app.buttons["deckDetail.actionsMenu"].firstMatch
        XCTAssertTrue(waitUntilExists(actionsMenu, timeout: Self.uiTimeout), "Deck actions menu should exist")
        actionsMenu.tap()

        let deckOptionsAction = app.buttons["Deck Options"].firstMatch
        XCTAssertTrue(waitUntilExists(deckOptionsAction, timeout: Self.uiTimeout), "Deck Options menu item should exist")
        deckOptionsAction.tap()

        let iconButton = app.buttons["deckOptions.iconButton"].firstMatch
        XCTAssertTrue(waitUntilExists(iconButton, timeout: Self.uiTimeout), "DeckOptionsSheet icon button should appear")

        // 1. Set "🦀" on Rust deck and save.
        selectDeckEmoji("🦀", using: iconButton, in: app)
        let clearButton = app.buttons["deckOptions.clearIconButton"].firstMatch
        XCTAssertTrue(waitUntilExists(clearButton, timeout: Self.uiTimeout), "Clear icon button should appear in DeckOptionsSheet")
        XCTAssertTrue(iconButton.label.contains("🦀"))

        let saveButton = app.buttons["deckOptions.saveButton"].firstMatch
        XCTAssertTrue(waitUntilExists(saveButton, timeout: Self.uiTimeout))
        XCTAssertTrue(saveButton.isEnabled)
        saveButton.tap()

        let detailWithCrab = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS '🦀' AND label CONTAINS 'Rust'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(detailWithCrab, timeout: Self.uiTimeout),
            "DeckDetailView title should update to include '🦀' after saving DeckOptionsSheet"
        )

        // 2. Re-open DeckOptionsSheet, confirm persisted icon, clear it, and save.
        XCTAssertTrue(waitUntilExists(actionsMenu, timeout: Self.uiTimeout))
        actionsMenu.tap()
        XCTAssertTrue(waitUntilExists(deckOptionsAction, timeout: Self.uiTimeout))
        deckOptionsAction.tap()

        XCTAssertTrue(waitUntilExists(clearButton, timeout: Self.uiTimeout), "Persisted '🦀' should keep clear button visible on reopen")
        clearButton.tap()
        XCTAssertTrue(waitUntilGone(clearButton, timeout: Self.uiTimeout), "Clear button should hide after clearing icon")

        XCTAssertTrue(waitUntilExists(saveButton, timeout: Self.uiTimeout))
        saveButton.tap()

        XCTAssertTrue(
            waitUntilGone(detailWithCrab, timeout: Self.uiTimeout),
            "DeckDetailView title should remove '🦀' after clearing deck icon in DeckOptionsSheet"
        )
    }

    // MARK: - 2. Search 1-Tap Focus & Results

    func testSearchFocusAndResults() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        tapPrimaryTab(in: app, identifier: "tab.search", label: "Search")

        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(
            waitUntilExists(searchField, timeout: Self.uiTimeout),
            "Search field should appear immediately after selecting Search tab"
        )
        XCTAssertTrue(searchField.isHittable, "Search field should be hittable on Search tab")
        XCTAssertTrue(
            waitForKeyboardFocus(on: searchField, timeout: 5),
            "Search field should auto-focus on first tap of Search tab across both compact and regular widths"
        )
        assertSettingsButtonReachable(in: app, context: "Search tab")

        searchField.typeText("Pin")

        let matchingResult = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[cd] 'Pin<P>' OR label CONTAINS[cd] 'Rust'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(matchingResult, timeout: Self.uiTimeout),
            "Search for 'Pin' should display matching card/deck result"
        )
    }

    // MARK: - 3. Unified 4-Tab Decks Navigation & DeckDetail Inline Filter No Clipping

    func testIPadSplitViewAndDeckDetailNoClipping() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        assertFourTopLevelTabsWithoutOverflow(in: app)
        tapPrimaryTab(in: app, identifier: "tab.decks", label: "Decks")
        tapDeckRow(named: "Rust", in: app)

        let windowFrame = app.windows.firstMatch.frame
        let firstCard = app.buttons["deckDetail.cardRow"].firstMatch
        XCTAssertTrue(
            waitUntilExists(firstCard, timeout: Self.uiTimeout),
            "Rust deck cards should load in DeckDetailView"
        )
        XCTAssertTrue(firstCard.isHittable, "First card row should be hittable")
        XCTAssertGreaterThan(firstCard.frame.width, 200, "Card row should have full readable width")
        XCTAssertGreaterThanOrEqual(
            firstCard.frame.minX,
            windowFrame.minX,
            "Card row clipped left of window"
        )
        XCTAssertLessThanOrEqual(
            firstCard.frame.maxX,
            windowFrame.maxX + 1,
            "Card row clipped right of window"
        )

        // Verify DeckDetailView actions are present.
        XCTAssertTrue(
            waitUntilExists(app.buttons["deckDetail.studyButton"].firstMatch, timeout: Self.uiTimeout),
            "Study button should appear in DeckDetailView"
        )
        XCTAssertTrue(
            app.buttons["deckDetail.newCardButton"].firstMatch.exists,
            "New card toolbar button should appear in DeckDetailView"
        )

        // Inline RemNativeSearchBar: strictly 1 UISearchBar when deck has direct cards.
        let filterField = app.searchFields.firstMatch
        XCTAssertTrue(
            waitUntilExists(filterField, timeout: Self.uiTimeout),
            "Inline DeckDetailView card filter field should appear when deck has direct cards"
        )
        XCTAssertEqual(
            app.searchFields.count,
            1,
            "Expected exactly 1 inline filter field in DeckDetailView (found \(app.searchFields.count))"
        )
        XCTAssertTrue(filterField.isHittable, "DeckDetailView inline filter field should be hittable")
        filterField.tap()
        filterField.typeText("Pin")

        let pinCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'Pin'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(pinCard, timeout: Self.uiTimeout),
            "Card matching 'Pin' should remain visible after filtering"
        )

        let sendCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'Send differ'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilGone(sendCard, timeout: Self.uiTimeout),
            "Non-matching card should be filtered out by inline deck filter"
        )
    }

    // MARK: - 4. Study E2E Grade & Undo with Pre-Existing UUID daily_stats

    func testStudyGradeAndUndoSucceeds() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        let startReview = app.buttons["today.startReviewButton"].firstMatch
        XCTAssertTrue(
            waitUntilExists(startReview, timeout: Self.uiTimeout),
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
        XCTAssertTrue(waitUntilExists(showAnswer, timeout: Self.uiTimeout), "Show answer button should appear")
        XCTAssertTrue(showAnswer.isHittable)
        showAnswer.tap()

        for button in [againButton, hardButton, goodButton, easyButton] {
            XCTAssertTrue(waitUntilExists(button, timeout: Self.uiTimeout), "Grade button should exist")
            XCTAssertTrue(button.isHittable, "Grade button '\(button.identifier)' must be hittable")
        }
        assertNoErrorToast(in: app)
        goodButton.tap()

        // Wait for next card's Show answer button and ensure no UNIQUE / failed toast appeared.
        XCTAssertTrue(
            waitUntilExists(showAnswer, timeout: Self.uiTimeout),
            "Next card should advance after grading Good"
        )
        assertNoErrorToast(in: app)

        // Exercise Undo against the pre-existing UUID-keyed daily_stats row.
        XCTAssertTrue(waitUntilExists(undoButton, timeout: Self.uiTimeout), "Undo button should appear after grading")
        XCTAssertTrue(undoButton.isHittable, "Undo button should be hittable")
        undoButton.tap()

        XCTAssertTrue(
            waitUntilExists(showAnswer, timeout: Self.uiTimeout),
            "Card should return to unrevealed state after Undo"
        )
        assertNoErrorToast(in: app)

        // Grade three cards across Good, Again, Easy to verify repeated updates and hittability.
        let gradesToTest: [XCUIElement] = [goodButton, againButton, easyButton]
        for gradeButton in gradesToTest {
            XCTAssertTrue(waitUntilExists(showAnswer, timeout: Self.uiTimeout))
            XCTAssertTrue(showAnswer.isHittable)
            showAnswer.tap()

            for button in [againButton, hardButton, goodButton, easyButton] {
                XCTAssertTrue(waitUntilExists(button, timeout: Self.uiTimeout))
                XCTAssertTrue(button.isHittable, "Grade button '\(button.identifier)' must remain hittable")
            }
            assertNoErrorToast(in: app)
            gradeButton.tap()
            assertNoErrorToast(in: app)
        }

        // Wait briefly for the final grade commit to settle and re-check for error toasts.
        _ = waitUntilExists(showAnswer, timeout: 2)
        assertNoErrorToast(in: app)
    }

    // MARK: - 5. Settings Sheet & Stats Layout

    func testSettingsAuthButtonWidthAndStatsRender() {
        let app = launchApp(arguments: ["--uitesting", "--seed-fixture"])

        // Open Settings sheet from the trailing toolbar gear button.
        assertSettingsButtonReachable(in: app, context: "Today tab")
        openSettingsSheet(in: app)

        let appleButton = app.buttons["settings.signInAppleButton"]
        let googleButton = app.buttons["settings.signInGoogleButton"]
        XCTAssertTrue(
            waitUntilExists(appleButton, timeout: Self.uiTimeout),
            "Continue with Apple button should exist in Settings sheet"
        )
        XCTAssertTrue(
            waitUntilExists(googleButton, timeout: Self.uiTimeout),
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

        XCTAssertTrue(
            waitUntilGone(appleButton, timeout: Self.uiTimeout),
            "Settings sheet should dismiss after tapping Done"
        )

        // Navigate to Stats via the primary tab bar / floating pill.
        tapPrimaryTab(in: app, identifier: "tab.stats", label: "Stats")

        let emptyHistoryTitle = app.staticTexts["No review history yet"]
        XCTAssertTrue(
            waitUntilExists(emptyHistoryTitle, timeout: Self.uiTimeout),
            "Stats should render empty review history state on fresh fixture without review logs"
        )
        XCTAssertGreaterThan(emptyHistoryTitle.frame.width, 80)

        assertSettingsButtonReachable(in: app, context: "Stats tab")
    }

    // MARK: - 6. Large-Collection (188 Nested Decks / >1,000 Due) PR #326 Regression E2E

    func testLargeCollectionFourTabsNavigationFilterRotationAndSearch() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(arguments: ["--uitesting", "--seed-large-fixture"])

        // 1. Verify Today loads promptly with 4-digit due collection and strictly 4 top-level tabs
        //    (NO More overflow tab, NO dynamic folder/deck tabs).
        let startReview = app.buttons["today.startReviewButton"].firstMatch
        XCTAssertTrue(
            waitUntilExists(startReview, timeout: Self.uiTimeout),
            "Today should finish loading 188-deck / 1,420-due collection without hanging"
        )
        assertFourTopLevelTabsWithoutOverflow(in: app)
        assertSettingsButtonReachable(in: app, context: "Today tab (large collection)")

        // 2. Verify Settings button is reachable across all 4 tabs (Stats, Search, Decks).
        tapPrimaryTab(in: app, identifier: "tab.stats", label: "Stats")
        assertSettingsButtonReachable(in: app, context: "Stats tab (large collection)")

        tapPrimaryTab(in: app, identifier: "tab.search", label: "Search")

        // Verify Search tab works on regular & compact widths against 1,420 seeded cards.
        let globalSearchField = app.searchFields.firstMatch
        XCTAssertTrue(
            waitUntilExists(globalSearchField, timeout: Self.uiTimeout),
            "Search field should appear on Search tab in large collection"
        )
        assertSettingsButtonReachable(in: app, context: "Search tab (large collection)")
        XCTAssertTrue(globalSearchField.isHittable, "Search field should be hittable")
        if !waitForKeyboardFocus(on: globalSearchField, timeout: 4) {
            XCTFail("Search field should acquire keyboard focus automatically on Search tab")
        }
        globalSearchField.typeText("trapezius")

        let trapeziusHit = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[cd] 'trapezius'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(trapeziusHit, timeout: Self.uiTimeout),
            "Global Search should find 'trapezius' card across 188-deck collection"
        )

        // 3. Switch to Decks tab, navigate into nested parent deck (0 direct cards -> filter hidden),
        //    then drill into leaf deck (`Anatomy::Greys::back::muscles`) and exercise inline card filter.
        tapPrimaryTab(in: app, identifier: "tab.decks", label: "Decks")
        assertSettingsButtonReachable(in: app, context: "Decks tab (large collection)")
        assertFourTopLevelTabsWithoutOverflow(in: app)

        tapDeckRow(named: "Anatomy", in: app)
        let greysSubdeck = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[cd] 'Greys'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(greysSubdeck, timeout: Self.uiTimeout),
            "Anatomy DeckDetailView should display 'Greys' subdeck"
        )
        XCTAssertEqual(
            app.searchFields.count,
            0,
            "Inline card filter must stay hidden when parent deck has 0 direct cards"
        )

        tapDeckRow(named: "Greys", in: app)
        tapDeckRow(named: "back", in: app)
        tapDeckRow(named: "muscles", in: app)

        let leafCard = app.buttons["deckDetail.cardRow"].firstMatch
        XCTAssertTrue(
            waitUntilExists(leafCard, timeout: Self.uiTimeout),
            "Nested leaf deck 'muscles' should load its 10 direct cards"
        )
        XCTAssertTrue(leafCard.isHittable, "Leaf deck card row should be hittable")

        let inlineFilter = app.searchFields.firstMatch
        XCTAssertTrue(
            waitUntilExists(inlineFilter, timeout: Self.uiTimeout),
            "Inline card filter should appear for leaf deck with direct cards"
        )
        XCTAssertEqual(app.searchFields.count, 1, "Expected exactly 1 inline card filter in DeckDetailView")
        inlineFilter.tap()
        inlineFilter.typeText("trapezius")

        let trapeziusCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'trapezius'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilExists(trapeziusCard, timeout: Self.uiTimeout),
            "Inline filter should retain matching 'trapezius' card"
        )
        let latissimusCard = app.buttons.matching(
            NSPredicate(format: "identifier == 'deckDetail.cardRow' AND label CONTAINS[cd] 'latissimus'")
        ).firstMatch
        XCTAssertTrue(
            waitUntilGone(latissimusCard, timeout: Self.uiTimeout),
            "Inline filter should hide non-matching 'latissimus' card"
        )

        // 4. Portrait <-> Landscape rotation stress inside DeckDetailView + RootTabView (must not crash
        //    or produce overflow tabs).
        let portraitSize = app.windows.firstMatch.frame.size
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) {
                let current = app.windows.firstMatch.frame.size
                return current.width > current.height
            },
            "App window should rotate cleanly to landscape (portrait was \(portraitSize))"
        )
        XCTAssertTrue(
            waitUntilExists(trapeziusCard, timeout: Self.uiTimeout),
            "Filtered card must remain visible after rotating to landscape"
        )
        assertFourTopLevelTabsWithoutOverflow(in: app)

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(
            waitUntil(timeout: Self.uiTimeout) {
                let current = app.windows.firstMatch.frame.size
                return current.height > current.width
            },
            "App window should rotate cleanly back to portrait"
        )
        XCTAssertTrue(
            waitUntilExists(trapeziusCard, timeout: Self.uiTimeout),
            "Filtered card must remain visible after rotating back to portrait"
        )
        assertFourTopLevelTabsWithoutOverflow(in: app)
        assertNoErrorToast(in: app)
    }
}
