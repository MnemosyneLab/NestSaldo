import AppKit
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
        NSLog("NESTSALDO_QA_LAUNCH_READY")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 25))
        return app
    }

    @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func displayedText(_ element: XCUIElement) -> String {
        // SwiftUI may expose static text as AXValue rather than AXTitle.
        if let value = element.value as? String, !value.isEmpty { return value }
        return element.label
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) throws {
        if ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_SKIP_SCREENSHOTS"] == "1" { return }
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
        pasteFixtureText(city, into: search, in: app)
        let zone = app.buttons["onboarding-timezone-row-" + id]
        XCTAssertTrue(zone.waitForExistence(timeout: 5), id)
        zone.click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue((timezone.value as? String)?.contains(id) == true)
    }

    @MainActor private func pasteFixtureText(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
        // Pasting makes the fixture independent of the current input method.
        field.click()
        let pasteboard = NSPasteboard.general
        let previous = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        pasteboard.clearContents()
        let pasted = pasteboard.setString(text, forType: .string)
        let fixtureChangeCount = pasteboard.changeCount
        defer {
            if pasteboard.changeCount == fixtureChangeCount {
                pasteboard.clearContents()
                if !previous.isEmpty { pasteboard.writeObjects(previous) }
            }
        }
        XCTAssertTrue(pasted)
        app.typeKey("v", modifierFlags: [.command])
        XCTAssertEqual(field.value as? String, text)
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
        XCTAssertTrue(element(app, "onboarding-add-member").exists)
        XCTAssertTrue(element(app, "onboarding-history-date").exists)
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
        app.typeText("  Synthetic Onboarding QA ")
        // Insert the second space without triggering macOS's double-space substitution.
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.space, modifierFlags: [])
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
        app.activate()
        let create = app.buttons["onboarding-create"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.click()
        let household = app.textFields["onboarding-household"]
        XCTAssertTrue(household.waitForExistence(timeout: 6))
        pasteFixtureText("Synthetic Timezone QA", into: household, in: app)
        let owner = app.textFields["onboarding-member-0"]
        pasteFixtureText("Synthetic Owner", into: owner, in: app)
        NSLog("TIMEZONE_QA opened creation form and entered the synthetic household")
        let submit = app.buttons["onboarding-submit"]
        let day = element(app, "onboarding-history-date")
        chooseTimeZone("Pacific/Kiritimati", in: app)
        XCTAssertTrue(day.exists)
        let eastToday = displayedText(day)
        XCTAssertFalse(eastToday.isEmpty)
        chooseTimeZone("Pacific/Honolulu", in: app)
        XCTAssertTrue(day.exists)
        let westToday = displayedText(day)
        XCTAssertFalse(westToday.isEmpty)
        XCTAssertNotEqual(westToday, eastToday)
        NSLog("TIMEZONE_QA default date followed the selected time zone from %@ to %@", eastToday, westToday)
        chooseTimeZone("Pacific/Kiritimati", in: app)
        XCTAssertEqual(displayedText(day), eastToday)
        day.click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element(app, "onboarding-use-today").exists)
        chooseTimeZone("Pacific/Honolulu", in: app)
        let future = element(app, "onboarding-history-future")
        XCTAssertTrue(future.waitForExistence(timeout: 5))
        XCTAssertTrue(displayedText(future).contains(eastToday))
        XCTAssertFalse(submit.isEnabled)
        NSLog("TIMEZONE_QA manual date retained and future submission blocked")
        element(app, "onboarding-use-today").click()
        XCTAssertFalse(future.exists)
        XCTAssertTrue(submit.isEnabled)
        chooseTimeZone("Asia/Singapore", in: app)
        XCTAssertTrue(day.exists)
        submit.click()
        assertOverview(app, summary: "overview-empty")
        NSLog("TIMEZONE_QA Singapore ledger created and opened")
    }

    @MainActor func testReopenWithReadOnlyLedgerTimeZone() throws {
        let app = try start()
        defer { app.terminate() }
        app.activate()
        assertOverview(app, summary: "overview-empty")
        app.buttons["sidebar-settings"].click()
        let timezone = app.staticTexts["settings-timezone"]
        XCTAssertTrue(timezone.waitForExistence(timeout: 8))
        XCTAssertEqual(displayedText(timezone), "Asia/Singapore")
        XCTAssertFalse(app.buttons["settings-timezone"].exists)
        XCTAssertFalse(app.popUpButtons["settings-timezone"].exists)
        NSLog("TIMEZONE_QA reopened ledger shows read-only Asia/Singapore in Settings")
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
        XCTAssertTrue([worth.label, worth.value as? String ?? ""].joined(separator: " ").contains("CN¥\u{00A0}115.00"))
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
