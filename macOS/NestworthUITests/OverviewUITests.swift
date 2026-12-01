import XCTest

final class OverviewUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private struct Evidence: Decodable {
        struct Overview: Decodable {
            struct Dates: Decodable { let oldest: String }
            struct Composition: Decodable {
                struct Path: Decodable {
                    let accountName: String
                    let accountId: String
                    let institutionName: String
                    let assetClass: String
                    let amount: String
                }
                let paths: [Path]
                let missingCount: Int
                let zeroCount: Int
            }
            let assets: String
            let liabilities: String
            let netWorth: String
            let complete: Bool
            let valuationReadDate: String
            let priceReferenceDates: Dates
            let fxReferenceDates: Dates
            let assetComposition: Composition
        }
        struct Trend: Decodable {
            struct Point: Decodable {
                let complete: Bool
            }
            let points: [Point]
        }
        let overview: Overview
        let trend: Trend
    }

    private func directory() throws -> URL {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_RUN"],
                                 "Set TEST_RUNNER_NATIVE_OVERVIEW_QA_RUN for xcodebuild.")
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    private func reference(_ scenario: String) throws -> Evidence {
        let file = try directory().appending(path: scenario + ".json")
        return try JSONDecoder().decode(Evidence.self, from: Data(contentsOf: file))
    }

    @MainActor
    private func runningApp() throws -> XCUIApplication {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_APP"],
                                 "Start the app with scripts/test-native-overview.")
        let app = XCUIApplication(url: URL(filePath: path))
        NSLog("NESTWORTH_QA_LAUNCH_READY")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 25), "QA window was not presented")
        return app
    }

    @MainActor
    private func label(_ app: XCUIApplication, _ id: String, contains text: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        let element = app.descendants(matching: .any).matching(identifier: id).firstMatch
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: 10), "\(id) missing. \(app.windows.firstMatch.debugDescription)", file: file, line: line)
        let content = [element.label, element.value as? String ?? ""].joined(separator: " ")
        XCTAssertTrue(content.contains(text), content, file: file, line: line)
    }

    private func assertCapturedWindow() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_CAPTURE"])
        let captured = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: path)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [captured], timeout: 10), .completed)
        let data = try Data(contentsOf: URL(filePath: path))
        XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
    }

    @MainActor
    private func assertTrendDays(_ app: XCUIApplication, match trend: Evidence.Trend,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let chart = app.descendants(matching: .any).matching(identifier: "net-worth-chart").firstMatch
        XCTAssertEqual(chart.children(matching: .other).count, trend.points.filter(\.complete).count,
                       file: file, line: line)
    }

    @MainActor
    func testCompleteLightMatchesGoReadback() async throws {
        let evidence = try reference("complete")
        let app = try runningApp()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar-overview"].exists)
        let result = evidence.overview
        XCTAssertTrue(result.complete)
        XCTAssertEqual([result.assets, result.liabilities, result.netWorth], ["120", "5", "115"])
        label(app, "net-worth", contains: "CN¥" + result.netWorth)
        label(app, "assets", contains: "CN¥" + result.assets)
        label(app, "liabilities", contains: "CN¥" + result.liabilities)
        label(app, "data-completeness", contains: "Complete")
        label(app, "valuation-date", contains: result.valuationReadDate)
        label(app, "price-date", contains: result.priceReferenceDates.oldest)
        label(app, "fx-date", contains: result.fxReferenceDates.oldest)
        XCTAssertEqual(Set(result.assetComposition.paths.map(\.accountId)).count, 2)
        XCTAssertEqual(result.assetComposition.paths.map(\.amount), ["60", "40", "20"])
        for path in result.assetComposition.paths {
            XCTAssertEqual(path.accountName, "Savings")
            let id = "composition-\(path.accountId)-\(path.assetClass)"
            label(app, id, contains: "\(path.institutionName) · Savings")
            label(app, id, contains: "CN¥" + path.amount)
        }
        label(app, "trend-caption", contains: "Daily values in CNY")
        assertTrendDays(app, match: evidence.trend)
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, 800)
        try assertCapturedWindow()
    }

    @MainActor
    func testNarrowDark() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "net-worth", contains: "CN¥115")
        label(app, "data-completeness", contains: "Complete")
        XCTAssertLessThan(app.windows.firstMatch.frame.width, 560)
        try assertCapturedWindow()

        let window = app.windows.firstMatch
        let toggle = app.buttons["sidebar-toggle"]
        let overview = app.buttons["sidebar-overview"]
        let accounts = app.buttons["sidebar-accounts"]
        let trend = app.descendants(matching: .any).matching(identifier: "net-worth-chart").firstMatch
        let chartFrame = trend.frame
        XCTAssertGreaterThan(chartFrame.width, 0)

        func assertRail(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(toggle.label, "Expand Sidebar", file: file, line: line)
            XCTAssertTrue(overview.isHittable, file: file, line: line)
            XCTAssertLessThanOrEqual(overview.frame.width, 64, file: file, line: line)
        }

        func assertChartLayout(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(trend.frame.minX, chartFrame.minX, accuracy: 1, file: file, line: line)
            XCTAssertEqual(trend.frame.width, chartFrame.width, accuracy: 1, file: file, line: line)
        }

        assertRail()
        toggle.click()
        XCTAssertEqual(toggle.label, "Collapse Sidebar")
        XCTAssertGreaterThan(overview.frame.width, 160)
        assertChartLayout()

        window.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).click()
        assertRail()
        assertChartLayout()

        toggle.click()
        XCTAssertGreaterThan(overview.frame.width, 160)
        window.typeKey(.escape, modifierFlags: [])
        assertRail()
        assertChartLayout()

        toggle.click()
        XCTAssertGreaterThan(overview.frame.width, 160)
        overview.click()
        assertRail()
        label(app, "net-worth", contains: "CN¥115")

        toggle.click()
        XCTAssertGreaterThan(accounts.frame.width, 160)
        accounts.click()
        assertRail()
        label(app, "page-placeholder", contains: "Accounts is not implemented yet.")
        overview.click()
        label(app, "net-worth", contains: "CN¥115")
    }

    @MainActor
    func testSidebarResizeClearsOverlayAndKeepsNavigationScrollable() async throws {
        let app = try runningApp()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let toggle = app.buttons["sidebar-toggle"]
        let overview = app.buttons["sidebar-overview"]
        let initialWidth = window.frame.width
        XCTAssertLessThan(initialWidth, 560)
        toggle.click()
        XCTAssertGreaterThan(overview.frame.width, 160)

        let rightEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -2, dy: 0))
        let wider = rightEdge.withOffset(CGVector(dx: 760 - initialWidth, dy: 0))
        rightEdge.click(forDuration: 0.1, thenDragTo: wider)
        XCTAssertGreaterThan(window.frame.width, 680)

        let narrower = rightEdge.withOffset(CGVector(dx: initialWidth - window.frame.width, dy: 0))
        rightEdge.click(forDuration: 0.1, thenDragTo: narrower)
        XCTAssertLessThan(window.frame.width, 560)
        XCTAssertEqual(toggle.label, "Expand Sidebar")
        XCTAssertLessThanOrEqual(overview.frame.width, 64)

        let bottomEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
            .withOffset(CGVector(dx: 0, dy: -2))
        let shorter = bottomEdge.withOffset(CGVector(dx: 0, dy: 490 - window.frame.height))
        bottomEdge.click(forDuration: 0.1, thenDragTo: shorter)
        XCTAssertLessThan(window.frame.height, 540)

        toggle.click()
        let navigation = app.descendants(matching: .any).matching(identifier: "sidebar-navigation").firstMatch
        let settings = app.buttons["sidebar-settings"]
        let appearance = app.buttons["sidebar-appearance"]
        XCTAssertTrue(appearance.isHittable)
        let appearanceY = appearance.frame.midY
        XCTAssertTrue(navigation.exists)
        XCTAssertFalse(settings.isHittable)

        navigation.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .scroll(byDeltaX: 0, deltaY: -600)
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(appearance.isHittable)
        XCTAssertEqual(appearance.frame.midY, appearanceY, accuracy: 1)
        settings.click()
        XCTAssertEqual(toggle.label, "Expand Sidebar")
        label(app, "page-placeholder", contains: "Settings is not implemented yet.")
    }

    @MainActor
    func testPartialDisplaysKnownAmountsAndTrendGap() async throws {
        let evidence = try reference("partial")
        let app = try runningApp()
        defer { app.terminate() }
        let result = evidence.overview
        XCTAssertFalse(result.complete)
        XCTAssertEqual(result.assetComposition.missingCount, 2)
        XCTAssertEqual(result.assetComposition.zeroCount, 1)
        label(app, "assets", contains: "CN¥" + result.assets)
        label(app, "assets-qualifier", contains: "Known amount")
        label(app, "liabilities", contains: "CN¥" + result.liabilities)
        label(app, "net-worth", contains: "CN¥" + result.netWorth)
        label(app, "net-worth-qualifier", contains: "Known amount")
        label(app, "data-completeness", contains: "Partial")
        label(app, "missing-values", contains: "2 values missing")
        label(app, "valuation-date", contains: result.valuationReadDate)
        label(app, "price-date", contains: result.priceReferenceDates.oldest)
        label(app, "fx-date", contains: result.fxReferenceDates.oldest)
        label(app, "trend-caption", contains: "Gaps")
        assertTrendDays(app, match: evidence.trend)
        label(app, "composition-coverage", contains: "1 zero value · 2 missing asset values")
        try assertCapturedWindow()
    }

    @MainActor
    func testEmptyLedger() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-empty", contains: "Your ledger is empty")
        XCTAssertFalse(app.staticTexts["net-worth"].exists)
    }

    @MainActor
    func testSidebarCollapseKeepsNavigationAndLedger() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "net-worth", contains: "CN¥115")

        let toggle = app.buttons["sidebar-toggle"]
        let overview = app.buttons["sidebar-overview"]
        let accounts = app.buttons["sidebar-accounts"]
        let settings = app.buttons["sidebar-settings"]
        let appearance = app.buttons["sidebar-appearance"]
        let language = app.descendants(matching: .any).matching(identifier: "sidebar-language").firstMatch
        if toggle.label == "Expand Sidebar" { toggle.click() }
        XCTAssertEqual(toggle.label, "Collapse Sidebar")
        let expandedWidth = overview.frame.width
        let overviewAmount = app.descendants(matching: .any).matching(identifier: "net-worth").firstMatch
        let expandedAmountPosition = overviewAmount.frame.minX
        XCTAssertGreaterThan(expandedWidth, 160)

        toggle.click()
        XCTAssertEqual(toggle.label, "Expand Sidebar")
        XCTAssertGreaterThan(overview.frame.width, 0)
        XCTAssertLessThan(overview.frame.width, 64)
        XCTAssertLessThan(overviewAmount.frame.minX, expandedAmountPosition)
        XCTAssertEqual(accounts.label, "Accounts")
        XCTAssertTrue(settings.isHittable)
        XCTAssertTrue(appearance.isHittable)
        XCTAssertTrue(language.isHittable)
        XCTAssertEqual(language.label, "Language")
        XCTAssertEqual(language.value as? String, "English")
        XCTAssertLessThan(settings.frame.midY, language.frame.midY)
        XCTAssertLessThan(language.frame.midY, appearance.frame.midY)

        appearance.click()
        XCTAssertEqual(appearance.value as? String, "Dark")
        label(app, "net-worth", contains: "CN¥115")

        accounts.click()
        label(app, "page-placeholder", contains: "Accounts is not implemented yet.")
        XCTAssertFalse(overviewAmount.exists)
        overview.click()
        label(app, "net-worth", contains: "CN¥115")
        XCTAssertEqual(language.label, "Language")

        toggle.click()
        XCTAssertEqual(toggle.label, "Collapse Sidebar")
        XCTAssertEqual(overview.frame.width, expandedWidth, accuracy: 1)
    }

    @MainActor
    func testUnconfiguredLaunchUsesOverviewRoute() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-unconfigured", contains: "No ledger selected")
        app.buttons["sidebar-settings"].click()
        label(app, "page-placeholder", contains: "Settings is not implemented yet.")
        app.buttons["sidebar-overview"].click()
        label(app, "overview-unconfigured", contains: "No ledger selected")
    }

    @MainActor
    func testComponentPreviewWorksWithoutLedger() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-unconfigured", contains: "No ledger selected")

        let preview = app.buttons["sidebar-componentPreview"]
        let settings = app.buttons["sidebar-settings"]
        XCTAssertTrue(preview.exists)
        XCTAssertLessThan(preview.frame.maxY, settings.frame.minY)
        preview.click()
        XCTAssertEqual(app.windows.firstMatch.title, "Component Preview")

        let field = app.textFields["preview-name"]
        XCTAssertTrue(field.exists)
        field.click()
        field.typeText("Preview account")
        XCTAssertEqual(field.value as? String, "Preview account")

        let currency = app.descendants(matching: .any).matching(identifier: "preview-currency").firstMatch
        currency.click()
        let dollars = app.menuItems["USD"].firstMatch
        XCTAssertTrue(dollars.waitForExistence(timeout: 5))
        dollars.click()
        label(app, "preview-currency", contains: "USD")

        let disabled = app.buttons["preview-disabled"]
        XCTAssertTrue(disabled.exists)
        XCTAssertFalse(disabled.isEnabled)
        app.buttons["preview-show-alert"].click()
        let dismiss = app.buttons["OK"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        dismiss.click()

        app.buttons["preview-reset"].click()
        label(app, "preview-currency", contains: "CNY")
        XCTAssertNotEqual(field.value as? String, "Preview account")
    }

    @MainActor
    func testMissingLedgerThenRetryReadsRealFixture() async throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_RETRY_DATABASE"])
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-error-title", contains: "Couldn’t open the ledger")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        // The launcher can write the fixture directory; the XCTest runner has read-only access.
        NSLog("NESTWORTH_QA_RETRY_READY")
        let available = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: path)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 15), .completed)
        app.buttons["overview-retry"].click()
        label(app, "net-worth", contains: "CN¥115")
    }
}
