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
                                 "Start the app with scripts/tests/test-native-overview.")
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
    private func expandOverviewSection(_ app: XCUIApplication, _ id: String) {
        let scroller = app.scrollViews["overview-scroll"]
        let disclosure = app.disclosureTriangles[id]
        for _ in 0..<8 where !disclosure.isHittable {
            scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.78))
                .scroll(byDeltaX: 0, deltaY: -340)
        }
        XCTAssertTrue(disclosure.isHittable)
        disclosure.click()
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
        label(app, "trend-caption", contains: "Observed values in CNY")
        assertTrendDays(app, match: evidence.trend)
        XCTAssertEqual(Set(result.assetComposition.paths.map(\.accountId)).count, 2)
        XCTAssertEqual(result.assetComposition.paths.map(\.amount), ["60", "40", "20"])
        expandOverviewSection(app, "overview-allocation-toggle")
        expandOverviewSection(app, "overview-allocation-paths")
        for path in result.assetComposition.paths {
            XCTAssertEqual(path.accountName, "Savings")
            let id = "composition-\(path.accountId)-\(path.assetClass)"
            label(app, id, contains: path.institutionName)
            label(app, id, contains: path.accountName)
            label(app, id, contains: "CN¥" + path.amount)
        }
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
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForExistence(timeout: 8))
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

        // A tall QA window can end at the Dock. Resize from the top edge
        // so the Dock's activation region cannot intercept the drag.
        let topEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 1))
        let shorter = topEdge.withOffset(CGVector(dx: 0, dy: window.frame.height - 490))
        topEdge.click(forDuration: 0.1, thenDragTo: shorter)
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
        XCTAssertTrue(app.descendants(matching: .any)["settings-sections"].waitForExistence(timeout: 6))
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
        expandOverviewSection(app, "overview-allocation-toggle")
        label(app, "composition-coverage", contains: "1 zero value · 2 missing asset values")
        try assertCapturedWindow()
    }

    @MainActor
    func testEmptyLedger() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "onboarding-welcome", contains: "Welcome to Nestworth")
        XCTAssertFalse(app.staticTexts["net-worth"].exists)
    }

    @MainActor
    func testSidebarDragSelectsOnDropAndCancelsOutsideNavigation() throws {
        let app = try runningApp()
        defer { app.terminate() }
        let overview = app.buttons["sidebar-overview"]
        let accounts = app.buttons["sidebar-accounts"]
        let center = CGVector(dx: 0.5, dy: 0.5)
        let start = overview.coordinate(withNormalizedOffset: center)
        XCTAssertTrue(overview.wait(for: \.isSelected, toEqual: true, timeout: 5))

        NSLog("NESTWORTH_SIDEBAR_DRAG_BEGIN")
        start.click(forDuration: 0.15, thenDragTo: accounts.coordinate(withNormalizedOffset: center),
                    withVelocity: .slow, thenHoldForDuration: 1.0)
        NSLog("NESTWORTH_SIDEBAR_DRAG_END")
        XCTAssertTrue(accounts.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForExistence(timeout: 8))

        // Starting on an unselected row must not activate it when the drop is cancelled.
        let detail = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        start.click(forDuration: 0.15, thenDragTo: detail)
        XCTAssertTrue(accounts.isSelected)
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForExistence(timeout: 8))

        overview.click()
        XCTAssertTrue(overview.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForNonExistence(timeout: 5))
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
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForExistence(timeout: 8))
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
        label(app, "settings-unconfigured", contains: "No ledger selected")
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
    private func searchCatalog(_ app: XCUIApplication, for example: String) {
        let navigation = app.buttons["sidebar-componentPreview"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        navigation.click()

        let search = app.textFields["catalog-search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText(example)
    }

    @MainActor
    func testAccountCatalogReviewsExactInputAndRetriesWithoutLedger() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-unconfigured", contains: "No ledger selected")
        searchCatalog(app, for: "Account Form")

        let review = app.buttons["catalog-account-preview"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.click()
        label(app, "catalog-account-name-error", contains: "Required")
        let name = app.textFields["catalog-account-name"]
        name.click()
        name.typeText("Catalog Savings")

        app.buttons["catalog-account-entity"].click()
        let entitySearch = app.searchFields["catalog-account-entity-search"]
        XCTAssertTrue(entitySearch.waitForExistence(timeout: 5))
        entitySearch.typeText("Bank B")
        entitySearch.typeKey(.tab, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        label(app, "catalog-account-entity", contains: "Bank B · USD")

        let amount = app.textFields["catalog-account-amount"]
        amount.click()
        amount.typeText("1e3")
        review.click()
        label(app, "catalog-account-amount-error", contains: "Enter a decimal")
        amount.typeKey("a", modifierFlags: .command)
        amount.typeText("-12.34000001")

        app.buttons["catalog-account-date-range"].click()
        let apply = app.buttons["catalog-account-date-range-apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        apply.click()
        label(app, "catalog-account-date-range", contains: "2026-11-30")

        review.click()
        label(app, "catalog-account-exact", contains: "-12.34000001 CNY")
        app.buttons["catalog-account-cancel"].click()
        XCTAssertTrue(review.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(name.value as? String, "Catalog Savings")
        XCTAssertEqual(amount.value as? String, "-12.34000001")

        review.click()
        let confirm = app.buttons["catalog-account-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        label(app, "catalog-account-failed", contains: "The simulated save failed")
        label(app, "catalog-account-exact", contains: "-12.34000001 CNY")
        app.buttons["catalog-account-retry"].click()
        label(app, "catalog-account-success", contains: "Saved sample account Catalog Savings.")
        app.buttons["catalog-reset"].click()
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "catalog-account-success").firstMatch.exists)
    }

    @MainActor
    func testLedgerCatalogRetainsFiltersAndSelectionAtBothSampleSizes() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-unconfigured", contains: "No ledger selected")
        searchCatalog(app, for: "Ledger Table")

        label(app, "catalog-ledger-count", contains: "500 shown · 0 selected")
        let search = app.textFields["catalog-ledger-search"]
        search.click()
        search.typeText("Subscription renewal")

        let row = app.descendants(matching: .any).matching(identifier: "catalog-ledger-entry-36").firstMatch
        let open = app.buttons["catalog-ledger-open-detail"]
        let close = app.buttons["catalog-ledger-close-detail"]
        let shownName = "Subscription renewal"

        for count in ["72", "715"] {
            if count == "715" {
                let sample = app.descendants(matching: .any).matching(identifier: "catalog-ledger-sample").firstMatch
                sample.click()
                let large = app.menuItems["5,000 rows"].firstMatch
                XCTAssertTrue(large.waitForExistence(timeout: 5))
                large.click()
            } else {
                label(app, "catalog-ledger-count", contains: count + " shown")
                XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
                row.click()
            }
            label(app, "catalog-ledger-count", contains: count + " shown · 1 selected")
            XCTAssertTrue(open.isEnabled)
            open.click()
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            label(app, "catalog-ledger-detail", contains: "Entry Details")
            let amount = "0.00000002 CNY"
            let exact = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", amount, amount)).firstMatch
            XCTAssertTrue(exact.exists)
            close.click()
            label(app, "catalog-ledger-count", contains: count + " shown · 1 selected")
            XCTAssertEqual(search.value as? String, shownName)
            XCTAssertTrue(open.isEnabled)
        }
    }

    @MainActor
    private func chartExample(_ example: String, check: (XCUIApplication, Bundle, String) throws -> Void) throws {
        let app = try runningApp()
        defer { app.terminate() }
        let env = ProcessInfo.processInfo.environment
        let locale = try XCTUnwrap(env["NATIVE_CHART_LOCALE"])
        let appPath = try XCTUnwrap(env["NATIVE_OVERVIEW_QA_APP"])
        let bundle = try XCTUnwrap(Bundle(path: appPath))
        let resource = try XCTUnwrap(bundle.url(forResource: locale, withExtension: "lproj"))
        let localized = try XCTUnwrap(Bundle(url: resource))
        app.buttons["sidebar-componentPreview"].click()

        let picker = app.popUpButtons["catalog-picker"]
        if picker.exists {
            picker.click()
            let title = localized.localizedString(forKey: "catalog.example." + example, value: nil, table: nil)
            app.menuItems[title].firstMatch.click()
        } else {
            app.descendants(matching: .any).matching(identifier: "catalog-" + example).firstMatch.click()
        }
        try check(app, localized, locale)
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ example: String, _ locale: String) throws {
        let file = try directory().appending(path: "screenshots").appending(path: "\(example)-\(locale).png")
        try app.windows.firstMatch.screenshot().pngRepresentation.write(to: file, options: .atomic)
    }

    @MainActor
    func testWaterfallChartSelection() throws {
        try chartExample("waterfall") { app, _, locale in
            app.buttons["waterfall-step-spending"].click()
            label(app, "chart-selected-value", contains: "-250.0625 CNY")
            try capture(app, "waterfall", locale)
        }
    }

    @MainActor
    func testReturnCalendarSelection() throws {
        try chartExample("calendar") { app, localized, locale in
            let selection = app.descendants(matching: .any).matching(identifier: "chart-selected-value")
            @MainActor func assertDay(_ day: String, amount: String, stateKey: String) {
                let state = localized.localizedString(forKey: stateKey, value: nil, table: nil)
                let expected = "\(day) · \(amount) · \(state)"
                let match = selection.matching(NSPredicate(format: "label == %@ OR value == %@", expected, expected))
                XCTAssertTrue(match.firstMatch.waitForExistence(timeout: 5), expected)
            }
            app.buttons["calendar-cell-2026-11-03"].click()
            assertDay("2026-11-03", amount: "0 CNY", stateKey: "complete")
            app.buttons["calendar-cell-2026-11-05"].click()
            let missing = localized.localizedString(forKey: "notAvailableMark", value: nil, table: nil)
            assertDay("2026-11-05", amount: missing, stateKey: "unavailable")
            app.buttons["calendar-cell-2026-11-01"].click()
            label(app, "chart-selected-value", contains: "12.3457 CNY")
            let metric = app.popUpButtons["calendar-metric"]
            metric.click()
            let rate = localized.localizedString(forKey: "catalog.calendar.rate", value: nil, table: nil)
            app.menuItems[rate].firstMatch.click()
            label(app, "chart-selected-value", contains: "1.234567891%")
            try capture(app, "calendar", locale)
            if locale == "en" || locale == "zh-Hant" {
                let year = localized.localizedString(forKey: "catalog.calendar.year", value: nil, table: nil)
                app.radioButtons[year].click()
                app.buttons["calendar-cell-2026-11"].click()
                label(app, "chart-selected-value", contains: "2.540045157427354013718582819755859137%")
                app.buttons["calendar-open-month"].click()
                XCTAssertTrue(app.buttons["calendar-cell-2026-11-01"].exists)
            }
        }
    }

    @MainActor
    func testAssetSankeySelection() throws {
        try chartExample("sankey") { app, _, locale in
            let node = app.buttons["sankey-node-cash/north/1042"]
            if !node.isHittable {
                let chart = app.descendants(matching: .any).matching(identifier: "catalog-sankey-chart").firstMatch
                chart.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
                    .scroll(byDeltaX: -400, deltaY: 0)
            }
            node.click()
            label(app, "chart-selected-value", contains: "40500.1375 CNY")
            try capture(app, "sankey", locale)
            let page = app.scrollViews.containing(.any, identifier: "catalog-sankey-sample").firstMatch
            // The page gutter is outside the graph and the table's nested scroll views.
            let gutter = page.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 8, dy: 0))
            let toggle = app.disclosureTriangles["chart-data-toggle"]
            if !toggle.isHittable { gutter.scroll(byDeltaX: 0, deltaY: -650) }
            guard toggle.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
                return XCTFail("Data table disclosure is outside the visible page")
            }
            toggle.click()
            let edge = app.staticTexts["chart-row-cash/harbor/4820"]
            if !edge.isHittable { gutter.scroll(byDeltaX: 0, deltaY: -650) }
            guard edge.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
                return XCTFail("Harbor Bank account 4820 is outside the visible table")
            }
            edge.click()
            label(app, "chart-selected-value", contains: "17000 CNY")
            label(app, "chart-selected-value", contains: "4820")
        }
    }

    @MainActor
    func testUnreadableLedgerThenRetryReadsRealFixture() async throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_RETRY_DATABASE"])
        let database = URL(filePath: path)
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-error-title", contains: "Couldn’t open the ledger")
        XCTAssertEqual(try Data(contentsOf: database), Data("Synthetic invalid database for overview retry QA\n".utf8))
        // The launcher can write the fixture directory; the XCTest runner has read-only access.
        NSLog("NESTWORTH_QA_RETRY_READY")
        let sqliteHeader = Data("SQLite format 3\0".utf8)
        let available = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? Data(contentsOf: database, options: .mappedIfSafe).starts(with: sqliteHeader)) == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 15), .completed)
        app.buttons["overview-retry"].click()
        label(app, "net-worth", contains: "CN¥115")
    }
}
