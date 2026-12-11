import XCTest

final class DirectoryUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func runDirectory() throws -> URL {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_RUN"])
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    @MainActor private func openDirectory() throws -> XCUIApplication {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_APP"])
        let app = XCUIApplication(url: URL(filePath: path))
        NSLog("NESTSALDO_QA_LAUNCH_READY")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 25))
        let button = app.buttons["sidebar-directory"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.click()
        return app
    }

    // Resolve the actual labels from the installed app so the same scenarios
    // can use different appearance and language on the second launch.
    private func labels(_ key: String) throws -> [String] {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_APP"])
        let resources = try XCTUnwrap(Bundle(url: URL(filePath: path))?.resourceURL)
        let fullKey = "catalog.directory." + key
        return try ["en", "zh-Hans", "zh-Hant", "ja"].map { language in
            let bundle = try XCTUnwrap(Bundle(url: resources.appending(path: language + ".lproj")))
            let label = bundle.localizedString(forKey: fullKey, value: nil, table: nil)
            XCTAssertNotEqual(label, fullKey)
            return label
        }
    }

    @MainActor private func pickKind(_ kind: String, in app: XCUIApplication) throws {
        let picker = app.descendants(matching: .any).matching(identifier: "directory-kind").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        let segment = picker.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", try labels("kind." + kind))).firstMatch
        XCTAssertTrue(segment.waitForExistence(timeout: 5), picker.debugDescription)
        segment.click()
        XCTAssertTrue(app.buttons["directory-add"].waitForExistence(timeout: 6))
    }

    @MainActor private func row(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'directory-row-' AND (label CONTAINS %@ OR value CONTAINS %@)", name, name)).firstMatch
    }

    @MainActor private func select(_ name: String, in app: XCUIApplication) {
        if app.descendants(matching: .any)["directory-detail-overlay"].firstMatch.exists {
            closeDetail(in: app)
        }
        let item = row(name, in: app)
        XCTAssertTrue(item.waitForExistence(timeout: 6), "Missing directory row \(name)")
        item.click()
        XCTAssertTrue(app.buttons["directory-detail-edit"].waitForExistence(timeout: 6))
    }

    @MainActor private func closeDetail(in app: XCUIApplication) {
        let close = app.buttons["directory-detail-close"]
        if close.exists { close.click() } else { app.buttons["directory-back"].click() }
    }

    @MainActor private func replace(_ input: XCUIElement, with value: String) {
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.click()
        input.typeKey("a", modifierFlags: .command)
        if value.isEmpty { input.typeKey(.delete, modifierFlags: []) } else { input.typeText(value) }
    }

    @MainActor private func chooseIcon(_ icon: String, in app: XCUIApplication) {
        app.buttons["directory-icon"].click()
        let search = app.textFields["directory-icon-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText(icon)
        let choice = app.buttons["directory-icon-" + icon]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.click()
    }

    @MainActor private func capture(_ app: XCUIApplication, as name: String) throws {
        if ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_SKIP_SCREENSHOTS"] == "1" { return }
        let output = try runDirectory().appending(path: "screenshots").appending(path: name + ".png")
        try app.windows.firstMatch.screenshot().pngRepresentation.write(to: output, options: .atomic)
    }

    @MainActor private func edit(_ kind: String, base: String, icon: String, in app: XCUIApplication) throws {
        let name = "\(base) \(kind)"
        try pickKind(kind, in: app)
        app.buttons["directory-add"].click()
        let field = app.textFields["directory-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        if kind == "member" {
            app.buttons["directory-save"].click()
            XCTAssertTrue(app.descendants(matching: .any)["directory-editor-error"].waitForExistence(timeout: 5))
            try capture(app, as: "directory-name-validation")
        }
        if kind == "institution" {
            let type = app.popUpButtons["directory-institution-type"]
            XCTAssertTrue(type.exists)
            type.click()
            let choice = app.menuItems.matching(NSPredicate(format: "label IN %@ OR title IN %@", try labels("type.brokerage"), try labels("type.brokerage"))).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.click()
        }
        replace(field, with: name)
        app.buttons["directory-save"].click()
        select(name, in: app)
        app.buttons["directory-detail-edit"].click()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, name)
        if kind == "institution" { XCTAssertFalse(app.popUpButtons["directory-institution-type"].exists) }
        replace(field, with: name + " revised")
        chooseIcon(icon, in: app)
        app.buttons["directory-save"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["directory-detail-edit"].waitForExistence(timeout: 8))
        select(name + " revised", in: app)
    }

    @MainActor private func confirmArchive(in app: XCUIApplication) {
        app.buttons["directory-detail-archive-restore"].click()
        let confirmation = app.buttons["directory-confirm-archive"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.click()
    }

    @MainActor private func detail(in app: XCUIApplication) -> XCUIElement {
        let identifiers = ["directory-detail-pane", "directory-detail-overlay"]
        return app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", identifiers)).firstMatch
    }

    @MainActor private func archiveAction(_ state: String, in detail: XCUIElement) throws -> XCUIElement {
        detail.buttons.matching(NSPredicate(format: "identifier == %@ AND label IN %@",
                                           "directory-detail-archive-restore", try labels(state))).firstMatch
    }

    @MainActor private func archivedBadge(in detail: XCUIElement) throws -> XCUIElement {
        detail.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", try labels("archived"))).firstMatch
    }

    @MainActor func testDirectoryRestoresMemberInCurrentDetail() throws {
        let app = try openDirectory()
        defer { app.terminate() }
        let member = try caseName() + " restore member"

        let add = app.buttons["directory-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        add.click()
        replace(app.textFields["directory-name"], with: member)
        app.buttons["directory-save"].click()
        select(member, in: app)
        confirmArchive(in: app)
        let showArchived = app.checkBoxes["directory-show-archived"]
        XCTAssertTrue(showArchived.waitForExistence(timeout: 6))
        XCTAssertTrue(row(member, in: app).waitForNonExistence(timeout: 6))
        showArchived.click()
        select(member, in: app)

        let currentDetail = detail(in: app)
        let name = currentDetail.staticTexts[member]
        let badge = try archivedBadge(in: currentDetail)
        let restore = try archiveAction("restore", in: currentDetail)
        XCTAssertTrue(name.exists)
        XCTAssertTrue(badge.exists)
        XCTAssertTrue(restore.exists)
        try capture(app, as: "directory-before-restore")
        restore.click()

        let archive = try archiveAction("archive", in: currentDetail)
        XCTAssertTrue(archive.waitForExistence(timeout: 8), "The same detail must show Archive after restoring \(member)")
        XCTAssertTrue(name.exists)
        XCTAssertFalse(badge.exists)
        XCTAssertFalse(restore.exists)
        try capture(app, as: "directory-after-restore")
        archive.click()
        let confirm = app.buttons["directory-confirm-archive"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))

        if app.descendants(matching: .any)["directory-detail-overlay"].firstMatch.exists {
            closeDetail(in: app)
        }
        XCTAssertTrue(showArchived.waitForExistence(timeout: 6))
        showArchived.click()
        select(member, in: app)
        XCTAssertTrue(archive.waitForExistence(timeout: 6))
        XCTAssertFalse(badge.exists)
    }

    @MainActor func testDirectoryReopensRestoredMember() throws {
        let app = try openDirectory()
        defer { app.terminate() }
        let member = try caseName() + " restore member"
        let showArchived = app.checkBoxes["directory-show-archived"]
        XCTAssertTrue(showArchived.waitForExistence(timeout: 6))
        let filterValue = showArchived.value
        XCTAssertEqual((filterValue as? NSNumber)?.intValue ?? Int(filterValue as? String ?? ""), 0)
        select(member, in: app)
        let currentDetail = detail(in: app)
        XCTAssertTrue(currentDetail.staticTexts[member].exists)
        XCTAssertTrue(try archiveAction("archive", in: currentDetail).exists)
        XCTAssertFalse(try archivedBadge(in: currentDetail).exists)
        try capture(app, as: "directory-reopened-restored-member")
    }

    @MainActor func testDirectoryEditsAndArchive() throws {
        let app = try openDirectory()
        defer { app.terminate() }
        let base = try caseName()
        try edit("member", base: base, icon: "home", in: app)
        select("Synthetic owner", in: app)
        app.buttons["directory-detail-archive-restore"].click()
        XCTAssertTrue(app.buttons["directory-confirm-archive"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(app.descendants(matching: .any)["directory-action-error"].exists)
        confirmArchive(in: app)
        let error = app.descendants(matching: .any)["directory-action-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 6))
        let message = [error.label, error.value as? String ?? ""].joined(separator: " ")
        XCTAssertTrue(try labels("ownerConflict").contains { message.contains($0) })
        try capture(app, as: "directory-referenced-owner")
        if app.descendants(matching: .any)["directory-detail-overlay"].firstMatch.exists {
            closeDetail(in: app)
        }
        XCTAssertTrue(row("Synthetic owner", in: app).exists)

        let member = base + " member revised"
        select(member, in: app)
        app.buttons["sidebar-overview"].click()
        app.buttons["navigation-back"].click()
        let archive = app.buttons["directory-detail-archive-restore"]
        XCTAssertTrue(archive.waitForExistence(timeout: 6))
        archive.click()
        app.buttons["directory-confirm-archive"].click()
        XCTAssertTrue(app.buttons["directory-add"].waitForExistence(timeout: 6))
        XCTAssertTrue(row(member, in: app).waitForNonExistence(timeout: 6))
        app.checkBoxes["directory-show-archived"].click()
        select(member, in: app)
        app.buttons["directory-detail-archive-restore"].click()
        let restored = try archiveAction("archive", in: detail(in: app))
        XCTAssertTrue(restored.waitForExistence(timeout: 8))
        if app.descendants(matching: .any)["directory-detail-overlay"].firstMatch.exists {
            closeDetail(in: app)
        }
        app.checkBoxes["directory-show-archived"].click()
        select(member, in: app)
        let search = app.textFields["directory-search"]
        replace(search, with: "zzzz no matching synthetic entry")
        let clear = app.buttons.matching(NSPredicate(format: "label IN %@", try labels("clearSearch"))).firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.click()
        select(member, in: app)

        try edit("institution", base: base, icon: "bank", in: app)
        select("Bank B", in: app)
        XCTAssertTrue(app.staticTexts["Savings"].firstMatch.waitForExistence(timeout: 6))
        app.buttons["sidebar-overview"].click()
        app.buttons["navigation-back"].click()
        XCTAssertTrue(app.staticTexts["Savings"].firstMatch.waitForExistence(timeout: 6))
        try capture(app, as: "directory-institution-accounts")
        closeDetail(in: app)
        try edit("group", base: base, icon: "gem", in: app)
        try capture(app, as: "directory-groups")
        select(base + " group revised", in: app)
        app.buttons["sidebar-overview"].click()
        app.buttons["navigation-back"].click()
        XCTAssertTrue(app.buttons["directory-detail-edit"].waitForExistence(timeout: 6))
    }

    @MainActor func testDirectoryReopensSavedEntries() throws {
        let app = try openDirectory()
        defer { app.terminate() }
        let base = try caseName()
        for (kind, icon) in [("member", "home"), ("institution", "bank"), ("group", "gem")] {
            try pickKind(kind, in: app)
            let name = "\(base) \(kind) revised"
            select(name, in: app)
            app.buttons["directory-detail-edit"].click()
            let field = app.textFields["directory-name"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertEqual(field.value as? String, name)
            let savedIcon = try XCTUnwrap(app.buttons["directory-icon"].value as? String)
            XCTAssertTrue(try labels("icon." + icon).contains(savedIcon), savedIcon)
            if kind == "group" { try capture(app, as: "directory-reopened-group") }
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        }
    }

    private func caseName() throws -> String {
        "QA " + (try runDirectory().lastPathComponent.suffix(8))
    }
}
