import XCTest

final class OnboardingUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func environment(_ key: String) throws -> String {
        try XCTUnwrap(ProcessInfo.processInfo.environment[key], "Run scripts/tests/test-native-onboarding.")
    }

    @MainActor private func start() throws -> XCUIApplication {
        let app = XCUIApplication(url: URL(filePath: try environment("NATIVE_OVERVIEW_QA_APP")))
        NSLog("NESTWORTH_QA_LAUNCH_READY")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 25))
        return app
    }

    @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) throws {
        let output = URL(filePath: try environment("NATIVE_OVERVIEW_QA_RUN"))
            .appending(path: "screenshots").appending(path: name + ".png")
        try app.windows.firstMatch.screenshot().pngRepresentation.write(to: output, options: .atomic)
    }

    @MainActor private func chooseTimeZone(_ id: String, in app: XCUIApplication) {
        let timezone = app.buttons["onboarding-timezone"]
        XCTAssertTrue(timezone.exists)
        XCTAssertNotNil(timezone.value as? String)
        timezone.click()
        let search = app.searchFields["onboarding-timezone-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let city = String(id.split(separator: "/").last ?? "")
        search.click()
        search.typeText(city)
        XCTAssertEqual(search.value as? String, city, app.debugDescription)
        let zone = app.buttons["onboarding-timezone-row-" + id]
        XCTAssertTrue(zone.waitForExistence(timeout: 5), app.debugDescription)
        zone.click()
        app.buttons["onboarding-timezone-choose"].click()
        XCTAssertTrue((timezone.value as? String)?.contains(id) == true)
    }

    @MainActor private func assertOverview(_ app: XCUIApplication, summary: String) {
        let overview = app.buttons["sidebar-overview"]
        XCTAssertTrue(overview.waitForExistence(timeout: 12))
        XCTAssertTrue(overview.isSelected)
        XCTAssertFalse(element(app, "onboarding-welcome").exists)
        XCTAssertTrue(element(app, summary).waitForExistence(timeout: 12))
    }

    @MainActor func testCreateThenOpenOverview() throws {
        let app = try start()
        defer { app.terminate() }
        let create = app.buttons["onboarding-create"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["onboarding-restore"].exists)
        try capture(app, "01-welcome-en-light")
        create.click()

        let household = app.textFields["onboarding-household"]
        let member = app.textFields["onboarding-member-0"]
        let submit = app.buttons["onboarding-submit"]
        XCTAssertTrue(household.waitForExistence(timeout: 6))
        XCTAssertTrue(element(app, "onboarding-currency").exists)
        XCTAssertTrue(element(app, "onboarding-options").exists)
        app.typeText("   ")
        XCTAssertEqual(household.value as? String, "   ", "The creation form should focus the household field.")
        app.typeKey(.tab, modifierFlags: [])
        app.typeText("Synthetic Owner")
        XCTAssertEqual(member.value as? String, "Synthetic Owner", "Tab should move focus to the first member.")

        XCTAssertTrue(submit.isEnabled)
        submit.click()
        XCTAssertTrue(element(app, "onboarding-error").waitForExistence(timeout: 6))
        XCTAssertTrue(household.exists)
        XCTAssertFalse(app.buttons["sidebar-overview"].exists)
        try capture(app, "02-required-household")

        member.click()
        app.typeKey(.tab, modifierFlags: [.shift])
        app.typeKey("a", modifierFlags: [.command])
        app.typeText("  Synthetic Onboarding QA  ")
        XCTAssertEqual(household.value as? String, "  Synthetic Onboarding QA  ")
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey("a", modifierFlags: [.command])
        app.typeKey(.delete, modifierFlags: [])
        submit.click()
        XCTAssertTrue(element(app, "onboarding-error").waitForExistence(timeout: 6))
        app.typeText("Synthetic Owner")
        XCTAssertEqual(member.value as? String, "Synthetic Owner", "Missing member validation should restore member focus.")
        XCTAssertTrue(submit.isEnabled)
        try capture(app, "03-create-form")
        submit.click()
        assertOverview(app, summary: "overview-empty")
        try capture(app, "04-created-overview")
    }

    @MainActor func testCreatedLedgerReopens() throws {
        let app = try start()
        defer { app.terminate() }
        assertOverview(app, summary: "overview-empty")
        try capture(app, "05-reopened-overview")
    }

    @MainActor func testCreateWithLedgerTimeZone() throws {
        let app = try start()
        defer { app.terminate() }
        let create = app.buttons["onboarding-create"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.click()
        let household = app.textFields["onboarding-household"]
        XCTAssertTrue(household.waitForExistence(timeout: 6))
        household.click()
        household.typeText("Synthetic Onboarding QA")
        let owner = app.textFields["onboarding-member-0"]
        owner.click()
        owner.typeText("Synthetic Owner")
        let submit = app.buttons["onboarding-submit"]
        let day = app.staticTexts["onboarding-history-date"]
        chooseTimeZone("Pacific/Kiritimati", in: app)
        let eastToday = day.label
        chooseTimeZone("Pacific/Honolulu", in: app)
        XCTAssertNotEqual(day.label, eastToday)
        chooseTimeZone("Pacific/Kiritimati", in: app)
        XCTAssertEqual(day.label, eastToday)
        app.buttons["onboarding-choose-start-date"].click()
        chooseTimeZone("Pacific/Honolulu", in: app)
        let future = element(app, "onboarding-history-future")
        XCTAssertTrue(future.waitForExistence(timeout: 5))
        XCTAssertTrue(future.label.contains(eastToday))
        XCTAssertFalse(submit.isEnabled)
        app.buttons["onboarding-use-today"].click()
        XCTAssertFalse(future.exists)
        XCTAssertTrue(submit.isEnabled)
        chooseTimeZone("Asia/Singapore", in: app)
        XCTAssertTrue(day.exists)
        app.buttons["onboarding-choose-start-date"].click()
        submit.click()
        assertOverview(app, summary: "overview-empty")
    }

    @MainActor func testReopenWithReadOnlyLedgerTimeZone() throws {
        let app = try start()
        defer { app.terminate() }
        assertOverview(app, summary: "overview-empty")
        app.buttons["sidebar-settings"].click()
        let timezone = app.staticTexts["settings-timezone"]
        XCTAssertTrue(timezone.waitForExistence(timeout: 8))
        XCTAssertEqual(timezone.label, "Asia/Singapore")
        XCTAssertFalse(app.buttons["settings-timezone"].exists)
    }

    @MainActor func testUnreadableLedgerShowsStartupError() throws {
        let app = try start()
        defer { app.terminate() }
        XCTAssertTrue(element(app, "overview-error-title").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["onboarding-create"].exists)
        XCTAssertFalse(app.buttons["onboarding-restore"].exists)
        try capture(app, "06-invalid-database")
    }

    @MainActor private func openRecoveryPreview(_ app: XCUIApplication) throws {
        let restore = app.buttons["onboarding-restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        restore.click()
        app.typeKey("g", modifierFlags: [.command, .shift])
        let path = app.textFields["PathTextField"]
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        app.typeKey("a", modifierFlags: [.command])
        app.typeText(try environment("NATIVE_ONBOARDING_QA_ARCHIVE"))
        app.typeKey(.return, modifierFlags: [])
        let review = app.buttons["OKButton"]
        XCTAssertTrue(review.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        review.click()
        let confirm = app.buttons["settings-restore-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(confirm.isEnabled, "Restore starts with both confirmation gates closed.")
        let household = NSPredicate(format: "label CONTAINS %@", "Synthetic native overview QA · CNY")
        XCTAssertTrue(app.descendants(matching: .any).matching(household).firstMatch.exists)
    }

    @MainActor func testRecoveryPreviewAndCancel() throws {
        let app = try start()
        defer { app.terminate() }
        try openRecoveryPreview(app)
        try capture(app, "07-restore-preview")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["settings-restore-confirm"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["onboarding-restore"].wait(for: \.isEnabled, toEqual: true, timeout: 4))
        try capture(app, "08-restore-cancelled")
    }

    @MainActor func testRestoreBackupAndOpenOverview() throws {
        let app = try start()
        defer { app.terminate() }
        try openRecoveryPreview(app)
        let confirm = app.buttons["settings-restore-confirm"]
        app.checkBoxes["settings-restore-ack"].click()
        XCTAssertFalse(confirm.isEnabled, "Acknowledgment alone must keep restore disabled.")
        let word = app.textFields["settings-restore-word"]
        word.click()
        word.typeText("RESTORE")
        XCTAssertTrue(confirm.isEnabled)
        try capture(app, "09-restore-confirm")
        confirm.click()
        assertOverview(app, summary: "net-worth")
        let worth = element(app, "net-worth")
        XCTAssertTrue([worth.label, worth.value as? String ?? ""].joined(separator: " ").contains("CN¥115"))
        try capture(app, "10-restored-overview")
    }

    @MainActor func testWelcomeLocalized() throws {
        let app = try start()
        defer { app.terminate() }
        let locale = try environment("NATIVE_ONBOARDING_QA_LOCALE")
        let bundle = try XCTUnwrap(Bundle(url: URL(filePath: try environment("NATIVE_OVERVIEW_QA_APP"))))
        let resources = try XCTUnwrap(bundle.resourceURL)
        let strings = try XCTUnwrap(Bundle(url: resources.appending(path: locale + ".lproj")))
        for (id, key) in [("onboarding-create", "onboardingCreate"), ("onboarding-restore", "onboardingRestore")] {
            let button = app.buttons[id]
            let label = strings.localizedString(forKey: key, value: nil, table: nil)
            XCTAssertNotEqual(label, key)
            XCTAssertTrue(button.waitForExistence(timeout: 8))
            XCTAssertEqual(button.label, label)
            XCTAssertTrue(button.isHittable)
        }
        if locale.hasPrefix("zh-") {
            XCTAssertLessThanOrEqual(app.windows.firstMatch.frame.width, 500)
        }
        try capture(app, "welcome-" + locale)
        app.buttons["onboarding-create"].click()
        XCTAssertTrue(app.textFields["onboarding-household"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["onboarding-member-0"].exists)
        XCTAssertTrue(app.buttons["onboarding-submit"].isHittable)
        try capture(app, "create-" + locale)
    }
}
