import XCTest

final class SettingsUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func environment(_ key: String) throws -> String { try XCTUnwrap(ProcessInfo.processInfo.environment[key]) }

    @MainActor private func start() throws -> XCUIApplication {
        let app = XCUIApplication(url: URL(filePath: try environment("NATIVE_OVERVIEW_QA_APP")))
        NSLog("NESTWORTH_QA_LAUNCH_READY")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 25))
        app.buttons["sidebar-settings"].click()
        XCTAssertTrue(app.popUpButtons["settings-appearance"].waitForExistence(timeout: 8))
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
        let path = URL(filePath: try environment("NATIVE_OVERVIEW_QA_RUN")).appending(path: "screenshots").appending(path: name + ".png")
        try app.windows.firstMatch.screenshot().pngRepresentation.write(to: path, options: .atomic)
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
                                                       "com.mnemosynelab.nestworth.qa", "com.mnemosynelab.nestworth.qa")).firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        try capture(app, "settings-about")

        try section("general", app)
        try pick("groupingSeparator", "catalog.preferences.mark.space", app)
        try pick("decimalSeparator", "catalog.preferences.mark.comma", app)
        try pick("dateFormat", "catalog.preferences.date.day-first", app)
        try pick("timeFormat", "catalog.preferences.time.12h", app)
        try pick("accent", "catalog.preferences.accent.mint", app)
        try pick("appearance", "appearanceDark", app)
        try pick("language", "languageJapanese", app)
        app.buttons["settings-timezone"].click()
        let search = app.searchFields["settings-timezone-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("Asia/T")
        let taipei = app.buttons["settings-timezone-row-Asia/Taipei"]
        XCTAssertTrue(taipei.waitForExistence(timeout: 5))
        taipei.click()
        app.buttons["settings-timezone-choose"].click()
        let timezone = app.buttons["settings-timezone"]
        XCTAssertTrue((timezone.value as? String)?.contains("Asia/Taipei") == true)
        timezone.click()
        search.typeText("Asia/T")
        let matches = TimeZone.knownTimeZoneIdentifiers.filter { $0.hasPrefix("Asia/T") }.sorted()
        let taipeiIndex = try XCTUnwrap(matches.firstIndex(of: "Asia/Taipei"))
        let nextZone = try XCTUnwrap(matches.dropFirst(taipeiIndex + 1).first)
        search.typeKey(.downArrow, modifierFlags: [])
        search.typeKey(.return, modifierFlags: [])
        XCTAssertTrue((timezone.value as? String)?.contains(nextZone) == true)
        timezone.click()
        search.typeText("Asia/Tokyo")
        search.typeKey(.return, modifierFlags: [])
        XCTAssertTrue((timezone.value as? String)?.contains("Asia/Tokyo") == true)
        try save(app)
        let sidebar = app.buttons["sidebar-settings"]
        XCTAssertEqual(sidebar.label, try localized("settings", language: "ja"))
        try expect(app.popUpButtons["settings-appearance"], label: "appearanceDark")
        try capture(app, "settings-general-japanese-dark")
    }

    @MainActor func testSettingsReopensSavedPreferences() throws {
        let app = try start()
        defer { app.terminate() }
        try expect(app.popUpButtons["settings-accent"], label: "catalog.preferences.accent.mint")
        try expect(app.popUpButtons["settings-groupingSeparator"], label: "catalog.preferences.mark.space")
        try expect(app.popUpButtons["settings-decimalSeparator"], label: "catalog.preferences.mark.comma")
        try expect(app.popUpButtons["settings-dateFormat"], label: "catalog.preferences.date.day-first")
        try expect(app.popUpButtons["settings-timeFormat"], label: "catalog.preferences.time.12h")
        XCTAssertTrue((app.buttons["settings-timezone"].value as? String)?.contains("Asia/Tokyo") == true)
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
}
