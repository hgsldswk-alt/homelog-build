import XCTest

final class FlowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        executionTimeAllowance = 900
    }

    private func launch(_ language: String = "en", extra: [String] = []) {
        app = XCUIApplication()
        let locale = ["en": "en_US", "zh-Hans": "zh_CN", "zh-Hant": "zh_TW", "ja": "ja_JP"][language] ?? "en_US"
        app.launchArguments = ["-seed", "-AppleLanguages", "(\(language))", "-AppleLocale", locale] + extra
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func prefix(_ id: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", id)).firstMatch
    }

    private func tap(_ element: XCUIElement, scroll: Bool = false, timeout: TimeInterval? = nil,
                     file: StaticString = #filePath, line: UInt = #line) {
        _ = element.waitForExistence(timeout: timeout ?? (scroll ? 2 : 7))
        if scroll {
            for _ in 0..<5 {
                if element.exists && element.isHittable { break }
                app.swipeUp()
            }
        }
        XCTAssertTrue(element.exists && element.isHittable, "\(element)", file: file, line: line)
        element.tap()
    }

    private func tap(_ id: String, scroll: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        tap(element(id), scroll: scroll, file: file, line: line)
    }

    private func finishKeyboard(file: StaticString = #filePath, line: UInt = #line) {
        if app.keyboards.firstMatch.exists {
            let done = app.keyboards.buttons["Done"]
            if done.exists { done.tap() } else { app.typeText("\n") }
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4), file: file, line: line)
    }

    private func shot(_ name: String, screen: XCUIScreenshot? = nil) throws {
        let screenshot = screen ?? app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let path = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SHOTS_DIR"] {
            do {
                let root = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try screenshot.pngRepresentation.write(to: root.appendingPathComponent(name + ".png"))
            } catch {
                add(XCTAttachment(string: "Use xcresult attachment: \(error)"))
            }
        }
    }

    func testLocalCoreToolsHaveDirectHomeLogAndSettingsEntrances() {
        launch(extra: ["-skip-first-paywall"])
        tap("tile-calendar", scroll: true)
        XCTAssertTrue(element("calendar-display").exists)
        let calendarMonth = element("calendar-month")
        XCTAssertTrue(calendarMonth.waitForExistence(timeout: 15))
        let previousMonth = calendarMonth.label
        tap("calendar-next")
        let monthChanged = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label != %@", previousMonth),
            object: calendarMonth
        )
        XCTAssertEqual(XCTWaiter.wait(for: [monthChanged], timeout: 15), .completed, "Calendar month did not change")
        let firstDay = app.buttons["calendar-day-1"]
        if !firstDay.waitForExistence(timeout: 15) {
            let scrollView = app.scrollViews.firstMatch
            let start = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            let end = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: end)
            XCTAssertTrue(firstDay.waitForExistence(timeout: 15), "Next month's first day is missing")
        }
        tap("go-back")

        tap("tile-suggestions", scroll: true)
        XCTAssertTrue(element("suggest-focus").exists)
        tap("go-back")

        tap("tile-fault", scroll: true)
        XCTAssertTrue(element("fault-symptom").exists)
        XCTAssertTrue(element("fault-photo").exists)
        tap("go-back")

        tap("tab-log")
        tap("log-contractor-quotes")
        XCTAssertTrue(element("contractor-request").exists)
        XCTAssertTrue(element("contractor-area").exists)
        tap("go-back")

        tap("log-settings")
        tap("settings-nearby-sync", scroll: true)
        XCTAssertTrue(element("nearby-start").exists)
        XCTAssertTrue(element("nearby-code").exists)
    }

    func testFirstPaywallCareCopyPaintFilterPDFAndChecklist() throws {
        launch()
        tap("paywall-close")
        tap("complete-next")
        tap("undo-completion")
        XCTAssertTrue(element("complete-next").exists)
        XCTAssertTrue(element("undo-completion").waitForNonExistence(timeout: 4))

        tap("tile-devices")
        tap(prefix("item-appliance-"))
        tap("copy-model")
        XCTAssertTrue(app.staticTexts["Copied"].exists)
        tap("dismiss-message")
        tap("go-back")
        tap("go-back")

        tap("tile-paint")
        tap("add-paint")
        tap("item-name")
        element("item-name").typeText("Test Olive")
        finishKeyboard()
        tap("field-code")
        element("field-code").typeText("OL-30")
        finishKeyboard()
        tap("save-item")
        XCTAssertTrue(element("add-paint").waitForExistence(timeout: 6))
        tap("go-back")

        tap("tab-log")
        tap("filter-expense")
        XCTAssertTrue(prefix("entry-expense-").waitForExistence(timeout: 4))
        XCTAssertFalse(prefix("entry-repair-").exists)
        tap("tab-archive")
        tap("export-pdf")
        XCTAssertTrue(element("sample-notice").waitForExistence(timeout: 5))
        tap("generate-pdf")
        XCTAssertTrue(element("pdf-preview").waitForExistence(timeout: 8))
        tap("close-panel")
        tap("export-pdf")
        XCTAssertTrue(element("buy-pro").waitForExistence(timeout: 5))
        tap("continue-free")

        tap("archive-settings")
        tap("settings-checklist", scroll: true)
        let code = "HL1:" + Data(#"{"version":1,"tasks":[{"title":"Clean rails","cycle":{"unit":"month","count":1,"months":[]}}]}"#.utf8).base64EncodedString()
        tap("checklist-code")
        element("checklist-code").typeText(code)
        finishKeyboard()
        tap("preview-code")
        tap("import-checklist", scroll: true)
        let added = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "1 added")).firstMatch
        if !added.waitForExistence(timeout: 10) {
            let texts = app.staticTexts.allElementsBoundByIndex.prefix(60).map(\.label).joined(separator: " | ")
            let buttons = app.buttons.allElementsBoundByIndex.prefix(40).map(\.identifier).joined(separator: ",")
            XCTFail("导入后没看到 1 added。文字: \(texts) ｜按钮: \(buttons)")
        }
    }

    func testQuickLogFromFirstOpen() {
        launch(extra: ["-skip-first-paywall"])
        tap("quick-log")
        let input = element("entry-title")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        input.typeText("Checked the water valve")
        finishKeyboard()
        tap("save-entry")
        tap("tab-log")
        XCTAssertTrue(app.staticTexts["Checked the water valve"].waitForExistence(timeout: 5))
    }

    func testStateShots() throws {
        let cases: [(name: String, flag: String?, text: String)] = [
            ("paid-02-state-normal", nil, "In 3 days"),
            ("paid-03-state-today", "-state-today", "Due today"),
            ("paid-04-state-overdue", "-state-overdue", "5 days overdue"),
            ("paid-05-state-done", "-state-done", "All done this month"),
            ("paid-06-state-empty", "-state-empty", "What would you like to maintain first?"),
            ("paid-07-state-unknown", "-state-unknown", "Fix porch swing"),
            ("paid-08-state-denied", "-notify-denied", "In 3 days")
        ]
        for state in cases {
            launch("en", extra: ["-skip-first-paywall"] + [state.flag].compactMap { $0 })
            XCTAssertTrue(app.staticTexts[state.text].waitForExistence(timeout: 7), state.name)
            if state.flag == "-state-empty" {
                XCTAssertTrue(element("apply-template").isHittable)
                XCTAssertFalse(element("complete-next").exists)
            } else {
                XCTAssertTrue(element("complete-next").isHittable)
            }
            let settings = app.buttons["notification-settings"]
            if state.flag == "-notify-denied" {
                XCTAssertTrue(settings.waitForExistence(timeout: 7))
                XCTAssertTrue(settings.isHittable)
            } else {
                XCTAssertFalse(settings.exists)
            }
            try shot(state.name)
            app.terminate()
        }
    }


    func testFamilySharingScreensAndReadOnlyControls() throws {
        launch(extra: ["-skip-first-paywall"])
        tap("today-settings")
        tap("settings-family-sharing", scroll: true)
        XCTAssertTrue(element("share-permission").waitForExistence(timeout: 5))
        XCTAssertTrue(element("share-invite").isEnabled)
        try shot("paid-09-family-sharing")
        app.terminate()

        launch(extra: ["-skip-first-paywall", "-share-signed-out"])
        tap("today-settings")
        tap("settings-family-sharing", scroll: true)
        XCTAssertTrue(element("share-signed-out").waitForExistence(timeout: 5))
        XCTAssertFalse(element("share-invite").exists)
        try shot("paid-10-family-local-mode")
        tap("close-panel")
        XCTAssertTrue(element("quick-log").isEnabled)
        app.terminate()

        launch(extra: ["-skip-first-paywall", "-share-viewer", "-project-seed"])
        XCTAssertFalse(element("complete-next").isEnabled)
        tap("tile-renovation")
        XCTAssertTrue(element("project-read-only").waitForExistence(timeout: 5))
        XCTAssertFalse(element("project-add").exists)
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                                         object: prefix("project-quick-check-"))],
                                        timeout: 10), .completed)
        tap(prefix("project-row-"))
        XCTAssertTrue(app.staticTexts["Kitchen refresh"].exists)
        XCTAssertFalse(element("project-task-add").exists)
        try shot("paid-11-project-view-only")
        tap("go-back")
        tap("go-back")
        tap("today-settings")
        tap("settings-family-sharing", scroll: true)
        XCTAssertTrue(element("share-manage").waitForExistence(timeout: 5))
        XCTAssertTrue(element("share-reminders").exists)
        XCTAssertFalse(element("share-invite").exists)
    }

    func testRenovationFreeCreateChecklistAndArchive() throws {
        launch(extra: ["-skip-first-paywall"])
        tap("tile-renovation")
        XCTAssertTrue(element("projects-empty").waitForExistence(timeout: 5))
        try shot("paid-12-project-list-empty")
        tap("project-add")
        XCTAssertTrue(element("project-name").waitForExistence(timeout: 5))
        try shot("paid-13-project-editor")
        tap("project-name")
        element("project-name").typeText("Refresh the kitchen")
        finishKeyboard()
        tap("project-save")
        XCTAssertTrue(element("project-limit").waitForExistence(timeout: 5))
        tap(prefix("project-row-"))
        tap("project-task-add", scroll: true)
        XCTAssertTrue(element("project-task-title").waitForExistence(timeout: 5))
        try shot("paid-14-project-task-editor")
        tap("project-task-title")
        element("project-task-title").typeText("Measure doorway")
        tap("project-task-save")
        tap("go-back")
        tap(prefix("project-quick-check-"))
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                                         object: prefix("project-quick-check-"))],
                                        timeout: 10), .completed)
        tap(prefix("project-row-"))
        XCTAssertTrue(app.staticTexts["1 of 1 tasks done"].exists)
        tap("project-edit")
        tap("project-status")
        tap(app.buttons["Archived"].firstMatch)
        tap("project-save")
        tap("go-back")
        tap("project-add")
        XCTAssertTrue(element("project-name").waitForExistence(timeout: 5))
    }

    func testRenovationBudgetTimelineLogAndPaidPDF() throws {
        launch(extra: ["-skip-first-paywall", "-project-seed", "-pro"])
        tap("tile-renovation")
        XCTAssertFalse(element("project-limit").exists)
        tap(prefix("project-row-"))
        XCTAssertTrue(element("project-progress").waitForExistence(timeout: 5))
        try shot("paid-15-project-checklist")
        tap(app.buttons["Budget"])
        XCTAssertTrue(element("project-over-budget").waitForExistence(timeout: 5))
        try shot("paid-16-project-budget")
        tap(prefix("project-budget-item-"), scroll: true)
        XCTAssertTrue(element("project-link-expense").waitForExistence(timeout: 5))
        try shot("paid-17-project-budget-editor")
        tap("close-panel")
        if !app.buttons["Timeline"].isHittable { app.swipeDown() }
        tap(app.buttons["Timeline"])
        XCTAssertTrue(app.staticTexts["Overdue"].waitForExistence(timeout: 5))
        try shot("paid-18-project-timeline")
        tap("project-milestone-add", scroll: true)
        XCTAssertTrue(element("project-milestone-title").waitForExistence(timeout: 5))
        try shot("paid-19-project-milestone-editor")
        tap("close-panel")
        tap("project-pdf", scroll: true)
        XCTAssertTrue(element("pdf-preview").waitForExistence(timeout: 8))
        try shot("paid-20-project-pdf")
        tap("close-panel")
        tap("go-back")
        tap("go-back")
        tap("tab-log")
        tap("filter-expense")
        tap(prefix("entry-project-"), scroll: true)
        XCTAssertTrue(app.staticTexts["Kitchen refresh"].waitForExistence(timeout: 5))
        tap("go-back")
        tap("archive-settings")
        tap(element("settings-spending"), scroll: true, timeout: 15)
        tap("spending-group-project")
        tap("generate-spending", scroll: true)
        let projectRow = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Kitchen refresh")).firstMatch
        XCTAssertTrue(projectRow.waitForExistence(timeout: 5))
        try shot("paid-21-project-spending")
    }

    func testInvitedEditorCanUpdateExistingProjectAtNoCharge() {
        launch(extra: ["-skip-first-paywall", "-share-editor", "-project-seed"])
        tap("tile-renovation")
        XCTAssertTrue(element("project-guest").waitForExistence(timeout: 5))
        XCTAssertFalse(element("project-add").exists)
        tap(prefix("project-quick-check-"))
        tap(prefix("project-row-"))
        XCTAssertTrue(app.staticTexts["2 of 2 tasks done"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("project-task-add").exists)
        XCTAssertFalse(element("project-edit").exists)
    }

    func testStoreScreenshots() throws {
        for language in ["en", "zh-Hans", "zh-Hant", "ja"] {
            launch(language, extra: ["-skip-first-paywall"])
            XCTAssertTrue(element("complete-next").waitForExistence(timeout: 7))
            try shot("store-\(language)-01-home")
            tap("tile-devices")
            tap(prefix("item-appliance-"))
            XCTAssertTrue(element("copy-model").waitForExistence(timeout: 5))
            try shot("store-\(language)-02-device")
            tap("go-back")
            tap("go-back")
            tap("tile-paint")
            XCTAssertTrue(element("add-paint").waitForExistence(timeout: 5))
            try shot("store-\(language)-03-paint")
            tap("go-back")
            tap("tab-log")
            XCTAssertTrue(element("filter-all").waitForExistence(timeout: 5))
            try shot("store-\(language)-04-log")
            tap("tab-archive")
            XCTAssertTrue(element("export-pdf").waitForExistence(timeout: 5))
            try shot("store-\(language)-05-archive")
            app.terminate()
        }
        launch("en", extra: ["-paywall"])
        XCTAssertTrue(element("buy-pro").waitForExistence(timeout: 6))
        XCTAssertLessThan(abs(app.frame.maxY - element("restore-purchases").frame.maxY), 58)
        try shot("paid-01-paywall")
    }
}
