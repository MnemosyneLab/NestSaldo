import XCTest

final class SettingsUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func environment(_ key: String) throws -> String { try XCTUnwrap(ProcessInfo.processInfo.environment[key]) }

    @MainActor private func start() throws -> XCUIApplication {
        let app = XCUIApplication(url: URL(filePath: try environment("NATIVE_OVERVIEW_QA_APP")))
        NSLog("NESTSALDO_QA_LAUNCH_READY")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 25))
        app.buttons["sidebar-settings"].click()
        XCTAssertTrue(app.buttons["settings-appearance-light"].waitForExistence(timeout: 8))
        return app
    }

    private func localized(_ key: String, language: String) throws -> String {
        let resources = try XCTUnwrap(Bundle(url: URL(filePath: try environment("NATIVE_OVERVIEW_QA_APP")))?.resourceURL)
        let bundle = try XCTUnwrap(Bundle(url: resources.appending(path: language + ".lproj")))
        let result = bundle.localizedString(forKey: key, value: nil, table: nil)
        XCTAssertNotEqual(result, key, "Untranslated \(language) / \(key)")
        return result
    }

    private func labels(_ key: String) throws -> [String] {
        try ["en", "zh-Hans", "zh-Hant", "ja"].map { try localized(key, language: $0) }
    }

    private func labelIs(_ options: [String]) -> NSPredicate {
        NSPredicate(format: "label IN %@ OR title IN %@ OR value IN %@", options, options, options)
    }

    @MainActor private func section(_ name: String, _ app: XCUIApplication) throws {
        let options = try labels("catalog.preferences.section." + name)
        let popup = app.popUpButtons["settings-sections"]
        if popup.exists && popup.isHittable {
            popup.click()
            app.menuItems.matching(labelIs(options)).firstMatch.click()
        } else {
            let group = app.descendants(matching: .any).matching(identifier: "settings-sections").firstMatch
            let segment = group.descendants(matching: .any).matching(labelIs(options)).firstMatch
            XCTAssertTrue(segment.waitForExistence(timeout: 5))
            segment.click()
        }
    }

    @MainActor private func pick(_ field: String, _ key: String, _ app: XCUIApplication) throws {
        let popup = app.popUpButtons["settings-" + field]
        XCTAssertTrue(popup.waitForExistence(timeout: 5))
        let scroll = app.scrollViews["settings-scroll"]
        for _ in 0..<4 {
            let frame = popup.frame
            let viewport = scroll.frame
            guard !viewport.contains(frame) || frame.isEmpty else { break }
            let direction: CGFloat = frame.midY < viewport.minY ? 1 : -1
            scroll.scroll(byDeltaX: 0, deltaY: direction * 350)
        }
        popup.click()
        let item = app.menuItems.matching(labelIs(try labels(key))).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), key)
        item.click()
    }

    @MainActor private func expect(_ element: XCUIElement, label key: String) throws {
        let expectation = XCTNSPredicateExpectation(predicate: labelIs(try labels(key)), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, key)
    }

    @MainActor private func save(_ app: XCUIApplication) throws {
        app.buttons["settings-save"].click()
        try expect(app.descendants(matching: .any)["settings-notice"], label: "catalog.preferences.saved")
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) throws {
        if ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_SKIP_SCREENSHOTS"] == "1" { return }
        let path = URL(filePath: try environment("NATIVE_OVERVIEW_QA_RUN")).appending(path: "screenshots").appending(path: name + ".png")
        try app.windows.firstMatch.screenshot().pngRepresentation.write(to: path, options: .atomic)
    }

    @MainActor func testAutomaticWealthReports() throws {
        let app = try start()
        defer { app.terminate() }
        let scroll = app.scrollViews["settings-scroll"]
        let create = app.checkBoxes["settings-autoGenerateReports"]
        let update = app.checkBoxes["settings-autoUpdateReports"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        for _ in 0..<5 where !update.isHittable {
            scroll.scroll(byDeltaX: 0, deltaY: -360)
        }
        XCTAssertEqual(create.value as? Int, 0)
        XCTAssertEqual(update.value as? Int, 0)
        update.click()
        XCTAssertEqual(create.value as? Int, 0)
        XCTAssertEqual(update.value as? Int, 1)
        app.buttons["settings-discard"].click()
        XCTAssertEqual(update.value as? Int, 0)
        create.click()
        try save(app)
        func attachWindow(_ name: String) {
            guard ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_SKIP_SCREENSHOTS"] != "1" else { return }
            let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        attachWindow("settings-wealth-reports")
        app.buttons["sidebar-wealthReports"].click()
        // Do not click a missing row: that would generate it manually.
        let current = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'wealth-report-month-' AND (label CONTAINS 'V1' OR title CONTAINS 'V1')"
        )).firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 20))
        attachWindow("automatic-wealth-report")
    }

    @MainActor func testSettingsSaveAndApply() throws {
        let app = try start()
        defer { app.terminate() }
        try pick("decimalSeparator", "catalog.preferences.mark.comma", app)
        XCTAssertTrue(app.descendants(matching: .any)["settings-separator-error"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings-save"].isEnabled)
        try capture(app, "settings-validation")
        app.buttons["settings-discard"].click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-separator-error"].waitForNonExistence(timeout: 5))

        try section("market", app)
        let input = app.secureTextFields["settings-key-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings-save-key"].isEnabled)
        input.click()
        input.typeText("qa-unsaved-key")
        app.buttons["sidebar-overview"].click()
        app.buttons["navigation-back"].click()
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertEqual(input.value as? String, "")
        XCTAssertFalse(app.buttons["settings-save-key"].isEnabled)
        input.click()
        input.typeText("qa-synthetic-key")
        app.buttons["settings-save-key"].click()
        try expect(app.descendants(matching: .any)["settings-key-status"], label: "catalog.preferences.keyPresent")
        app.buttons["settings-replace-key"].click()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual((input.value as? String) ?? "", "")
        let cancel = app.buttons.matching(labelIs(try labels("catalog.preferences.cancel"))).firstMatch
        cancel.click()
        XCTAssertTrue(app.buttons["settings-replace-key"].waitForExistence(timeout: 5))
        app.buttons["settings-reset"].click()
        XCTAssertTrue(app.buttons["settings-confirm-reset"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["settings-confirm-reset"].waitForNonExistence(timeout: 5))
        app.buttons["settings-reset"].click()
        app.buttons["settings-confirm-reset"].click()
        try expect(app.descendants(matching: .any)["settings-notice"], label: "catalog.preferences.restored")
        try expect(app.descendants(matching: .any)["settings-key-status"], label: "catalog.preferences.keyPresent")
        try pick("quoteCacheTTL", "catalog.preferences.ttl.3h", app)
        try save(app)
        try capture(app, "settings-market")

        try section("diagnostics", app)
        try pick("logLevel", "catalog.preferences.log.info", app)
        try save(app)
        let copy = app.buttons["settings-copy-log-path"]
        copy.click()
        try expect(copy, label: "catalog.preferences.copied")
        try section("about", app)
        let about = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@",
                                                       "com.mnemosynelab.nestsaldo.qa", "com.mnemosynelab.nestsaldo.qa")).firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        try capture(app, "settings-about")

        try section("general", app)
        try pick("groupingSeparator", "catalog.preferences.mark.space", app)
        let grouping = app.popUpButtons["settings-groupingSeparator"].frame
        let decimal = app.popUpButtons["settings-decimalSeparator"].frame
        XCTAssertGreaterThan(grouping.width, 0)
        XCTAssertEqual(grouping.minX, decimal.minX, accuracy: 1)
        XCTAssertEqual(grouping.maxX, decimal.maxX, accuracy: 1)
        let groupingLabel = app.staticTexts.matching(labelIs(try labels("catalog.preferences.groupingSeparator"))).firstMatch
        let decimalLabel = app.staticTexts.matching(labelIs(try labels("catalog.preferences.decimalSeparator"))).firstMatch
        XCTAssertTrue(groupingLabel.exists && decimalLabel.exists)
        XCTAssertEqual(groupingLabel.frame.minX, decimalLabel.frame.minX, accuracy: 1)
        try pick("decimalSeparator", "catalog.preferences.mark.comma", app)
        try pick("dateFormat", "catalog.preferences.date.day-first", app)
        app.buttons["sidebar-overview"].click()
        app.buttons["navigation-back"].click()
        try expect(app.popUpButtons["settings-dateFormat"], label: "catalog.preferences.date.day-first")
        app.buttons["navigation-forward"].click()
        app.typeKey(",", modifierFlags: .command)
        try expect(app.popUpButtons["settings-dateFormat"], label: "catalog.preferences.date.day-first")
        XCTAssertTrue(app.buttons["settings-save"].isEnabled)
        try pick("timeFormat", "catalog.preferences.time.12h", app)
        app.buttons["settings-theme-purple"].click()
        app.buttons["settings-appearance-dark"].click()
        app.buttons["settings-appearance-system"].click()
        app.buttons["settings-appearance-dark"].click()
        try expect(app.popUpButtons["settings-dateFormat"], label: "catalog.preferences.date.day-first")
        try pick("language", "languageJapanese", app)
        let timezone = app.staticTexts["settings-timezone"]
        XCTAssertTrue(timezone.exists)
        XCTAssertTrue(timezone.label == "UTC" || timezone.value as? String == "UTC")
        XCTAssertFalse(app.buttons["settings-timezone"].exists)
        try save(app)
        let sidebar = app.buttons["sidebar-settings"]
        XCTAssertEqual(sidebar.label, try localized("settings", language: "ja"))
        try expect(app.buttons["settings-appearance-dark"], label: "appearanceDark")
        try capture(app, "settings-general-japanese-dark")
    }

    @MainActor func testAppearanceCardsPreserveDateDraft() throws {
        let app = try start()
        defer { app.terminate() }
        try pick("dateFormat", "catalog.preferences.date.day-first", app)
        let saveButton = app.buttons["settings-save"]
        XCTAssertTrue(saveButton.isEnabled)
        for option in ["light", "dark", "system", "dark"] {
            let card = app.buttons["settings-appearance-" + option]
            card.click()
            XCTAssertTrue(card.wait(for: \.isSelected, toEqual: true, timeout: 5))
            try expect(app.popUpButtons["settings-dateFormat"], label: "catalog.preferences.date.day-first")
            XCTAssertTrue(saveButton.isEnabled)
        }
        let accent = app.buttons["settings-theme-purple"]
        accent.click()
        XCTAssertTrue(accent.wait(for: \.isSelected, toEqual: true, timeout: 5))
        try save(app)
        XCTAssertFalse(saveButton.isEnabled)
    }

    @MainActor func testAppearanceCardsReopenWithSavedDate() throws {
        let app = try start()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["settings-appearance-dark"].isSelected)
        XCTAssertTrue(app.buttons["settings-theme-purple"].isSelected)
        try expect(app.popUpButtons["settings-dateFormat"], label: "catalog.preferences.date.day-first")
        XCTAssertFalse(app.buttons["settings-save"].isEnabled)
    }

    @MainActor func testSettingsReopensSavedPreferences() throws {
        let app = try start()
        defer { app.terminate() }
        try expect(app.buttons["settings-theme-purple"], label: "catalog.preferences.accent.purple")
        try expect(app.popUpButtons["settings-groupingSeparator"], label: "catalog.preferences.mark.space")
        try expect(app.popUpButtons["settings-decimalSeparator"], label: "catalog.preferences.mark.comma")
        try expect(app.popUpButtons["settings-dateFormat"], label: "catalog.preferences.date.day-first")
        try expect(app.popUpButtons["settings-timeFormat"], label: "catalog.preferences.time.12h")
        let timezone = app.staticTexts["settings-timezone"]
        XCTAssertTrue(timezone.label == "UTC" || timezone.value as? String == "UTC")
        XCTAssertFalse(app.buttons["settings-timezone"].exists)
        try section("diagnostics", app)
        try expect(app.popUpButtons["settings-logLevel"], label: "catalog.preferences.log.info")
        try section("market", app)
        try expect(app.popUpButtons["settings-quoteCacheTTL"], label: "catalog.preferences.ttl.3h")
        try expect(app.descendants(matching: .any)["settings-key-status"], label: "catalog.preferences.keyPresent")
        app.buttons["settings-remove-key"].click()
        app.buttons["settings-confirm-remove-key"].click()
        try expect(app.descendants(matching: .any)["settings-key-status"], label: "catalog.preferences.keyMissing")
        try capture(app, "settings-reopened-market")
    }

    @MainActor func testWealthReportDetailCurrencySwitchAndBatchDialog() throws {
        let app = try start()
        defer { app.terminate() }
        app.buttons["sidebar-wealthReports"].click()
        XCTAssertTrue(app.descendants(matching: .any)["wealth-reports-index"].waitForExistence(timeout: 10))
        let batchButton = app.buttons["wealth-reports-batch"]
        if batchButton.waitForExistence(timeout: 5), batchButton.isEnabled {
            batchButton.click()
            XCTAssertTrue(app.buttons["wealth-batch-run"].waitForExistence(timeout: 5))
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(app.buttons["wealth-batch-run"].waitForNonExistence(timeout: 5))
        }
        let reportRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'wealth-report-'")).firstMatch
        XCTAssertTrue(reportRow.waitForExistence(timeout: 10))
        reportRow.click()
        XCTAssertTrue(app.descendants(matching: .any)["wealth-report-detail"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["wealth-report-summary"].waitForExistence(timeout: 10))
        let nativeCurrency = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'wealth-report-native-'")).firstMatch
        if nativeCurrency.waitForExistence(timeout: 5) {
            nativeCurrency.click()
            XCTAssertTrue(app.descendants(matching: .any)["wealth-report-summary"].waitForExistence(timeout: 10))
        }
        app.buttons["wealth-reports-back"].click()
        XCTAssertTrue(app.descendants(matching: .any)["wealth-reports-index"].waitForExistence(timeout: 10))
    }

    @MainActor func testSettingsLocalDataAndExternalMCPControls() throws {
        let app = try start()
        defer { app.terminate() }
        try section("data", app)
        XCTAssertTrue(app.buttons["settings-data-backup"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings-data-restore"].waitForExistence(timeout: 5))
        try section("mcp", app)
        XCTAssertTrue(app.descendants(matching: .any)["mcp-status"].waitForExistence(timeout: 5))
    }
}
