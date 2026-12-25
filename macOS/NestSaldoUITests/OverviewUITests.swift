import AppKit
import ApplicationServices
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
            let historyLastClosedDate: String?
            let priceReferenceDates: Dates
            let fxReferenceDates: Dates
            let assetComposition: Composition
        }
        struct Trend: Decodable {
            struct Point: Decodable {
                let localDate: String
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
        NSLog("NESTSALDO_QA_LAUNCH_READY")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 25), "QA window was not presented")
        return app
    }

    @MainActor
    private func qaAccessibilityApplication() throws -> AXUIElement {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.mnemosynelab.nestsaldo.qa")
        XCTAssertEqual(running.count, 1, "Run the isolated QA app only.")
        let process = try XCTUnwrap(running.first)
        return AXUIElementCreateApplication(process.processIdentifier)
    }

    private func accessibilityValue<Value>(_ element: AXUIElement, _ attribute: String) -> Value? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return raw as? Value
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
    private func selectReturnsTab(_ app: XCUIApplication) {
        let tab = app.buttons["analysis-tab-returns"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.click()
    }

    @MainActor
    func testAnalysisCompactsChangesAndKeepsBalances() throws {
        let app = try runningApp()
        defer { app.terminate() }
        let closing = "CN¥\u{00A0}24,401,229,284.46"
        let zero = "CN¥\u{00A0}0.00"

        app.buttons["sidebar-analysis"].click()
        label(app, "asset-changes-total-beginning", contains: zero)
        label(app, "asset-changes-total-ending", contains: closing)
        label(app, "asset-changes-total-change", contains: "+CN¥\u{00A0}24.40B")

        selectReturnsTab(app)
        label(app, "return-analysis-amount", contains: "+CN¥\u{00A0}4.40B")
        label(app, "return-analysis-invested-beginning", contains: zero)
        label(app, "return-analysis-invested-ending", contains: closing)

        let page = app.scrollViews["return-analysis-page"]
        let trend = page.descendants(matching: .any)["return-trend-view"].firstMatch
        XCTAssertTrue(trend.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(trend.frame.maxX, page.frame.maxX + 1)
        func sourceText(_ text: String) -> XCUIElement {
            page.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
        }
        let spread = sourceText("−CN¥\u{00A0}3.00")
        let impact = sourceText("Exchange rate impact")
        XCTAssertTrue(spread.waitForExistence(timeout: 10))
        XCTAssertTrue(impact.waitForExistence(timeout: 10))
        XCTAssertFalse(spread.frame.intersects(impact.frame))
        try capture(app, "return-sources-\(Int(app.windows.firstMatch.frame.width))", "en")

        app.buttons["sidebar-overview"].click()
        label(app, "net-worth", contains: closing)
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
        let frame = scroller.frame
        scroller.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.width * 0.87, dy: disclosure.frame.midY - frame.minY)).click()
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
        label(app, "net-worth", contains: "CN¥\u{00A0}" + result.netWorth)
        let netWorth = app.descendants(matching: .any)["net-worth"].firstMatch
        let periodChange = app.staticTexts["overview-period-change"]
        XCTAssertTrue(periodChange.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(periodChange.frame.minX, netWorth.frame.maxX)
        XCTAssertEqual(periodChange.frame.midY, netWorth.frame.midY, accuracy: 2)
        label(app, "assets", contains: "CN¥\u{00A0}" + result.assets)
        label(app, "liabilities", contains: "CN¥\u{00A0}" + result.liabilities)
        label(app, "data-completeness", contains: "Complete")
        label(app, "valuation-date", contains: result.valuationReadDate)
        label(app, "fx-date", contains: result.fxReferenceDates.oldest)
        XCTAssertFalse(app.staticTexts["trend-caption"].exists)
        assertTrendDays(app, match: evidence.trend)
        let range = app.buttons["overview-range"]
        let chart = app.descendants(matching: .any)["net-worth-chart"].firstMatch
        XCTAssertTrue(range.exists)
        XCTAssertLessThan(range.frame.width, chart.frame.width * 0.55)
        XCTAssertGreaterThan(range.frame.midX, chart.frame.midX)
        XCTAssertEqual(Set(result.assetComposition.paths.map(\.accountId)).count, 2)
        XCTAssertEqual(result.assetComposition.paths.map(\.amount), ["60", "40", "20"])
        XCTAssertTrue(app.descendants(matching: .any)["catalog-sankey-chart"].firstMatch.exists)
        XCTAssertFalse(app.disclosureTriangles["overview-allocation-toggle"].exists)
        expandOverviewSection(app, "overview-allocation-paths")
        let paths = app.descendants(matching: .any)["overview-allocation-path-table"].firstMatch
        XCTAssertTrue(paths.waitForExistence(timeout: 5))
        assertNoTableVerticalScroller(paths, in: app.scrollViews["overview-scroll"])
        for heading in ["Account", "Asset class", "Institution", "Amount"] {
            XCTAssertTrue(paths.buttons[heading].exists, "Missing account paths column: \(heading)")
        }
        for path in result.assetComposition.paths {
            XCTAssertEqual(path.accountName, "Savings")
            let id = "composition-\(path.accountId)-\(path.assetClass)"
            label(app, id, contains: path.institutionName)
            label(app, id, contains: path.accountName)
            label(app, id, contains: "CN¥\u{00A0}" + path.amount)
        }
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, 800)
        try assertCapturedWindow()

        let firstPath = try XCTUnwrap(result.assetComposition.paths.first)
        let account = paths.buttons["composition-\(firstPath.accountId)-\(firstPath.assetClass)"]
        let scroller = app.scrollViews["overview-scroll"]
        for _ in 0..<5 where !account.isHittable {
            scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.78))
                .scroll(byDeltaX: 0, deltaY: -180)
        }
        XCTAssertTrue(account.isHittable)
        account.click()
        XCTAssertTrue(app.buttons["sidebar-accounts"].wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    @MainActor
    func testOverviewTrendShortcutsKeepDailyPoints() throws {
        let evidence = try reference("complete")
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        let month = app.buttons["overview-preset-1m"]
        let week = app.buttons["overview-preset-1w"]
        let quarter = app.buttons["overview-preset-3m"]
        XCTAssertTrue(month.waitForExistence(timeout: 10))
        XCTAssertTrue(month.isSelected)
        let refreshingValuation = app.descendants(matching: .any)["overview-updating-valuation"].firstMatch
        let refresh = app.buttons["overview-refresh"]
        let chart = app.descendants(matching: .any)["net-worth-chart"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        let points = chart.children(matching: .other)
        let before = points.count
        XCTAssertGreaterThan(before, 7)
        let range = app.buttons["overview-range"]
        let initialRange = range.value as? String
        let dates = evidence.trend.points.filter(\.complete).map(\.localDate)
        let weekStart = try XCTUnwrap(dates.suffix(7).first)
        let weekStartPoint = points.matching(NSPredicate(format: "label BEGINSWITH %@", weekStart)).firstMatch
        let oldest = try XCTUnwrap(dates.first)
        let oldestPoint = points.matching(NSPredicate(format: "label BEGINSWITH %@", oldest)).firstMatch

        week.click()
        XCTAssertTrue(week.isSelected)
        XCTAssertFalse(refreshingValuation.exists)
        XCTAssertTrue(refresh.isEnabled)
        XCTAssertTrue(oldestPoint.waitForNonExistence(timeout: 10))
        XCTAssertTrue(weekStartPoint.waitForExistence(timeout: 10))
        XCTAssertEqual(points.count, 7)
        XCTAssertNotEqual(range.value as? String, initialRange)

        range.click()
        let previous = app.buttons["Previous period"]
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        previous.click()
        let apply = app.buttons["overview-range-apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        // The native popover can extend outside the window where XCTest looks for a hit point.
        apply.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertFalse(week.isSelected)
        XCTAssertFalse(refreshingValuation.exists)
        XCTAssertTrue(weekStartPoint.waitForNonExistence(timeout: 10))
        XCTAssertTrue(oldestPoint.waitForExistence(timeout: 10))
        XCTAssertEqual(points.count, dates.count - 7)

        quarter.click()
        XCTAssertTrue(quarter.isSelected)
        XCTAssertFalse(refreshingValuation.exists)
        let quarterReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in points.count == dates.count }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [quarterReady], timeout: 10), .completed)
        assertTrendDays(app, match: evidence.trend)

        let scroller = app.scrollViews["overview-scroll"]
        expandOverviewSection(app, "chart-data-toggle")

        let table = scroller.descendants(matching: .any)["chart-data-table"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        assertNoTableVerticalScroller(table, in: scroller)
        let firstRow = table.descendants(matching: .any)["chart-row-\(oldest)"].firstMatch
        let lastRow = table.descendants(matching: .any)["chart-row-\(try XCTUnwrap(dates.last))"].firstMatch
        let copyButton = scroller.buttons["chart-copy-data"]
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5), table.debugDescription)
        XCTAssertTrue(copyButton.exists)

        // Start over the table so this exercises scrolling through its rows on the page.
        let tableViewport = table.frame.intersection(scroller.frame)
        XCTAssertFalse(tableViewport.isEmpty)
        let scrollPoint = scroller.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: tableViewport.midX - scroller.frame.minX,
                                 dy: tableViewport.midY - scroller.frame.minY))
        for _ in 0..<8 where !lastRow.isHittable {
            scrollPoint.scroll(byDeltaX: 0, deltaY: -180)
        }
        XCTAssertTrue(lastRow.isHittable)
    }

    @MainActor
    func testAccountAndConcentrationTablesShowRowsOnFirstExpansion() throws {
        let evidence = try reference("complete")
        let account = try XCTUnwrap(evidence.overview.assetComposition.paths.first { $0.assetClass == "stock" })
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()

        func expandTable(in panel: XCUIElement, scroller: XCUIElement) -> XCUIElement {
            let disclosure = panel.disclosureTriangles["chart-data-toggle"]
            XCTAssertTrue(disclosure.waitForExistence(timeout: 10))
            for _ in 0..<10 where !disclosure.isHittable {
                scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.75))
                    .scroll(byDeltaX: 0, deltaY: -220)
            }
            XCTAssertTrue(disclosure.isHittable)
            disclosure.click()
            let table = panel.descendants(matching: .any)["chart-data-table"].firstMatch
            XCTAssertTrue(table.waitForExistence(timeout: 5))
            let row = table.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "chart-row-")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            return table
        }

        app.buttons["sidebar-accounts"].click()
        let accountRow = app.buttons["account-row-" + account.accountId]
        XCTAssertTrue(accountRow.waitForExistence(timeout: 10))
        accountRow.click()
        let detail = app.scrollViews["account-detail-pane"]
        let composition = detail.descendants(matching: .any)["account-composition"].firstMatch
        let accountTable = expandTable(in: composition, scroller: detail)
        XCTAssertLessThanOrEqual(accountTable.frame.maxX, detail.frame.maxX)
        XCTAssertTrue(accountTable.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "chart-row-")).firstMatch.exists)

        app.buttons["sidebar-assetHistory"].click()
        let history = app.scrollViews["wealth-history-page"]
        let concentration = history.descendants(matching: .any)["history-concentration"].firstMatch
        _ = expandTable(in: concentration, scroller: history)
    }

    @MainActor
    private func assertNoTableVerticalScroller(_ table: XCUIElement, in page: XCUIElement,
                                               file: StaticString = #filePath, line: UInt = #line) {
        let host = page.scrollViews.containing(.any, identifier: table.identifier).firstMatch
        let noVerticalScroller = NSPredicate { _, _ in
            !host.exists || !host.scrollBars.allElementsBoundByIndex.contains { bar in
                let frame = bar.frame
                return frame.height > frame.width
            }
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: noVerticalScroller, object: nil)],
                                      timeout: 5), .completed, "The data table has a vertical scroller", file: file, line: line)
    }

    @MainActor
    func testReconciliationWorkbenchLayoutEscapeAndKeyboardProgress() throws {
        try XCTSkipUnless(AXIsProcessTrusted(), "Grant the test runner Accessibility access to observe native keyboard focus.")
        let app = try runningApp()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let elements = app.descendants(matching: .any)
        let names = ["QA Deposits", "QA Everyday Card", "QA Reserve"]

        app.buttons["sidebar-reviews"].click()
        let reconciliation = app.buttons["tasks-sections-reconciliation"]
        XCTAssertTrue(reconciliation.waitForExistence(timeout: 8))
        reconciliation.click()
        let completed = app.buttons["tasks-session-status-completed"]
        XCTAssertTrue(completed.waitForExistence(timeout: 8))
        XCTAssertTrue(completed.isSelected)
        let start = app.buttons["tasks-reconciliation-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        start.click()
        let accountPicker = "tasks-start-accounts"
        app.buttons[accountPicker].click()
        let accountSearch = app.searchFields[accountPicker + "-search"]
        XCTAssertTrue(accountSearch.waitForExistence(timeout: 5))
        for name in names {
            replaceRangeText(accountSearch, with: name)
            let account = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                            accountPicker + "-row-", name)).firstMatch
            XCTAssertTrue(account.waitForExistence(timeout: 5))
            account.click()
            XCTAssertTrue(account.isSelected)
        }
        label(app, accountPicker + "-selection-count", contains: "3 accounts selected")
        app.buttons[accountPicker + "-apply"].click()
        XCTAssertTrue(accountSearch.waitForNonExistence(timeout: 5))
        app.buttons["tasks-start-preview"].click()
        for name in names {
            let account = elements.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                        "tasks-start-review-account-", name)).firstMatch
            XCTAssertTrue(account.waitForExistence(timeout: 5), "Start preview omitted \(name)")
        }
        let confirmStart = app.buttons["tasks-start-confirm"]
        XCTAssertEqual(confirmStart.label, "Start Reconciliation")
        confirmStart.click()

        let workbench = elements["tasks-session-detail"].firstMatch
        let rail = elements["account-reconciliation-account-rail"].firstMatch
        let picker = app.buttons["tasks-session-account"]
        let history = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tasks-session-history-"))
        XCTAssertTrue(rail.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(workbench.frame.width, 650)
        XCTAssertTrue(app.buttons["sidebar-reviews"].exists)
        XCTAssertFalse(history.firstMatch.exists)
        XCTAssertFalse(picker.exists)

        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -1, dy: 0))
        edge.click(forDuration: 0.15, thenDragTo: edge.withOffset(CGVector(dx: 555 - window.frame.width, dy: 0)))
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertFalse(rail.exists)

        let search = app.searchFields["tasks-session-account-search"]
        picker.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(workbench.exists)
        XCTAssertTrue(picker.exists)

        picker.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("QA Deposits")
        let deposits = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                        "tasks-session-account-row-", "QA Deposits")).firstMatch
        XCTAssertTrue(deposits.waitForExistence(timeout: 5))
        deposits.click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        let cash = app.buttons["account-reconciliation-quick-cash:CNY"]
        XCTAssertTrue(cash.waitForExistence(timeout: 5))
        cash.click()

        let target = try qaAccessibilityApplication()
        func verifyFocus(_ candidates: XCUIElementQuery, _ message: String) {
            let deadline = Date().addingTimeInterval(5)
            repeat {
                if let focused: AXUIElement = accessibilityValue(target, kAXFocusedUIElementAttribute),
                   let identifier: String = accessibilityValue(focused, kAXIdentifierAttribute),
                   candidates.allElementsBoundByIndex.contains(where: { $0.identifier == identifier }) {
                    return
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            } while Date() < deadline
            XCTFail(message)
        }

        let productChecks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                             "account-reconciliation-quick-product:"))
        verifyFocus(productChecks, "A product check should receive focus after the cash check")
        app.typeKey(.space, modifierFlags: [])
        let scope = app.buttons.matching(identifier: "account-reconciliation-quick-scope")
        verifyFocus(productChecks, "The second product check should receive focus")
        app.typeKey(.space, modifierFlags: [])
        verifyFocus(scope, "The account scope should receive focus after the product checks")
        app.typeKey(.space, modifierFlags: [])
        let next = app.buttons.matching(identifier: "account-reconciliation-next-account")
        verifyFocus(next, "Next unfinished account should receive focus when this account is done")
        app.typeKey(.space, modifierFlags: [])
        let balance = app.buttons.matching(identifier: "account-reconciliation-quick-balance")
        verifyFocus(balance, "The next account’s balance check should receive focus")

        for position in 0..<2 {
            app.typeKey(.space, modifierFlags: [])
            verifyFocus(scope, "Scope should receive focus after balance")
            app.typeKey(.space, modifierFlags: [])
            if position == 0 {
                verifyFocus(next, "Next unfinished account should receive focus")
                app.typeKey(.space, modifierFlags: [])
                verifyFocus(balance, "The next account’s balance check should receive focus")
            }
        }
        let ready = app.buttons.matching(identifier: "account-reconciliation-finish-ready")
        verifyFocus(ready, "Finish should receive focus after the final check")
        app.typeKey(.space, modifierFlags: [])
        app.buttons["account-reconciliation-preview"].click()
        for name in names {
            let account = elements.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                        "account-reconciliation-review-account-", name)).firstMatch
            XCTAssertTrue(account.waitForExistence(timeout: 5), "Finish review omitted \(name)")
            XCTAssertTrue((account.value as? String ?? "").contains(name == "QA Deposits" ? "4/4" : "2/2"))
        }
        app.buttons["account-reconciliation-confirm"].click()
        XCTAssertTrue(app.buttons["account-reconciliation-finish"].waitForNonExistence(timeout: 5))
        let checkedDate = elements["account-reconciliation-last-success"].firstMatch
        XCTAssertTrue(checkedDate.waitForExistence(timeout: 5))
        XCTAssertFalse(checkedDate.staticTexts["Never"].exists)
        XCTAssertFalse([checkedDate.label, checkedDate.value as? String ?? ""].joined().contains("Never"))
        app.buttons["tasks-session-back"].click()
        XCTAssertTrue(history.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(workbench.exists)
    }

    @MainActor
    func testUpcomingEmptyStateAlignsWithFilteredEmptyState() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-reviews"].click()
        let upcoming = app.buttons["tasks-sections-upcoming"]
        XCTAssertTrue(upcoming.waitForExistence(timeout: 8))
        upcoming.click()

        let all = app.staticTexts["There are no upcoming actions in this period."]
        XCTAssertTrue(all.waitForExistence(timeout: 8))
        let allCenter = all.frame.midX
        app.buttons["tasks-upcoming-filter-attention"].click()

        let filtered = app.staticTexts["No items match this filter."]
        XCTAssertTrue(filtered.waitForExistence(timeout: 5))
        XCTAssertEqual(allCenter, filtered.frame.midX, accuracy: 2)
    }

    @MainActor
    func testReviewFiltersUseToolbarAndApplyDraft() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-reviews"].click()
        let reviewTab = app.buttons["tasks-sections-review"]
        XCTAssertTrue(reviewTab.waitForExistence(timeout: 8))
        reviewTab.click()

        let filters = app.buttons["tasks-review-filters"]
        let search = app.textFields["review-search"]
        let searchChip = app.buttons["page-filter-chip-review-search"]
        XCTAssertTrue(filters.waitForExistence(timeout: 8))
        XCTAssertFalse(search.exists)

        filters.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        app.typeText("discard-this-draft")
        XCTAssertEqual(search.value as? String, "discard-this-draft")
        XCTAssertFalse(searchChip.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertFalse(searchChip.exists)

        filters.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertNotEqual(search.value as? String, "discard-this-draft")
        app.typeText("synthetic-no-matching-investment")
        XCTAssertEqual(search.value as? String, "synthetic-no-matching-investment")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(searchChip.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No alerts match these filters."].waitForExistence(timeout: 10))

        filters.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "synthetic-no-matching-investment")
        app.typeKey(.escape, modifierFlags: [])
        app.buttons["page-filters-clear"].click()
        XCTAssertTrue(searchChip.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testReviewRuleUsesSharedPickersForTargetsAndMembership() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-reviews"].click()
        let review = app.buttons["tasks-sections-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.click()
        app.descendants(matching: .any)["tasks-review-actions"].firstMatch.click()
        app.menuItems["Rules"].firstMatch.click()
        let newRule = app.buttons["review-new-rule"]
        XCTAssertTrue(newRule.waitForExistence(timeout: 8))
        newRule.click()

        let target = app.popUpButtons["review-rule-target"]
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        target.click()
        app.menuItems["Selected investments"].firstMatch.click()

        func select(_ name: String, with picker: String, expectedCount: String) {
            let trigger = app.buttons[picker].firstMatch
            XCTAssertTrue(trigger.waitForExistence(timeout: 5))
            trigger.click()
            let search = app.searchFields[picker + "-search"]
            replaceRangeText(search, with: name)
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                        picker + "-row-", name)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.click()
            label(app, picker + "-selection-count", contains: expectedCount)
            app.buttons[picker + "-apply"].click()
            XCTAssertTrue(search.waitForNonExistence(timeout: 5))
            label(app, picker, contains: name)
        }

        select("Synthetic Equity A", with: "review-rule-target-instruments", expectedCount: "1 selected")
        select("Synthetic Equity B", with: "review-rule-target-instruments", expectedCount: "2 selected")
        let metric = app.popUpButtons["review-rule-predicate-metric"].firstMatch
        metric.click()
        app.menuItems["Investment"].firstMatch.click()
        select("Synthetic Equity A", with: "review-rule-predicate-instruments", expectedCount: "1 selected")
        metric.click()
        app.menuItems["Type"].firstMatch.click()
        select("Stock", with: "review-rule-predicate-types", expectedCount: "1 selected")
        label(app, "review-rule-target-instruments", contains: "2 selected")
        app.buttons["review-rule-cancel"].click()
        XCTAssertTrue(newRule.waitForExistence(timeout: 5))
    }

    @MainActor
    func testAccountOwnerPickerUpdatesTheAccountFormDraft() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-accounts"].click()
        let newAccount = app.buttons["accounts-new"]
        XCTAssertTrue(newAccount.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        newAccount.click()
        let picker = "account-editor-owners"
        let trigger = app.buttons[picker]
        XCTAssertTrue(trigger.waitForExistence(timeout: 8))
        if !trigger.isHittable {
            let scroll = app.sheets.firstMatch.scrollViews.firstMatch
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.65))
                .scroll(byDeltaX: 0, deltaY: -420)
        }
        label(app, picker, contains: "Synthetic owner")
        trigger.click()
        let search = app.searchFields[picker + "-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        app.buttons[picker + "-clear"].click()
        app.buttons[picker + "-apply"].click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        label(app, picker, contains: "0 selected")

        trigger.click()
        replaceRangeText(search, with: "Synthetic owner")
        let owner = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                       picker + "-row-", "Synthetic owner")).firstMatch
        XCTAssertTrue(owner.waitForExistence(timeout: 5))
        owner.click()
        app.buttons[picker + "-apply"].click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        label(app, picker, contains: "Synthetic owner")
        app.buttons["account-editor-cancel"].click()
        XCTAssertTrue(trigger.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testReviewSheetsKeepHeaderAndActionsAtTheirEdges() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-reviews"].click()
        let review = app.buttons["tasks-sections-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.click()

        let actions = app.descendants(matching: .any)["tasks-review-actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        for label in ["History", "Ignored investments", "Rules"] {
            actions.click()
            let item = app.menuItems[label].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.click()

            let title = app.descendants(matching: .any)["review-management-title"].firstMatch
            let close = app.buttons["review-management-close"]
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            XCTAssertTrue(close.exists)
            let sheet = app.sheets.firstMatch
            XCTAssertTrue(sheet.exists)
            let top = title.frame.minY - sheet.frame.minY
            let bottom = sheet.frame.maxY - close.frame.maxY
            XCTAssertTrue((0..<50).contains(top), "\(label) title is \(top) points below the top")
            XCTAssertTrue((0..<50).contains(bottom), "\(label) action is \(bottom) points above the bottom")

            close.click()
            XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        }
    }

    @MainActor
    func testNarrowDark() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "net-worth", contains: "CN¥\u{00A0}115.00")
        label(app, "data-completeness", contains: "Complete")
        XCTAssertLessThan(app.windows.firstMatch.frame.width, 560)
        try assertCapturedWindow()

        let window = app.windows.firstMatch
        let toggle = app.buttons["sidebar-toggle"]
        let overview = app.buttons["sidebar-overview"]
        let accounts = app.buttons["sidebar-accounts"]
        let trend = app.descendants(matching: .any).matching(identifier: "net-worth-chart").firstMatch
        let chartFrame = trend.frame
        let dashboard = app.scrollViews["overview-scroll"].frame
        XCTAssertGreaterThan(chartFrame.width, 0)
        XCTAssertLessThanOrEqual(chartFrame.width, dashboard.width - 16)
        XCTAssertTrue(app.buttons["overview-range"].exists)
        XCTAssertTrue(app.buttons["overview-data-health"].exists)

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
        label(app, "net-worth", contains: "CN¥\u{00A0}115.00")

        toggle.click()
        XCTAssertGreaterThan(accounts.frame.width, 160)
        accounts.click()
        assertRail()
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForExistence(timeout: 8))
        overview.click()
        label(app, "net-worth", contains: "CN¥\u{00A0}115.00")
    }

    @MainActor
    func testWealthHistoryRemainsInteractiveAtMinimumWindowWidth() throws {
        let app = try runningApp()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        app.buttons["sidebar-assetHistory"].click()
        let date = app.buttons["history-selected-day"]
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        let wide = window.frame.width
        XCTAssertGreaterThan(wide, 800)

        func drag(to width: CGFloat) {
            let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -1, dy: 0))
            let target = edge.withOffset(CGVector(dx: width - window.frame.width, dy: 0))
            edge.click(forDuration: 0.15, thenDragTo: target)
        }

        // The toolbar used to oscillate during live resize around 430 points.
        drag(to: 435)
        drag(to: 390)
        XCTAssertEqual(window.frame.width, 400, accuracy: 1)
        XCTAssertTrue(date.isHittable)
        date.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).click()
        let picker = app.descendants(matching: .any)["history-date-picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        drag(to: wide)
        XCTAssertEqual(window.frame.width, wide, accuracy: 3)
        XCTAssertTrue(date.isHittable)
    }

    @MainActor
    func testWealthHistoryDateOpensOnCommittedDayAndDiscardsCancelledDraft() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-assetHistory"].click()
        let date = app.buttons["history-selected-day"]
        XCTAssertTrue(date.waitForExistence(timeout: 8))

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt // The complete synthetic ledger uses UTC.
        formatter.dateFormat = "yyyy-MM-dd"
        let today = try XCTUnwrap(formatter.date(from: reference("complete").overview.valuationReadDate))
        let lastClosed = try XCTUnwrap(formatter.calendar.date(byAdding: .day, value: -1, to: today))
        if (date.value as? String) == formatter.string(from: lastClosed) {
            app.buttons["history-previous-day"].click()
        }
        let initial = try XCTUnwrap(date.value as? String)
        let initialDay = try XCTUnwrap(formatter.date(from: initial))
        XCTAssertLessThan(initialDay, lastClosed)
        formatter.dateFormat = "MMMM yyyy"

        let picker = app.descendants(matching: .any)["history-date-picker"].firstMatch
        let selected = picker.buttons["ledger-calendar-day-" + initial]
        func verifyOpening() {
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            label(app, "ledger-calendar-month", contains: formatter.string(from: initialDay))
            XCTAssertTrue(selected.isSelected, picker.debugDescription)
        }

        date.click()
        verifyOpening()
        try capture(app, "wealth-history-first-open", "en")
        let alternate = try XCTUnwrap(picker.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledger-calendar-day-"))
            .allElementsBoundByIndex.first { $0.isEnabled && $0.identifier != selected.identifier })
        let alternateID = alternate.identifier
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        XCTAssertEqual(date.value as? String, initial)

        date.click()
        verifyOpening()
        picker.buttons[alternateID].click()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        XCTAssertEqual(date.value as? String, String(alternateID.dropFirst("ledger-calendar-day-".count)))
    }

    @MainActor
    func testSidebarResizeClearsOverlayAndKeepsNavigationScrollable() async throws {
        let app = try runningApp()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let toggle = app.buttons["sidebar-toggle"]
        let overview = app.buttons["sidebar-overview"]
        let navigation = app.scrollViews["sidebar-navigation"]
        let title = app.descendants(matching: .any)["page-title"].firstMatch
        XCTAssertTrue(title.exists)
        let titleX = title.frame.minX
        let initialWidth = window.frame.width
        XCTAssertLessThan(initialWidth, 560)
        toggle.click()
        XCTAssertGreaterThan(overview.frame.width, 160)
        XCTAssertEqual(title.frame.minX, titleX, accuracy: 1)
        XCTAssertEqual(navigation.scrollBars.count, 0)

        let rightEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -2, dy: 0))
        let wider = rightEdge.withOffset(CGVector(dx: 760 - initialWidth, dy: 0))
        rightEdge.click(forDuration: 0.1, thenDragTo: wider)
        XCTAssertGreaterThan(window.frame.width, 680)

        let widenedRightEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.65))
            .withOffset(CGVector(dx: -2, dy: 0))
        let narrower = widenedRightEdge.withOffset(CGVector(dx: initialWidth - window.frame.width, dy: 0))
        widenedRightEdge.click(forDuration: 0.1, thenDragTo: narrower)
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
        XCTAssertEqual(navigation.scrollBars.count, 0)

        toggle.click()
        let settings = app.buttons["sidebar-settings"]
        let appearance = app.buttons["sidebar-appearance"]
        XCTAssertTrue(appearance.isHittable)
        let appearanceY = appearance.frame.midY
        XCTAssertTrue(navigation.exists)
        XCTAssertEqual(navigation.scrollBars.count, 0)
        XCTAssertFalse(settings.isHittable)

        navigation.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .scroll(byDeltaX: 0, deltaY: -600)
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(navigation.scrollBars.count, 0)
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
        label(app, "assets", contains: "CN¥\u{00A0}" + result.assets)
        label(app, "assets-qualifier", contains: "Known amount")
        label(app, "liabilities", contains: "CN¥\u{00A0}" + result.liabilities)
        label(app, "net-worth", contains: "CN¥\u{00A0}" + result.netWorth)
        label(app, "net-worth-qualifier", contains: "Known amount")
        label(app, "data-completeness", contains: "Partial")
        label(app, "missing-values", contains: "2 values missing")
        label(app, "valuation-date", contains: result.valuationReadDate)
        label(app, "fx-date", contains: result.fxReferenceDates.oldest)
        label(app, "trend-caption", contains: "Gaps")
        assertTrendDays(app, match: evidence.trend)
        label(app, "composition-coverage", contains: "1 zero value · 2 missing asset values")
        try assertCapturedWindow()

        app.buttons["sidebar-maintenance"].click()
        let fx = app.buttons["maintenance-tabs-fx"]
        XCTAssertTrue(fx.waitForExistence(timeout: 8))
        fx.click()
        XCTAssertTrue(fx.isSelected)
        app.buttons["sidebar-overview"].click()

        let dataHealth = app.buttons["overview-data-health"]
        XCTAssertTrue(dataHealth.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let completeness = app.staticTexts["overview-completeness-title"]
        XCTAssertEqual(dataHealth.label, "Data Health")
        XCTAssertEqual(dataHealth.frame.midY, completeness.frame.midY, accuracy: 2)
        XCTAssertGreaterThanOrEqual(dataHealth.frame.minX, completeness.frame.maxX)
        dataHealth.click()
        XCTAssertTrue(app.buttons["maintenance-tabs-health"].wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(app.scrollViews["maintenance-issues"].exists)
        app.buttons["navigation-back"].click()
        XCTAssertTrue(dataHealth.wait(for: \.isHittable, toEqual: true, timeout: 8))
    }

    @MainActor
    func testEmptyLedger() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "onboarding-welcome", contains: "Welcome to NestSaldo")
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

        NSLog("NESTSALDO_SIDEBAR_DRAG_BEGIN")
        start.click(forDuration: 0.15, thenDragTo: accounts.coordinate(withNormalizedOffset: center),
                    withVelocity: .slow, thenHoldForDuration: 1.0)
        NSLog("NESTSALDO_SIDEBAR_DRAG_END")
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
        label(app, "net-worth", contains: "CN¥\u{00A0}115.00")

        let toggle = app.buttons["sidebar-toggle"]
        let navigation = app.scrollViews["sidebar-navigation"]
        let overview = app.buttons["sidebar-overview"]
        let title = app.descendants(matching: .any)["page-title"].firstMatch
        let accounts = app.buttons["sidebar-accounts"]
        let settings = app.buttons["sidebar-settings"]
        let appearance = app.buttons["sidebar-appearance"]
        let language = app.descendants(matching: .any).matching(identifier: "sidebar-language").firstMatch
        if toggle.label == "Expand Sidebar" { toggle.click() }
        XCTAssertEqual(toggle.label, "Collapse Sidebar")
        XCTAssertTrue(title.exists)
        let expandedTitleX = title.frame.minX
        let expandedFrame = overview.frame
        let overviewAmount = app.descendants(matching: .any).matching(identifier: "net-worth").firstMatch
        let expandedAmountPosition = overviewAmount.frame.minX
        XCTAssertGreaterThan(expandedFrame.width, 160)

        toggle.click()
        XCTAssertEqual(toggle.label, "Expand Sidebar")
        XCTAssertGreaterThan(overview.frame.width, 0)
        XCTAssertLessThan(overview.frame.width, 64)
        XCTAssertEqual(navigation.scrollBars.count, 0)
        XCTAssertLessThan(overviewAmount.frame.minX, expandedAmountPosition)
        XCTAssertLessThan(title.frame.minX, expandedTitleX)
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
        label(app, "net-worth", contains: "CN¥\u{00A0}115.00")

        accounts.click()
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForExistence(timeout: 8))
        XCTAssertFalse(overviewAmount.exists)
        overview.click()
        label(app, "net-worth", contains: "CN¥\u{00A0}115.00")
        XCTAssertEqual(language.label, "Language")

        toggle.click()
        XCTAssertEqual(toggle.label, "Collapse Sidebar")
        XCTAssertTrue(overview.wait(for: \.frame, toEqual: expandedFrame, timeout: 4))
        XCTAssertEqual(title.frame.minX, expandedTitleX, accuracy: 1)
        XCTAssertEqual(navigation.scrollBars.count, 0)
    }

    @MainActor
    func testUnconfiguredLaunchUsesOverviewRoute() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-unconfigured", contains: "No ledger selected")
        XCTAssertFalse(app.buttons["sidebar-componentPreview"].exists)
        app.buttons["sidebar-settings"].click()
        label(app, "settings-unconfigured", contains: "No ledger selected")
        app.buttons["sidebar-overview"].click()
        label(app, "overview-unconfigured", contains: "No ledger selected")
    }

    @MainActor
    private func toggleFixture(_ app: XCUIApplication) {
        app.buttons["qa-toggle-fixture"].click()
    }

    @MainActor
    func testDateTimePopoversPresentContentOnFirstOpen() throws {
        let app = try runningApp()
        defer { app.terminate() }
        toggleFixture(app)

        let date = app.buttons["preview-date"]
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        date.click()
        let referenceDay = app.buttons["ledger-calendar-day-2026-03-09"]
        XCTAssertTrue(referenceDay.waitForExistence(timeout: 5), "First date click must show its calendar")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(referenceDay.waitForNonExistence(timeout: 5))

        let range = app.buttons["preview-date-range"]
        range.click()
        let rangeStart = app.buttons["ledger-calendar-day-2026-02-27"]
        XCTAssertTrue(rangeStart.waitForExistence(timeout: 5), "First range click must show the selected start month")
        label(app, "preview-date-range-start", contains: "2026-02-27")
        label(app, "preview-date-range-end", contains: "2026-03-01")
        let apply = app.buttons["preview-date-range-apply"]
        XCTAssertTrue(apply.isEnabled)
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, "preview-date-range", contains: "2026-02-27")
        label(app, "preview-date-range", contains: "2026-03-01")

        app.buttons["preview-date-time"].click()
        let combinedDay = app.buttons["ledger-calendar-day-2026-03-07"]
        XCTAssertTrue(combinedDay.waitForExistence(timeout: 5), "First combined click must show its calendar")
        let combinedTime = app.buttons["preview-date-time-time"]
        XCTAssertTrue(combinedTime.waitForExistence(timeout: 5), "First combined click must also show the time editor")
        XCTAssertEqual(combinedTime.value as? String, "02:30:45")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(combinedDay.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testClockDialConfirmsMinutesAndKeepsSecondsOptional() throws {
        let app = try runningApp()
        defer { app.terminate() }
        toggleFixture(app)

        let trigger = app.buttons["preview-time"]
        let dial = "preview-time-dial"
        let face = app.descendants(matching: .any)[dial + "-face"].firstMatch
        let apply = app.buttons[dial + "-apply"]
        let secondHeading = app.buttons[dial + "-mode-second"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
        expectTimeValue(app, "preview-time", "23:59:58")

        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        secondHeading.click()
        XCTAssertEqual(face.label, "Second")
        label(app, dial + "-face", contains: "58")
        app.buttons[dial + "-mode-minute"].click()
        XCTAssertEqual(face.label, "Minute")
        app.buttons[dial + "-mode-hour"].click()
        XCTAssertEqual(face.label, "Hour")
        clockPoint(on: face, spoke: 11, count: 12, radius: 0.265).click()
        XCTAssertEqual(face.label, "Minute")
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertEqual(face.label, "Minute")
        label(app, dial + "-face", contains: "00")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertEqual(face.label, "Minute")
        label(app, dial + "-face", contains: "59")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(face.label, "Second")
        label(app, dial + "-face", contains: "58")
        apply.click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        expectTimeValue(app, "preview-time", "23:59:58")

        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        clockPoint(on: face, spoke: 11, count: 12, radius: 0.265).click()
        clockPoint(on: face, spoke: 59, count: 60).click()
        XCTAssertEqual(face.label, "Second", "Clicking the current minute also advances to seconds.")
        clockPoint(on: face, spoke: 0, count: 60).click()
        XCTAssertEqual(face.label, "Second")
        label(app, dial + "-face", contains: "00")
        app.buttons[dial + "-cancel"].click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        expectTimeValue(app, "preview-time", "23:59:58")

        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        secondHeading.click()
        clockPoint(on: face, spoke: 59, count: 60).click()
        app.typeKey(.space, modifierFlags: [])
        XCTAssertEqual(face.label, "Second")
        label(app, dial + "-face", contains: "59")
        apply.click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        expectTimeValue(app, "preview-time", "23:59:59")
    }

    @MainActor
    func testCombinedClockDialPreservesCivilDayAndValidatesBeforeCommit() throws {
        let app = try runningApp()
        defer { app.terminate() }
        toggleFixture(app)

        let field = app.buttons["preview-date-time"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let original = try XCTUnwrap(field.value as? String)
        let trigger = app.buttons["preview-date-time-time"]
        let dial = "preview-date-time-time-dial"
        let face = app.descendants(matching: .any)[dial + "-face"].firstMatch
        let apply = app.buttons["preview-date-time-apply"]
        field.click()
        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        clockPoint(on: face, spoke: 3, count: 12).click()
        clockPoint(on: face, spoke: 30, count: 60).click()
        XCTAssertEqual(face.label, "Second")
        clockPoint(on: face, spoke: 59, count: 60).click()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        XCTAssertTrue(apply.exists, "Escape from the dial keeps the combined editor open.")
        expectTimeValue(app, "preview-date-time-time", "02:30:45")

        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        clockPoint(on: face, spoke: 3, count: 12).click()
        clockPoint(on: face, spoke: 30, count: 60).click()
        XCTAssertEqual(face.label, "Second")
        clockPoint(on: face, spoke: 0, count: 60).click()
        app.buttons[dial + "-apply"].click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        expectTimeValue(app, "preview-date-time-time", "15:30:00")
        XCTAssertEqual(field.value as? String, original, "The dial applies to the combined draft.")
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, "preview-date-time", contains: "2026-03-07 15:30:00")

        field.click()
        app.buttons["ledger-calendar-day-2026-03-08"].click()
        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        clockPoint(on: face, spoke: 2, count: 12, radius: 0.265).click()
        app.buttons[dial + "-apply"].click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["preview-date-time-error"].exists)
        XCTAssertFalse(apply.isEnabled, "02:30:00 is in the Los Angeles spring-forward gap.")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, "preview-date-time", contains: "2026-03-07 15:30:00")
    }

    @MainActor
    func testDateRangeCalendarsBrowseAndEditIndependently() throws {
        let app = try runningApp()
        defer { app.terminate() }
        toggleFixture(app)
        let prefix = "preview-date-range"
        let trigger = app.buttons[prefix]
        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
        let start = app.descendants(matching: .any)[prefix + "-start-calendar"].firstMatch
        let end = app.descendants(matching: .any)[prefix + "-end-calendar"].firstMatch
        let apply = app.buttons[prefix + "-apply"]
        let error = app.staticTexts[prefix + "-error"]

        trigger.click()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        XCTAssertLessThan(start.frame.maxX, end.frame.minX)
        let startYear = app.textFields[prefix + "-start-year"]
        replaceRangeText(startYear, with: "2020")
        startYear.typeKey(.return, modifierFlags: [])
        let startMonth = app.popUpButtons[prefix + "-start-month"]
        startMonth.click()
        app.menuItems["December"].firstMatch.click()
        let december31 = start.buttons["ledger-calendar-day-2020-12-31"]
        XCTAssertTrue(december31.waitForExistence(timeout: 5))
        XCTAssertTrue(end.buttons["ledger-calendar-day-2026-03-01"].exists)
        label(app, prefix + "-start", contains: "2026-02-27")
        label(app, prefix + "-end", contains: "2026-03-01")
        december31.hover()
        label(app, prefix + "-summary", contains: "2026-02-27")
        XCTAssertFalse(december31.isSelected)
        december31.click()
        XCTAssertTrue(app.buttons[prefix + "-endpoint-end"].isSelected)
        XCTAssertTrue(december31.isSelected)
        XCTAssertTrue(end.buttons["ledger-calendar-day-2026-03-01"].isSelected)
        label(app, prefix + "-summary", contains: "2020-12-31")
        label(app, prefix + "-day-count", contains: "1,887 days")
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, prefix, contains: "2020-12-31")
        label(app, prefix, contains: "2026-03-01")

        trigger.click()
        let endYear = app.textFields[prefix + "-end-year"]
        replaceRangeText(endYear, with: "2021")
        endYear.typeKey(.return, modifierFlags: [])
        app.popUpButtons[prefix + "-end-month"].click()
        app.menuItems["January"].firstMatch.click()
        let january1 = end.buttons["ledger-calendar-day-2021-01-01"]
        XCTAssertTrue(january1.waitForExistence(timeout: 5))
        january1.click()
        XCTAssertTrue(december31.isSelected && january1.isSelected)
        label(app, prefix + "-end", contains: "2021-01-01")

        let endInput = app.textFields[prefix + "-end-input"]
        replaceRangeText(endInput, with: "2020-12-30")
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertEqual(error.label, "End date must be on or after the start date.")
        XCTAssertFalse(apply.isEnabled)
        label(app, prefix + "-start", contains: "2020-12-31")
        XCTAssertEqual(endInput.value as? String, "2020-12-30")
        end.buttons["ledger-calendar-day-2020-12-31"].click()
        XCTAssertTrue(apply.isEnabled)
        XCTAssertEqual(endInput.value as? String, "2020-12-31")

        app.buttons[prefix + "-cancel"].click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, prefix, contains: "2026-03-01")
        trigger.click()
        replaceRangeText(app.textFields[prefix + "-start-input"], with: "2024-02-30")
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertFalse(apply.isEnabled)
        let week = app.buttons[prefix + "-preset-1w"]
        week.click()
        XCTAssertTrue(week.isSelected)
        XCTAssertTrue(apply.isEnabled)
        label(app, prefix + "-start", contains: "2026-03-03")
        label(app, prefix + "-end", contains: "2026-03-09")
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, prefix, contains: "2026-03-03")
        label(app, prefix, contains: "2026-03-09")
    }

    @MainActor
    func testDateRangeCalendarsRememberPagesInNarrowWindow() throws {
        let app = try runningApp()
        defer { app.terminate() }
        toggleFixture(app)
        let prefix = "preview-date-range"
        let trigger = app.buttons[prefix]
        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
        trigger.click()

        let startYear = app.textFields[prefix + "-start-year"]
        let endYear = app.textFields[prefix + "-end-year"]
        let browseEnd = app.descendants(matching: .any)[prefix + "-endpoint-end"].firstMatch
        let browseStart = app.descendants(matching: .any)[prefix + "-endpoint-start"].firstMatch
        XCTAssertTrue(startYear.waitForExistence(timeout: 5))
        XCTAssertFalse(endYear.exists)
        replaceRangeText(startYear, with: "2019")
        startYear.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(startYear.value as? String, "2019")
        browseEnd.click()
        XCTAssertTrue(endYear.waitForExistence(timeout: 5))
        XCTAssertFalse(startYear.exists)
        replaceRangeText(endYear, with: "2024")
        endYear.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(endYear.value as? String, "2024")
        browseStart.click()
        XCTAssertTrue(startYear.waitForExistence(timeout: 5))
        XCTAssertEqual(startYear.value as? String, "2019")
        browseEnd.click()
        XCTAssertTrue(endYear.waitForExistence(timeout: 5))
        XCTAssertEqual(endYear.value as? String, "2024")
        label(app, prefix + "-start", contains: "2026-02-27")
        label(app, prefix + "-end", contains: "2026-03-01")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(endYear.waitForNonExistence(timeout: 5))
        label(app, prefix, contains: "2026-02-27")
        label(app, prefix, contains: "2026-03-01")
    }

    @MainActor
    func testLedgerFilterQuickRangeCommitsOnlyOnOuterApply() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-transactions"].click()
        let filters = app.descendants(matching: .any)["ledger-filters"].firstMatch
        XCTAssertTrue(filters.waitForExistence(timeout: 8))
        let prefix = "ledger-filter-dates"
        let dates = app.buttons[prefix]
        let appliedDates = app.descendants(matching: .any)["page-filter-chip-dates"].firstMatch

        func pickPreset(_ id: String, count: String) throws -> String {
            XCTAssertTrue(dates.waitForExistence(timeout: 5))
            dates.click()
            let preset = app.buttons[prefix + "-preset-" + id]
            XCTAssertTrue(preset.waitForExistence(timeout: 5))
            preset.click()
            XCTAssertTrue(preset.isSelected)
            label(app, prefix + "-day-count", contains: count)
            let start = try XCTUnwrap(app.textFields[prefix + "-start-input"].value as? String)
            app.buttons[prefix + "-apply"].click()
            return start
        }

        filters.click()
        let start = try pickPreset("1w", count: "7 days")
        XCTAssertFalse(appliedDates.exists)
        app.buttons["page-filter-apply"].click()
        label(app, "page-filter-chip-dates", contains: start)

        filters.click()
        let longerStart = try pickPreset("30d", count: "30 days")
        XCTAssertNotEqual(longerStart, start)
        app.buttons["page-filter-cancel"].click()
        label(app, "page-filter-chip-dates", contains: start)
        XCTAssertFalse(appliedDates.label.contains(longerStart))
    }

    @MainActor
    func testLedgerActivityTypePickerKeepsSelectionAcrossSearchesAndOuterApply() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-transactions"].click()
        let filters = app.buttons["ledger-filters"]
        XCTAssertTrue(filters.waitForExistence(timeout: 8))
        let picker = "ledger-filter-kind"
        let trigger = app.buttons[picker]
        let search = app.searchFields[picker + "-search"]
        let moneyIn = app.buttons[picker + "-row-money_added"]
        let moneyOut = app.buttons[picker + "-row-money_removed"]
        let chip = app.descendants(matching: .any)["page-filter-chip-kind"].firstMatch
        let apply = app.buttons[picker + "-apply"]
        let outerApply = app.buttons["page-filter-apply"]
        let clear = app.buttons[picker + "-clear"]

        filters.click()
        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
        trigger.click()
        replaceRangeText(search, with: "Money In")
        XCTAssertTrue(moneyIn.waitForExistence(timeout: 5))
        moneyIn.click()
        XCTAssertTrue(moneyIn.isSelected)
        replaceRangeText(search, with: "synthetic-missing-choice")
        XCTAssertTrue(moneyIn.waitForNonExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(search.exists)
        label(app, picker + "-selection-count", contains: "1 selected")
        replaceRangeText(search, with: "Money Out")
        XCTAssertTrue(moneyOut.waitForExistence(timeout: 5))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertFalse(moneyOut.isSelected)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(moneyOut.isSelected)
        label(app, picker + "-selection-count", contains: "2 selected")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(outerApply.exists)
        label(app, picker, contains: "All activity types")
        XCTAssertFalse(chip.exists)

        trigger.click()
        replaceRangeText(search, with: "Money In")
        XCTAssertFalse(moneyIn.isSelected)
        moneyIn.click()
        replaceRangeText(search, with: "Money Out")
        moneyOut.click()
        apply.click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        label(app, picker, contains: "2 selected")
        XCTAssertFalse(chip.exists)
        app.buttons["page-filter-cancel"].click()
        XCTAssertTrue(trigger.waitForNonExistence(timeout: 5))
        XCTAssertFalse(chip.exists)

        filters.click()
        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
        trigger.click()
        replaceRangeText(search, with: "Money In")
        moneyIn.click()
        replaceRangeText(search, with: "Money Out")
        moneyOut.click()
        apply.click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        outerApply.click()
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(chip.label.contains("Money In") && chip.label.contains("Money Out"))

        filters.click()
        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
        trigger.click()
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.click()
        label(app, picker + "-selection-count", contains: "0 selected")
        apply.click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        label(app, picker, contains: "All activity types")
        XCTAssertTrue(chip.exists)
        outerApply.click()
        XCTAssertTrue(chip.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testReturnAnalysisQuickRangeStopsAtLastClosedDay() throws {
        let evidence = try reference("complete")
        let closed = try XCTUnwrap(evidence.overview.historyLastClosedDate)
        let iso = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let following = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: iso.parse(closed))).formatted(iso)

        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-analysis"].click()
        selectReturnsTab(app)
        let prefix = "return-analysis-range"
        let trigger = app.buttons[prefix]
        XCTAssertTrue(trigger.waitForExistence(timeout: 10))
        let original = trigger.value as? String
        trigger.click()
        let week = app.buttons[prefix + "-preset-1w"]
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        week.click()
        XCTAssertTrue(week.isSelected)
        let end = app.textFields[prefix + "-end-input"]
        let start = try XCTUnwrap(app.textFields[prefix + "-start-input"].value as? String)
        XCTAssertEqual(end.value as? String, closed)
        label(app, prefix + "-day-count", contains: "7 days")
        XCTAssertEqual(trigger.value as? String, original, "The preset only edits the draft.")

        let apply = app.buttons[prefix + "-apply"]
        replaceRangeText(end, with: following)
        label(app, prefix + "-error", contains: "allowed limits")
        XCTAssertFalse(apply.isEnabled)
        XCTAssertEqual(app.textFields[prefix + "-start-input"].value as? String, start)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        XCTAssertEqual(trigger.value as? String, original)

        trigger.click()
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        week.click()
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, prefix, contains: start)
        label(app, prefix, contains: closed)
    }

    @MainActor
    func testReturnTrendTableReceivesMouseAndTabKeyboardFocus() throws {
        let evidence = try reference("complete")
        let closed = try XCTUnwrap(evidence.overview.historyLastClosedDate)
        let iso = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash)
        let lastDate = try iso.parse(closed)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt

        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        let returns = app.buttons["sidebar-analysis"]
        XCTAssertTrue(returns.waitForExistence(timeout: 5))
        center(returns, in: app).click()
        selectReturnsTab(app)

        let range = app.buttons["return-analysis-range"]
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        range.click()
        let week = app.buttons["return-analysis-range-preset-1w"]
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        week.click()
        app.buttons["return-analysis-range-apply"].click()

        let page = app.scrollViews["return-analysis-page"]
        let gutter = page.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.72))
        let disclosure = app.disclosureTriangles["return-trend-table"]
        for _ in 0..<8 where !disclosure.isHittable { gutter.scroll(byDeltaX: 0, deltaY: -190) }
        XCTAssertTrue(disclosure.isHittable)
        disclosure.click()

        func row(daysBeforeClose: Int) throws -> XCUIElement {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysBeforeClose, to: lastDate))
            return app.descendants(matching: .any).matching(identifier: "return-trend-day-" + date.formatted(iso)).firstMatch
        }

        let first = try row(daysBeforeClose: 6)
        let middle = try row(daysBeforeClose: 3)
        let next = try row(daysBeforeClose: 2)
        let last = try row(daysBeforeClose: 0)
        for _ in 0..<8 where !middle.exists || !middle.isHittable { gutter.scroll(byDeltaX: 0, deltaY: -120) }
        XCTAssertTrue(middle.waitForExistence(timeout: 10))
        XCTAssertTrue(middle.isHittable)
        center(middle, in: app).click()
        XCTAssertTrue(middle.wait(for: \.isSelected, toEqual: true, timeout: 5))

        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(next.wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(middle.wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.typeKey(.end, modifierFlags: [])
        XCTAssertTrue(last.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))

        // Leave the table with Tab, then restore its focus with Shift-Tab.
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey(.home, modifierFlags: [])
        XCTAssertTrue(last.isSelected, "The table handled a key after focus left it.")
        app.typeKey(.tab, modifierFlags: .shift)
        app.typeKey(.home, modifierFlags: [])
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["return-day-close"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLongReturnTrendTableSeparatesPointerSelectionFromKeyboardRevealWide() throws {
        try checkLongReturnTrendTable(width: 1050)
    }

    @MainActor
    func testLongReturnTrendTableSeparatesPointerSelectionFromKeyboardRevealNarrow() throws {
        try checkLongReturnTrendTable(width: 480)
    }

    @MainActor
    private func checkLongReturnTrendTable(width: CGFloat) throws {
        let evidence = try reference("return-trend-scroll")
        let closed = try XCTUnwrap(evidence.overview.historyLastClosedDate)
        let iso = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt

        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        XCTAssertEqual(app.windows.firstMatch.frame.width, width, accuracy: 5)
        let returns = app.buttons["sidebar-analysis"]
        XCTAssertTrue(returns.waitForExistence(timeout: 5))
        center(returns, in: app).click()
        selectReturnsTab(app)

        let prefix = "return-analysis-range"
        let range = app.buttons[prefix]
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        range.click()
        let start = app.textFields[prefix + "-start-input"]
        let end = app.textFields[prefix + "-end-input"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        let fullHistory = app.buttons[prefix + "-preset-all"]
        if fullHistory.isHittable {
            fullHistory.click()
        } else {
            let shortcuts = app.descendants(matching: .any)[prefix + "-shortcuts"].firstMatch
            XCTAssertTrue(shortcuts.isHittable)
            shortcuts.click()
            let allHistory = app.menuItems["All history"].firstMatch
            XCTAssertTrue(allHistory.waitForExistence(timeout: 5))
            allHistory.click()
        }
        let firstDate = try iso.parse(XCTUnwrap(start.value as? String))
        XCTAssertEqual(end.value as? String, closed)
        let lastDate = try iso.parse(closed)
        let lastIndex = try XCTUnwrap(calendar.dateComponents([.day], from: firstDate, to: lastDate).day)
        XCTAssertGreaterThan(lastIndex + 1, 30)
        let apply = app.buttons[prefix + "-apply"]
        XCTAssertTrue(apply.isEnabled)
        // The toolbar popover can extend past the window edge on the QA
        // display, where XCTest cannot resolve an element-based hit point.
        center(apply, in: app).click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))

        let page = app.scrollViews["return-analysis-page"]
        let window = app.windows.firstMatch
        let gutter = page.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.65))
            .withOffset(CGVector(dx: 5, dy: 0))
        let disclosure = app.disclosureTriangles["return-trend-table"]
        for _ in 0..<10 where !disclosure.isHittable { gutter.scroll(byDeltaX: 0, deltaY: -145) }
        XCTAssertTrue(disclosure.isHittable)
        disclosure.click()

        let table = app.descendants(matching: .any)["return-trend-data"].firstMatch
        let scroller = app.scrollViews["return-trend-data-scroll"]
        let header = table.buttons["Date"]
        let count = table.staticTexts["\(lastIndex + 1) rows"]
        XCTAssertTrue(scroller.waitForExistence(timeout: 8))
        XCTAssertTrue(count.exists)
        let viewport = page.frame.intersection(window.frame)
        XCTAssertGreaterThan(scroller.frame.minX, viewport.minX + 5, "Outer scroll gesture intersects the table")
        for _ in 0..<14 {
            let bottomOverflow = scroller.frame.maxY - viewport.maxY + 4
            let topOverflow = viewport.minY + 4 - header.frame.minY
            if bottomOverflow > 0 {
                gutter.scroll(byDeltaX: 0, deltaY: -min(max(bottomOverflow, 28), 140))
            } else if topOverflow > 0 {
                gutter.scroll(byDeltaX: 0, deltaY: min(max(topOverflow, 28), 140))
            } else {
                break
            }
        }
        let geometry = "Window \(window.frame), page viewport \(viewport), header \(header.frame), inner scroll \(scroller.frame)"
        NSLog("Return trend viewport at %.0f pt. %@", width, geometry)
        XCTAssertTrue(header.isHittable, geometry)
        XCTAssertGreaterThanOrEqual(header.frame.minY, viewport.minY, geometry)
        XCTAssertLessThanOrEqual(scroller.frame.maxY, viewport.maxY, geometry)

        func row(at index: Int) throws -> XCUIElement {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: index, to: firstDate))
            return table.descendants(matching: .any)["return-trend-day-" + day.formatted(iso)].firstMatch
        }
        func assertFullyVisible(_ row: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let location = "Row \(row.identifier) \(row.frame), header \(header.frame), inner scroll \(scroller.frame)"
            XCTAssertTrue(row.isHittable, location, file: file, line: line)
            XCTAssertGreaterThanOrEqual(row.frame.minY, max(header.frame.maxY, scroller.frame.minY) - 1,
                                        "The fixed header covers the row. \(location)", file: file, line: line)
            XCTAssertLessThanOrEqual(row.frame.maxY, scroller.frame.maxY + 1,
                                     "The viewport clips the row. \(location)", file: file, line: line)
        }

        let headerY = header.frame.minY
        let scrollerY = scroller.frame.minY
        for row in [try row(at: 4), try row(at: 6)] {
            assertFullyVisible(row)
            let innerY = row.frame.minY - scrollerY
            center(row, in: app).click()
            XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertEqual(scroller.frame.minY, scrollerY, accuracy: 1, "Pointer selection moved the page")
            XCTAssertEqual(row.frame.minY - scroller.frame.minY, innerY, accuracy: 1,
                           "Pointer selection moved the table's inner scroll")
        }
        NSLog("Return trend, %.0f pt, %d rows: pointer selection kept the outer and inner positions.", width, lastIndex + 1)

        let last = try row(at: lastIndex)
        XCTAssertFalse(last.isHittable)
        app.typeKey(.end, modifierFlags: [])
        XCTAssertTrue(last.wait(for: \.isSelected, toEqual: true, timeout: 5))
        assertFullyVisible(last)
        let earlier = try row(at: lastIndex - 1)
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(earlier.wait(for: \.isSelected, toEqual: true, timeout: 5))
        assertFullyVisible(earlier)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(last.wait(for: \.isSelected, toEqual: true, timeout: 5))
        assertFullyVisible(last)
        XCTAssertEqual(header.frame.minY, headerY, accuracy: 1)

        let first = try row(at: 0)
        app.typeKey(.home, modifierFlags: [])
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 5))
        assertFullyVisible(first)
        XCTAssertEqual(header.frame.minY, headerY, accuracy: 1)
        let belowInitialViewport = try row(at: 16)
        XCTAssertFalse(belowInitialViewport.isHittable)
        for _ in 0..<16 { app.typeKey(.downArrow, modifierFlags: []) }
        XCTAssertTrue(belowInitialViewport.wait(for: \.isSelected, toEqual: true, timeout: 5))
        assertFullyVisible(belowInitialViewport)
        XCTAssertEqual(header.frame.minY, headerY, accuracy: 1)
        NSLog("Return trend, %.0f pt: Arrow keys and Home/End revealed rows below the fixed header.", width)
        try capture(app, "return-trend-keyboard-reveal", String(Int(width)))

        let expectedDay = belowInitialViewport.label
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["return-day-close"].waitForExistence(timeout: 5))
        let inspector = app.descendants(matching: .any)["return-day-inspector"].firstMatch
        XCTAssertTrue(inspector.staticTexts[expectedDay].exists, "Expected Return to open \(expectedDay)")
        NSLog("Return trend, %.0f pt: Return opened the selected day %@.", width, expectedDay)
    }

    @MainActor
    func testReturnAnalysisCanReplaceDisjointRange() throws {
        let evidence = try reference("complete")
        let closed = try XCTUnwrap(evidence.overview.historyLastClosedDate)
        let iso = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let last = try iso.parse(closed)
        func labelDaysBeforeClose(_ days: Int) throws -> String {
            try XCTUnwrap(calendar.date(byAdding: .day, value: -days, to: last)).formatted(iso)
        }
        let oldStart = try labelDaysBeforeClose(10)
        let oldEnd = try labelDaysBeforeClose(8)
        let newStart = try labelDaysBeforeClose(6)

        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-analysis"].click()
        selectReturnsTab(app)
        let prefix = "return-analysis-range"
        let trigger = app.buttons[prefix]
        XCTAssertTrue(trigger.waitForExistence(timeout: 10))
        let apply = app.buttons[prefix + "-apply"]
        let endInput = app.textFields[prefix + "-end-input"]
        let startCalendar = app.descendants(matching: .any)[prefix + "-start-calendar"].firstMatch
        let newStartCell = startCalendar.buttons["ledger-calendar-day-" + newStart]

        trigger.click()
        replaceRangeText(app.textFields[prefix + "-start-input"], with: oldStart)
        replaceRangeText(endInput, with: oldEnd)
        XCTAssertTrue(apply.isEnabled)
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, prefix, contains: oldStart)
        label(app, prefix, contains: oldEnd)
        let applied = try XCTUnwrap(trigger.value as? String)

        func beginNewRange() {
            trigger.click()
            XCTAssertTrue(startCalendar.waitForExistence(timeout: 5))
            if oldStart.prefix(7) != newStart.prefix(7) {
                startCalendar.buttons["Next month"].click()
            }
            XCTAssertTrue(newStartCell.waitForExistence(timeout: 5))
            newStartCell.hover()
            label(app, prefix + "-summary", contains: oldEnd)
            XCTAssertFalse(newStartCell.isSelected)
            newStartCell.click()
            XCTAssertTrue(newStartCell.isSelected)
            XCTAssertTrue(app.buttons[prefix + "-endpoint-end"].isSelected)
            XCTAssertEqual(endInput.value as? String ?? "", "")
            label(app, prefix + "-error", contains: "Choose an end date.")
            XCTAssertFalse(apply.isEnabled)
            XCTAssertFalse(app.staticTexts[prefix + "-summary"].exists)
        }

        beginNewRange()
        app.buttons[prefix + "-cancel"].click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        XCTAssertEqual(trigger.value as? String, applied)

        beginNewRange()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        XCTAssertEqual(trigger.value as? String, applied)

        beginNewRange()
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        label(app, prefix + "-error", contains: "on or after the start date")
        XCTAssertFalse(apply.isEnabled)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertFalse(apply.isEnabled, "Keyboard preview leaves the end unconfirmed.")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(endInput.value as? String, closed)
        label(app, prefix + "-day-count", contains: "7 days")
        XCTAssertEqual(trigger.value as? String, applied)
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        label(app, prefix, contains: newStart)
        label(app, prefix, contains: closed)
    }

    @MainActor
    func testLedgerFilterDateDraftSurvivesResizeAndEscape() throws {
        try XCTSkipUnless(AXIsProcessTrusted(), "Grant the test runner Accessibility access to resize with the popover open.")
        let app = try runningApp()
        defer { app.terminate() }
        let target = try qaAccessibilityApplication()
        let windows: [AXUIElement]? = accessibilityValue(target, kAXWindowsAttribute)
        let window = try XCTUnwrap(windows?.first)
        let prefix = "ledger-filter-dates"
        let filters = app.descendants(matching: .any)["ledger-filters"].firstMatch
        let dates = app.buttons[prefix]
        let startYear = app.textFields[prefix + "-start-year"]
        let endYear = app.textFields[prefix + "-end-year"]
        let rangeApply = app.buttons[prefix + "-apply"]
        let filterApply = app.buttons["page-filter-apply"]
        let appliedDates = app.descendants(matching: .any)["page-filter-chip-dates"].firstMatch

        func resize(_ width: CGFloat) throws {
            var size = CGSize(width: width, height: 790)
            let value = try XCTUnwrap(AXValueCreate(.cgSize, &size))
            XCTAssertEqual(AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value), .success)
        }

        try resize(1050)
        app.buttons["sidebar-transactions"].click()
        XCTAssertTrue(filters.waitForExistence(timeout: 8))
        filters.click()
        XCTAssertTrue(dates.waitForExistence(timeout: 8))
        dates.click()
        XCTAssertTrue(endYear.waitForExistence(timeout: 5))
        replaceRangeText(app.textFields[prefix + "-start-input"], with: "2026-03-07")
        replaceRangeText(app.textFields[prefix + "-end-input"], with: "2026-03-09")
        replaceRangeText(startYear, with: "2024")
        startYear.typeKey(.return, modifierFlags: [])
        replaceRangeText(endYear, with: "2025")
        endYear.typeKey(.return, modifierFlags: [])

        try resize(540)
        let browseEnd = app.descendants(matching: .any)[prefix + "-endpoint-end"].firstMatch
        XCTAssertTrue(browseEnd.waitForExistence(timeout: 5))
        browseEnd.click()
        XCTAssertTrue(endYear.waitForExistence(timeout: 5))
        XCTAssertEqual(endYear.value as? String, "2025")
        try resize(1050)
        XCTAssertTrue(startYear.waitForExistence(timeout: 5))
        XCTAssertEqual(startYear.value as? String, "2024")
        XCTAssertEqual(endYear.value as? String, "2025")
        XCTAssertEqual(app.textFields[prefix + "-start-input"].value as? String, "2026-03-07")
        XCTAssertEqual(app.textFields[prefix + "-end-input"].value as? String, "2026-03-09")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rangeApply.waitForNonExistence(timeout: 5))
        if !dates.exists { filters.click() }
        XCTAssertTrue(dates.waitForExistence(timeout: 5))
        XCTAssertFalse(appliedDates.exists)
        dates.click()
        replaceRangeText(app.textFields[prefix + "-start-input"], with: "2026-03-07")
        replaceRangeText(app.textFields[prefix + "-end-input"], with: "2026-03-09")
        XCTAssertTrue(rangeApply.isEnabled)
        rangeApply.click()
        XCTAssertTrue(filterApply.waitForExistence(timeout: 5))
        XCTAssertFalse(appliedDates.exists, "Range Apply changes only the filter draft.")
        filterApply.click()
        XCTAssertTrue(appliedDates.waitForExistence(timeout: 5))
        XCTAssertTrue(appliedDates.label.contains("2026-03-07"))
        XCTAssertTrue(appliedDates.label.contains("2026-03-09"))
    }

    @MainActor
    private func replaceRangeText(_ field: XCUIElement, with value: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(value)
    }

    @MainActor
    func testDatePopoverKeyboardFocusCannotReachBackgroundClock() throws {
        let app = try runningApp()
        defer { app.terminate() }
        toggleFixture(app)

        let timeID = "preview-time"
        let timeButton = app.buttons[timeID]
        XCTAssertTrue(timeButton.waitForExistence(timeout: 5))
        expectTimeValue(app, timeID, "23:59:58")

        let date = app.buttons["preview-date"]
        date.click()
        let marchNine = app.buttons["ledger-calendar-day-2026-03-09"]
        XCTAssertTrue(marchNine.waitForExistence(timeout: 5))
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey(.tab, modifierFlags: .shift)
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(marchNine.waitForNonExistence(timeout: 5))
        label(app, "preview-date", contains: "2026-03-02")
        expectTimeValue(app, timeID, "23:59:58")

        // Reopen from the restored trigger without clicking it.
        app.typeKey(.space, modifierFlags: [])
        let marchTwo = app.buttons["ledger-calendar-day-2026-03-02"]
        XCTAssertTrue(marchTwo.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(marchTwo.waitForNonExistence(timeout: 5))

        let range = app.buttons["preview-date-range"]
        range.click()
        let februaryTwentySeven = app.buttons["ledger-calendar-day-2026-02-27"]
        XCTAssertTrue(februaryTwentySeven.waitForExistence(timeout: 5))
        app.typeKey(.tab, modifierFlags: .shift)
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        label(app, "preview-date-range-start", contains: "2026-02-20")
        label(app, "preview-date-range-end", contains: "2026-03-01")
        XCTAssertTrue(app.buttons["preview-date-range-endpoint-end"].isSelected)
        app.typeKey(.downArrow, modifierFlags: [])
        label(app, "preview-date-range-end", contains: "2026-03-01")
        app.typeKey(.return, modifierFlags: [])
        label(app, "preview-date-range-start", contains: "2026-02-20")
        label(app, "preview-date-range-end", contains: "2026-03-08")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(februaryTwentySeven.waitForNonExistence(timeout: 5))
        label(app, "preview-date-range", contains: "2026-02-27")
        label(app, "preview-date-range", contains: "2026-03-01")
        expectTimeValue(app, timeID, "23:59:58")

        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(februaryTwentySeven.waitForExistence(timeout: 5))
        label(app, "preview-date-range-start", contains: "2026-02-27")
        label(app, "preview-date-range-end", contains: "2026-03-01")
        app.buttons["preview-date-range-apply"].click()
        XCTAssertTrue(februaryTwentySeven.waitForNonExistence(timeout: 5))
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(februaryTwentySeven.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(februaryTwentySeven.waitForNonExistence(timeout: 5))
        expectTimeValue(app, timeID, "23:59:58")

        let dateTime = app.buttons["preview-date-time"]
        let committedTime = try XCTUnwrap(dateTime.value as? String)
        dateTime.click()
        let marchSeven = app.buttons["ledger-calendar-day-2026-03-07"]
        XCTAssertTrue(marchSeven.waitForExistence(timeout: 5))
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey(.tab, modifierFlags: .shift)
        app.typeKey(.upArrow, modifierFlags: [])
        let februaryTwentyEight = app.buttons["ledger-calendar-day-2026-02-28"]
        XCTAssertTrue(februaryTwentyEight.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(februaryTwentyEight.waitForNonExistence(timeout: 5))
        XCTAssertEqual(dateTime.value as? String, committedTime)
        expectTimeValue(app, timeID, "23:59:58")
    }

    @MainActor
    func testSimplifiedChineseTimeEditorsUseTwelveHourDial() throws {
        let app = try runningApp()
        defer { app.terminate() }
        let appPath = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_APP"])
        let resources = try XCTUnwrap(Bundle(path: appPath))
        let language = try XCTUnwrap(resources.url(forResource: "zh-Hans", withExtension: "lproj"))
        let localized = try XCTUnwrap(Bundle(url: language))

        app.buttons["sidebar-settings"].click()
        let format = app.popUpButtons["settings-timeFormat"]
        XCTAssertTrue(format.waitForExistence(timeout: 8))
        let settings = app.scrollViews["settings-scroll"]
        for _ in 0..<4 where format.frame.isEmpty || !settings.frame.contains(format.frame) {
            settings.scroll(byDeltaX: 0, deltaY: -300)
        }
        format.click()
        let twelveHour = localized.localizedString(forKey: "catalog.preferences.time.12h", value: nil, table: nil)
        let option = app.menuItems[twelveHour].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.click()
        let save = app.buttons["settings-save"]
        if save.isEnabled {
            save.click()
            let notice = app.descendants(matching: .any)["settings-notice"]
            XCTAssertTrue(notice.waitForExistence(timeout: 5))
        }

        toggleFixture(app)
        let dateTime = app.buttons["preview-date-time"]
        XCTAssertTrue(dateTime.waitForExistence(timeout: 5))
        expectTimeValue(app, "preview-time", "11:59:58 下午")

        let savedTimestamp = try XCTUnwrap(dateTime.value as? String)
        dateTime.click()
        expectTimeValue(app, "preview-date-time-time", "2:30:45 上午")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["preview-date-time-time"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(dateTime.value as? String, savedTimestamp)

        toggleFixture(app)
        app.buttons["sidebar-transactions"].click()
        let record = app.descendants(matching: .any)["ledger-new"].firstMatch
        XCTAssertTrue(record.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        record.click()
        let moneyInLabel = localized.localizedString(forKey: "catalog.ledger.action.recordIncome", value: nil, table: nil)
        let moneyIn = app.menuItems.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                         "ledger-post-money_added", moneyInLabel)).firstMatch
        XCTAssertTrue(moneyIn.waitForExistence(timeout: 5))
        moneyIn.click()
        let trigger = app.buttons["ledger-entry-time"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 8))
        if !trigger.isHittable {
            let form = app.scrollViews.containing(.any, identifier: "ledger-entry-time").firstMatch
            XCTAssertTrue(form.exists)
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.7))
                .scroll(byDeltaX: 0, deltaY: -425)
        }
        let initialDisplay = try XCTUnwrap(trigger.value as? String)
        XCTAssertTrue(initialDisplay.contains("上午") || initialDisplay.contains("下午"),
                      "The production Ledger time editor must also use 12-hour format")
        let timeToken = try XCTUnwrap(initialDisplay.split(separator: " ").first)
        let seconds = try XCTUnwrap(timeToken.split(separator: ":").last.map(String.init))
        let dialID = "ledger-entry-time-dial"
        let face = app.descendants(matching: .any)[dialID + "-face"].firstMatch
        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        let afternoon = app.descendants(matching: .any)[dialID + "-period-true"].firstMatch
        let morning = app.descendants(matching: .any)[dialID + "-period-false"].firstMatch
        afternoon.click()
        clockPoint(on: face, spoke: 0, count: 12).click()
        app.descendants(matching: .any)[dialID + "-mode-hour"].firstMatch.click()
        label(app, dialID + "-face", contains: "12 下午")
        morning.click()
        label(app, dialID + "-face", contains: "12 上午")
        app.buttons[dialID + "-apply"].click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        label(app, "ledger-entry-time", contains: "12:")
        label(app, "ledger-entry-time", contains: ":" + seconds)
        label(app, "ledger-entry-time", contains: "上午")

        app.buttons["ledger-entry-cancel"].click()
        XCTAssertTrue(trigger.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testWindowCommandsPreserveLedgerDraft() throws {
        let app = try runningApp()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar-accounts"].waitForExistence(timeout: 8))
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForExistence(timeout: 8))
        app.typeKey("n", modifierFlags: .command)
        let note = app.textFields["ledger-entry-note"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.click()
        note.typeText("draft89")
        for shortcut in ["1", "n", "["] {
            app.typeKey(shortcut, modifierFlags: .command)
            XCTAssertTrue(note.exists)
            XCTAssertEqual(note.value as? String, "draft89")
        }

        app.buttons["ledger-entry-cancel"].click()
        XCTAssertTrue(note.waitForNonExistence(timeout: 5))
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(app.scrollViews["accounts-list"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLedgerClockDialWritesDateAndSeconds() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-transactions"].click()
        let record = app.descendants(matching: .any)["ledger-new"].firstMatch
        XCTAssertTrue(record.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        record.click()
        let moneyIn = app.menuItems.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                         "ledger-post-money_added", "Record Income")).firstMatch
        XCTAssertTrue(moneyIn.waitForExistence(timeout: 5))
        moneyIn.click()

        let account = app.buttons["ledger-entry-account"]
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.click()
        let search = app.searchFields["ledger-entry-account-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText("Savings Bank B")
        let savings = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                        "ledger-entry-account-row-", "Savings")).firstMatch
        XCTAssertTrue(savings.waitForExistence(timeout: 5))
        savings.click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        label(app, "ledger-entry-account", contains: "Savings")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(search.waitForExistence(timeout: 5), "Closing returns keyboard focus to the account picker.")
        search.click()
        search.typeText("Zero balance")
        let zeroBalance = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                           "ledger-entry-account-row-", "Zero balance")).firstMatch
        XCTAssertTrue(zeroBalance.waitForExistence(timeout: 5))
        app.typeKey(.downArrow, modifierFlags: [])
        label(app, "ledger-entry-account", contains: "Savings")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        label(app, "ledger-entry-account", contains: "Zero balance")
        let amount = app.textFields["ledger-entry-amount"]
        amount.click()
        amount.typeText("0.01")

        let date = app.buttons["ledger-entry-date"]
        if !date.isHittable {
            let form = app.scrollViews.containing(.any, identifier: "ledger-entry-time").firstMatch
            XCTAssertTrue(form.exists)
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.7))
                .scroll(byDeltaX: 0, deltaY: -425)
        }
        let originalDay = try XCTUnwrap(date.value as? String)
        let isoDay = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash)
        let previousDay = try isoDay.parse(originalDay).addingTimeInterval(-86_400).formatted(isoDay)
        date.click()
        XCTAssertTrue(app.staticTexts["ledger-calendar-month"].waitForExistence(timeout: 5))
        let day = app.buttons["ledger-calendar-day-" + previousDay]
        if !day.exists {
            app.buttons["Previous month"].firstMatch.click()
        }
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.click()
        label(app, "ledger-entry-date", contains: previousDay)

        let prefix = "ledger-entry-time"
        let trigger = app.buttons[prefix]
        let initialTime = try XCTUnwrap(trigger.value as? String)
        let initialSeconds = try XCTUnwrap(initialTime.split(separator: ":").last.map(String.init))
        let dialID = prefix + "-dial"
        let face = app.descendants(matching: .any)[dialID + "-face"].firstMatch
        let hourMode = app.descendants(matching: .any)[dialID + "-mode-hour"].firstMatch

        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        XCTAssertEqual(face.label, "Hour")
        clockPoint(on: face, spoke: 0, count: 12, radius: 0.265).click()
        XCTAssertEqual(face.label, "Minute")
        hourMode.click()
        label(app, dialID + "-face", contains: "00")
        app.buttons[dialID + "-cancel"].click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        expectTimeValue(app, prefix, initialTime)

        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        clockPoint(on: face, spoke: 0, count: 12).click()
        hourMode.click()
        label(app, dialID + "-face", contains: "12")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        expectTimeValue(app, prefix, initialTime)

        trigger.click()
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        clockPoint(on: face, spoke: 11, count: 12, radius: 0.265).click()
        XCTAssertEqual(face.label, "Minute")
        let dragStart = clockPoint(on: face, spoke: 55, count: 60)
        dragStart.click(forDuration: 0.1, thenDragTo: clockPoint(on: face, spoke: 59, count: 60))
        XCTAssertEqual(face.label, "Second")
        label(app, dialID + "-face", contains: initialSeconds)
        clockPoint(on: face, spoke: 59, count: 60).click()
        XCTAssertEqual(face.label, "Second")
        label(app, dialID + "-face", contains: "59")
        app.buttons[dialID + "-apply"].click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        expectTimeValue(app, prefix, "23:59:59")
        label(app, "ledger-entry-date", contains: previousDay)

        app.buttons["ledger-entry-preview"].click()
        let expectedTimestamp = previousDay + " 23:59:59"
        label(app, "ledger-entry-review-time", contains: expectedTimestamp)
        label(app, "ledger-entry-review-cash-flow", contains: "Counts as income in wealth reports.")
        app.buttons["ledger-entry-confirm"].click()
        XCTAssertTrue(trigger.waitForNonExistence(timeout: 8))
        let details = app.descendants(matching: .any)["ledger-record-details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        XCTAssertTrue(details.staticTexts[previousDay].exists)
        XCTAssertTrue(details.staticTexts["23:59"].exists)

        let actions = app.descendants(matching: .any)["ledger-actions"].firstMatch
        actions.click()
        let fix = app.menuItems.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                      "ledger-fix", "Correct Activity")).firstMatch
        XCTAssertTrue(fix.waitForExistence(timeout: 5))
        fix.click()
        label(app, "ledger-entry-date", contains: expectedTimestamp)
        XCTAssertFalse(trigger.exists)
        app.buttons["ledger-entry-cancel"].click()
    }

    @MainActor
    private func openInvestmentPostingMenu(_ app: XCUIApplication) {
        let menu = app.menuItems.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                      "ledger-post-investments", "Investment Transactions")).firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.hover()
    }

    @MainActor
    func testInvestmentEntryClockDialPreservesDayAndSeconds() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.buttons["sidebar-transactions"].click()
        let record = app.descendants(matching: .any)["ledger-new"].firstMatch
        XCTAssertTrue(record.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        record.click()
        openInvestmentPostingMenu(app)
        let buy = app.menuItems["Buy"].firstMatch
        XCTAssertTrue(buy.waitForExistence(timeout: 5))
        buy.click()

        let date = app.buttons["investment-entry-date"]
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        let day = try XCTUnwrap(date.value as? String)
        let prefix = "investment-entry-time"
        let trigger = app.buttons[prefix]
        if !trigger.isHittable {
            let form = app.scrollViews.containing(.any, identifier: prefix).firstMatch
            XCTAssertTrue(form.exists)
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.7))
                .scroll(byDeltaX: 0, deltaY: -425)
        }
        let initialTime = try XCTUnwrap(trigger.value as? String)
        let seconds = try XCTUnwrap(initialTime.split(separator: ":").last.map(String.init))
        trigger.click()
        let face = app.descendants(matching: .any)[prefix + "-dial-face"].firstMatch
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        clockPoint(on: face, spoke: 11, count: 12, radius: 0.265).click()
        clockPoint(on: face, spoke: 59, count: 60).click()
        XCTAssertEqual(face.label, "Second")
        label(app, prefix + "-dial-face", contains: seconds)
        app.buttons[prefix + "-dial-apply"].click()
        XCTAssertTrue(face.waitForNonExistence(timeout: 5))
        expectTimeValue(app, prefix, "23:59:" + seconds)
        XCTAssertEqual(date.value as? String, day)
        app.buttons["investment-entry-cancel"].click()
        XCTAssertTrue(date.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func clockPoint(on dial: XCUIElement, spoke: Int, count: Int, radius: CGFloat = 0.413) -> XCUICoordinate {
        let angle = CGFloat(spoke) * 2 * .pi / CGFloat(count)
        return dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5 + radius * sin(angle),
                                                               dy: 0.5 - radius * cos(angle)))
    }

    @MainActor
    func testLedgerListShowsAlignedColumnsAndCompactAmounts() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        let window = app.windows.firstMatch
        app.buttons["sidebar-transactions"].click()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledger-row-")).firstMatch
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let columns = app.descendants(matching: .any)["ledger-list-columns"].firstMatch
        XCTAssertTrue(columns.staticTexts["Activity type"].exists)
        XCTAssertTrue(columns.staticTexts["Amount / Quantity"].exists)
        XCTAssertEqual(columns.frame.maxX, row.frame.maxX - 13, accuracy: 2)
        XCTAssertTrue(row.label.contains("Money In, Savings, +CN¥\u{00A0}0.01"))
        XCTAssertFalse(row.label.contains("Bank B"))

        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -1, dy: 0))
        edge.click(forDuration: 0.15, thenDragTo: edge.withOffset(CGVector(dx: 540 - window.frame.width, dy: 0)))
        XCTAssertTrue(app.scrollViews["ledger-compact-list"].waitForExistence(timeout: 8))
        XCTAssertFalse(columns.exists)
        XCTAssertTrue(row.label.contains("Money In, Savings, +CN¥\u{00A0}0.01"))
    }

    @MainActor
    func testLedgerListKeepsItsColumnsWhenOpeningSplitDetail() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        let window = app.windows.firstMatch
        let targetWidth: CGFloat = 1442
        let screen = try XCTUnwrap(NSScreen.main, "This test requires a graphical macOS session.")
        try XCTSkipIf(screen.visibleFrame.width < targetWidth + 8, "The split regression requires a 1442-point window.")

        // Grow from both edges to keep the resize gestures inside the display.
        let left = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 1, dy: 0))
        let leftGrowth = window.frame.minX - screen.visibleFrame.minX - 4
        if leftGrowth > 0 && window.frame.width < targetWidth {
            left.click(forDuration: 0.15, thenDragTo: left.withOffset(
                CGVector(dx: -min(leftGrowth, targetWidth - window.frame.width), dy: 0)
            ))
        }
        let right = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -1, dy: 0))
        if abs(window.frame.width - targetWidth) > 2 {
            right.click(forDuration: 0.15, thenDragTo: right.withOffset(CGVector(dx: targetWidth - window.frame.width, dy: 0)))
        }
        XCTAssertEqual(window.frame.width, targetWidth, accuracy: 4)

        app.buttons["sidebar-transactions"].click()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledger-row-")).firstMatch
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let leading = row.frame.minX
        let trailing = row.frame.maxX
        let columns = app.descendants(matching: .any)["ledger-list-columns"].firstMatch
        let pane = app.descendants(matching: .any)["ledger-detail-pane"].firstMatch
        let detail = pane.descendants(matching: .any)["ledger-record-details"].firstMatch
        let close = app.buttons["ledger-detail-close"]

        for _ in 0..<2 {
            row.click()
            XCTAssertTrue(detail.waitForExistence(timeout: 8))
            XCTAssertEqual(pane.frame.width, 432, accuracy: 2)
            XCTAssertEqual(row.frame.minX, leading, accuracy: 2)
            XCTAssertEqual(row.frame.maxX, trailing - pane.frame.width - 1, accuracy: 2)
            XCTAssertLessThan(row.frame.maxX, pane.frame.minX)
            XCTAssertEqual(columns.frame.minX, row.frame.minX + 13, accuracy: 2)
            XCTAssertEqual(columns.frame.maxX, row.frame.maxX - 13, accuracy: 2)

            close.click()
            XCTAssertTrue(pane.waitForNonExistence(timeout: 8))
            XCTAssertEqual(row.frame.maxX, trailing, accuracy: 2)
        }
    }

    @MainActor
    func testLedgerPointerOpensCorrectRecordInRegularWindow() throws {
        try checkLedgerPointerSelection(width: 1050, listID: "ledger-table")
    }

    @MainActor
    func testLedgerPointerOpensCorrectRecordInCompactWindow() throws {
        try checkLedgerPointerSelection(width: 480, listID: "ledger-compact-list")
    }

    @MainActor
    private func checkLedgerPointerSelection(width: CGFloat, listID: String) throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        XCTAssertEqual(app.windows.firstMatch.frame.width, width, accuracy: 4)
        let ledger = app.buttons["sidebar-transactions"]
        let list = app.scrollViews[listID]
        let headings = list.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledger-day-"))
        let details = app.descendants(matching: .any)["ledger-detail-overlay"].firstMatch
        let record = details.descendants(matching: .any)["ledger-record-details"].firstMatch
        let close = app.buttons["ledger-detail-back"]
        let noteSuffix = " with a transaction note that wraps when the activity list shares the window with a detail pane."
        let firstNote = "Synthetic scroll deposit 015" + noteSuffix
        let nextDayNote = "Synthetic scroll deposit 030" + noteSuffix

        func row(_ note: String) -> XCUIElement {
            list.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                              "ledger-row-", note)).firstMatch
        }

        func checkAndClose(_ target: XCUIElement, note: String, nearHeading: Bool) {
            XCTAssertTrue(target.waitForExistence(timeout: 8), note)
            let frame = target.frame
            XCTAssertTrue(list.frame.contains(frame), "\(note) at \(frame) must be inside \(list.frame)")
            if nearHeading {
                let precedingHeading = headings.allElementsBoundByIndex.contains { heading in
                    let gap = frame.minY - heading.frame.maxY
                    return gap >= -1 && gap < 20
                }
                XCTAssertTrue(precedingHeading, "\(note) must sit directly beneath its date heading")
            }

            // Send a physical click to the row rather than using XCTest's button hit point.
            let window = app.windows.firstMatch
            let origin = window.frame.origin
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - origin.x, dy: (nearHeading ? frame.minY + 8 : frame.midY) - origin.y)
            ).click()
            XCTAssertTrue(record.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", note, note))
                .firstMatch.waitForExistence(timeout: 8), "The detail must show \(note)")
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.click()
            XCTAssertTrue(details.waitForNonExistence(timeout: 8))
        }

        ledger.click()
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        let firstRow = row(firstNote)
        XCTAssertTrue(firstRow.waitForExistence(timeout: 8))
        XCTAssertEqual(list.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledger-row-"))
            .firstMatch.identifier, firstRow.identifier)
        checkAndClose(firstRow, note: firstNote, nearHeading: true)

        let nextDayRow = row(nextDayNote)
        for _ in 0..<10 {
            if nextDayRow.exists {
                let viewport = list.frame
                let target = nextDayRow.frame
                if !target.isEmpty, viewport.contains(target), target.midY <= viewport.midY { break }
            }
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.66))
                .scroll(byDeltaX: 0, deltaY: -140)
        }
        checkAndClose(nextDayRow, note: nextDayNote, nearHeading: true)

        let accounts = app.buttons["sidebar-accounts"]
        accounts.click()
        XCTAssertTrue(accounts.wait(for: \.isSelected, toEqual: true, timeout: 8))
        ledger.click()
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        let restoredRow = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            nextDayRow.exists && list.frame.contains(nextDayRow.frame)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredRow], timeout: 8), .completed)
        checkAndClose(nextDayRow, note: nextDayNote, nearHeading: false)
    }

    @MainActor
    func testLedgerRecordDetailsFillOverlayAndSplitPane() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        let window = app.windows.firstMatch
        app.buttons["sidebar-transactions"].click()
        let list = app.scrollViews["ledger-table"]
        let note = "Synthetic paging deposit 61"
        let row = list.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                   "ledger-row-", note)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(list.frame.contains(row.frame))
        center(row, in: app).click()

        let record = app.descendants(matching: .any)["ledger-record-details"].firstMatch
        let overlay = app.descendants(matching: .any)["ledger-detail-overlay"].firstMatch
        let pane = app.descendants(matching: .any)["ledger-detail-pane"].firstMatch
        let account = app.links.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledger-account-")).firstMatch
        let result = app.descendants(matching: .any)["ledger-resulting-balances"].firstMatch

        func checkRecordFillsDetail(_ detail: XCUIElement, inset: CGFloat,
                                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(record.waitForExistence(timeout: 8), file: file, line: line)
            XCTAssertEqual(record.frame.minX - detail.frame.minX, inset, accuracy: 2, file: file, line: line)
            XCTAssertEqual(detail.frame.maxX - record.frame.maxX, inset, accuracy: 2, file: file, line: line)
            XCTAssertTrue(account.exists, file: file, line: line)
            XCTAssertEqual(account.label, "Savings", file: file, line: line)
            let accountLabel = detail.staticTexts[account.identifier + "-label"]
            XCTAssertEqual(accountLabel.frame.midY, account.frame.midY, accuracy: 2, file: file, line: line)
            XCTAssertEqual(account.frame.maxX, record.frame.maxX - 19, accuracy: 2, file: file, line: line)
        }

        XCTAssertTrue(overlay.waitForExistence(timeout: 8))
        XCTAssertTrue(record.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", note, note))
            .firstMatch.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(overlay.frame.width, 660, "Exercise the original capped layout.")
        checkRecordFillsDetail(overlay, inset: 20)
        XCTAssertTrue(result.staticTexts["Account balance"].exists)

        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -1, dy: 0))
        edge.click(forDuration: 0.15, thenDragTo: edge.withOffset(CGVector(dx: 1280 - window.frame.width, dy: 0)))
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        XCTAssertEqual(pane.frame.width, 432, accuracy: 2)
        checkRecordFillsDetail(pane, inset: 16)
        account.click()
        XCTAssertTrue(app.buttons["sidebar-accounts"].wait(for: \.isSelected, toEqual: true, timeout: 8))

        let actions = app.menuButtons["account-actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        actions.click()
        app.menuItems["Edit Account"].click()
        let name = app.textFields["account-editor-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeKey("a", modifierFlags: .command)
        let longName = "Synthetic Reserve Funding Account for Long Term Household Savings"
        name.typeText(longName)
        app.buttons["account-editor-save"].click()
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))

        app.buttons["navigation-back"].click()
        XCTAssertTrue(account.wait(for: \.label, toEqual: longName, timeout: 8))
        let accountLabel = pane.staticTexts[account.identifier + "-label"]
        XCTAssertEqual(account.frame.minY, accountLabel.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(account.frame.height, accountLabel.frame.height + 5)
        XCTAssertEqual(account.frame.maxX, record.frame.maxX - 19, accuracy: 2)
        account.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.80)).click()
        XCTAssertTrue(app.buttons["sidebar-accounts"].wait(for: \.isSelected, toEqual: true, timeout: 8))
    }

    @MainActor
    func testAccountAndLedgerRecordMenusOpenTheCorrectEditors() throws {
        let app = try runningApp()
        defer { app.terminate() }

        func choose(_ item: String, label: String, from menu: String) {
            let trigger = app.descendants(matching: .any)[menu].firstMatch
            XCTAssertTrue(trigger.wait(for: \.isEnabled, toEqual: true, timeout: 8))
            trigger.click()
            if item == "ledger-post-transfer" || item == "ledger-post-adjust" { openInvestmentPostingMenu(app) }
            let action = app.menuItems.matching(NSPredicate(format: "identifier == %@ OR label == %@", item, label)).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            action.click()
        }

        func save(_ value: String, expectedBalance: String, in form: XCUIElement) {
            let amount = app.textFields["ledger-entry-amount"]
            XCTAssertTrue(amount.waitForExistence(timeout: 5))
            amount.click()
            amount.typeText(value)
            app.buttons["ledger-entry-preview"].click()
            let review = app.descendants(matching: .any)["ledger-entry-review"].firstMatch
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            let balance = review.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", expectedBalance)).firstMatch
            XCTAssertTrue(balance.exists)
            app.buttons["ledger-entry-confirm"].click()
            XCTAssertTrue(form.waitForNonExistence(timeout: 5))
        }

        func savedDetail(_ title: String) -> XCUIElement {
            let detail = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier IN %@", ["ledger-detail", "ledger-detail-overlay", "ledger-detail-pane"]
            )).firstMatch
            XCTAssertTrue(detail.waitForExistence(timeout: 8))
            XCTAssertTrue(detail.staticTexts[title].firstMatch.waitForExistence(timeout: 8))
            return detail
        }

        func closeBlockingDetail() {
            let menu = app.descendants(matching: .any)["ledger-new"].firstMatch
            if !menu.isHittable {
                let back = app.buttons["ledger-detail-back"]
                XCTAssertTrue(back.waitForExistence(timeout: 5))
                back.click()
            }
            XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 8))
        }

        func type(_ value: String, in field: String) {
            let input = app.textFields[field]
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.click()
            input.typeText(value)
        }

        func pick(_ title: String, from picker: String, inAccount account: String? = nil) {
            let button = app.buttons[picker]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.click()
            let search = app.searchFields[picker + "-search"]
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            search.click()
            search.typeText(title)
            let predicate = if let account {
                NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@ AND value CONTAINS %@",
                            picker + "-row-", title, account)
            } else {
                NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", picker + "-row-", title)
            }
            let row = app.buttons.matching(predicate).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.click()
            XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        }

        func expectQuantity(_ value: String, in group: XCUIElement) {
            let quantity = group.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ OR value == %@ OR label ENDSWITH %@", value, value, ", " + value
            )).firstMatch
            XCTAssertTrue(quantity.waitForExistence(timeout: 5), "Missing exact quantity \(value)")
        }

        func investmentReview(holdingCount: Int) -> XCUIElement {
            app.buttons["investment-entry-preview"].click()
            let review = app.descendants(matching: .any)["investment-entry-review"].firstMatch
            XCTAssertTrue(review.waitForExistence(timeout: 8))
            XCTAssertTrue(review.staticTexts["This activity does not move cash."].firstMatch.exists)
            XCTAssertEqual(review.descendants(matching: .any)
                .matching(identifier: "investment-entry-review-holding_quantity").count, holdingCount)
            XCTAssertFalse(review.descendants(matching: .any)["investment-entry-review-account_cash"].firstMatch.exists)
            return review
        }

        func expectResult(_ values: [String], title: String) {
            let detail = savedDetail(title)
            let balances = detail.descendants(matching: .any)["ledger-resulting-balances"].firstMatch
            XCTAssertTrue(balances.waitForExistence(timeout: 8))
            for value in values { expectQuantity(value, in: balances) }
        }

        app.buttons["sidebar-accounts"].click()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                    "account-row-", "Credit card")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.click()
        choose("account-post-card_purchase", label: "Credit card purchase", from: "account-record-activity")
        let purchase = app.descendants(matching: .any)["ledger-entry-kind"].firstMatch
        XCTAssertTrue(purchase.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Credit card purchase"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Credit card"].firstMatch.exists)
        XCTAssertFalse(app.buttons["ledger-entry-account"].exists)
        save("0.1234", expectedBalance: "−US$\u{00A0}1.1234", in: purchase)

        app.buttons["sidebar-transactions"].click()
        choose("ledger-post-card_refund", label: "Credit card refund", from: "ledger-new")
        let refund = app.descendants(matching: .any)["ledger-entry-kind"].firstMatch
        XCTAssertTrue(refund.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Credit card refund"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["ledger-entry-account"].firstMatch.exists)
        save("0.0123", expectedBalance: "−US$\u{00A0}1.1111", in: refund)
        _ = savedDetail("Credit card refund")
        closeBlockingDetail()

        let instrument = "Synthetic Equity A"
        let reserve = "Synthetic reserve brokerage"
        choose("ledger-post-transfer", label: "Position Transfer", from: "ledger-new")
        pick(instrument, from: "investment-entry-holding", inAccount: "Savings")
        pick(reserve, from: "investment-entry-destination")
        type("0.25", in: "investment-entry-quantity")
        let transfer = investmentReview(holdingCount: 2)
        expectQuantity("0.75", in: transfer)
        expectQuantity("0.25", in: transfer)
        app.buttons["investment-entry-confirm"].click()
        XCTAssertTrue(transfer.waitForNonExistence(timeout: 8))
        expectResult(["0.75", "0.25"], title: "Position Transfer")
        closeBlockingDetail()

        choose("ledger-post-adjust", label: "Adjust Quantity", from: "ledger-new")
        pick(instrument, from: "investment-entry-holding", inAccount: reserve)
        let cost = app.textFields["investment-entry-cost"]
        XCTAssertTrue(cost.waitForExistence(timeout: 5))
        XCTAssertEqual(cost.label, "Unit cost")
        let costHint = app.staticTexts["Required if the ledger cannot resolve an existing cost basis."].firstMatch
        XCTAssertTrue(costHint.exists)
        type("0.10", in: "investment-entry-quantity")
        app.buttons["investment-entry-preview"].click()
        let issue = app.descendants(matching: .any)["investment-entry-error"].firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 8))
        XCTAssertTrue(issue.label.contains("Enter the cost per unit."))
        XCTAssertFalse(app.buttons["investment-entry-confirm"].exists)
        app.typeText("8.125")
        XCTAssertEqual(cost.value as? String, "8.125")
        let increase = investmentReview(holdingCount: 1)
        expectQuantity("0.35", in: increase)
        app.buttons["investment-entry-confirm"].click()
        XCTAssertTrue(increase.waitForNonExistence(timeout: 8))
        expectResult(["0.35"], title: "Adjust Quantity")
        closeBlockingDetail()

        choose("ledger-post-adjust", label: "Adjust Quantity", from: "ledger-new")
        pick(instrument, from: "investment-entry-holding", inAccount: reserve)
        let direction = app.popUpButtons["investment-entry-direction"]
        XCTAssertTrue(direction.waitForExistence(timeout: 5))
        direction.click()
        app.menuItems["Remove quantity"].firstMatch.click()
        XCTAssertTrue(cost.waitForNonExistence(timeout: 5))
        type("0.05", in: "investment-entry-quantity")
        let decrease = investmentReview(holdingCount: 1)
        expectQuantity("0.3", in: decrease)
        app.buttons["investment-entry-cancel"].click()
        XCTAssertTrue(decrease.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func expectTimeValue(_ app: XCUIApplication, _ identifier: String, _ value: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let field = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), identifier, file: file, line: line)
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed,
                       "\(identifier) should be \(value), got \(String(describing: field.value))", file: file, line: line)
    }

    @MainActor
    func testAccountCatalogReviewsExactInputAndRetriesWithoutLedger() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-unconfigured", contains: "No ledger selected")
        toggleFixture(app)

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
        toggleFixture(app)
        toggleFixture(app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "catalog-account-success").firstMatch.exists)
    }

    @MainActor
    func testLedgerCatalogRetainsFiltersAndSelectionAtBothSampleSizes() async throws {
        let app = try runningApp()
        defer { app.terminate() }
        label(app, "overview-unconfigured", contains: "No ledger selected")
        toggleFixture(app)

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
            let amount = "CN¥\u{00A0}0.00000002"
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
    private func chartExample(check: (XCUIApplication, Bundle, String) throws -> Void) throws {
        let app = try runningApp()
        defer { app.terminate() }
        let env = ProcessInfo.processInfo.environment
        let locale = try XCTUnwrap(env["NATIVE_CHART_LOCALE"])
        let appPath = try XCTUnwrap(env["NATIVE_OVERVIEW_QA_APP"])
        let bundle = try XCTUnwrap(Bundle(path: appPath))
        let resource = try XCTUnwrap(bundle.url(forResource: locale, withExtension: "lproj"))
        let localized = try XCTUnwrap(Bundle(url: resource))
        toggleFixture(app)
        try check(app, localized, locale)
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ example: String, _ locale: String) throws {
        if ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_SKIP_SCREENSHOTS"] == "1" { return }
        let file = try directory().appending(path: "screenshots").appending(path: "\(example)-\(locale).png")
        try app.windows.firstMatch.screenshot().pngRepresentation.write(to: file, options: .atomic)
    }

    @MainActor
    private func expectHoverReadout(_ expected: [String]) throws {
        guard ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_HOVER_EVIDENCE"] == "1" else { return }
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["NATIVE_OVERVIEW_QA_CAPTURE"])
        let file = URL(filePath: path + ".hover.txt")
        let predicate = NSPredicate { _, _ in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
            return expected.isEmpty ? text.isEmpty : expected.allSatisfy { text.contains($0) }
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5),
                       .completed, "Hover readout did not match \(expected) in \(file.path)")
    }

    @MainActor
    private func center(_ element: XCUIElement, in app: XCUIApplication) -> XCUICoordinate {
        let window = app.windows.firstMatch
        let frame = element.frame
        let origin = window.frame.origin
        return window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - origin.x, dy: frame.midY - origin.y))
    }

    @MainActor
    func testTrendHover() throws {
        try chartExample { app, localized, locale in
            let trend = app.descendants(matching: .any).matching(identifier: "net-worth-chart").firstMatch
            XCTAssertTrue(trend.waitForExistence(timeout: 5))
            trend.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.38)).hover()
            try expectHoverReadout(["2026-11-30", "Unavailable"])
            try capture(app, "trend-hover-missing", locale)
            app.disclosureTriangles["chart-data-toggle"].hover()
            try expectHoverReadout([])
            try capture(app, "trend-hover-exit", locale)

        }
    }

    @MainActor
    func testLongChartTableKeepsItsHeaderVisible() throws {
        try chartExample { app, localized, _ in
            let table = app.descendants(matching: .any)["chart-data-table"].firstMatch
            XCTAssertTrue(table.waitForExistence(timeout: 8))
            let scroller = table.scrollViews["chart-data-table-scroll"]
            XCTAssertTrue(scroller.exists)
            let title = localized.localizedString(forKey: "catalog.charts.item", value: nil, table: nil)
            let header = table.buttons[title]
            XCTAssertTrue(header.isHittable)
            let valueTitle = localized.localizedString(forKey: "catalog.charts.value", value: nil, table: nil)
            let valueHeader = table.buttons[valueTitle]
            let firstValue = scroller.descendants(matching: .any)["chart-value-1"].firstMatch
            XCTAssertTrue(firstValue.isHittable)
            XCTAssertEqual(valueHeader.frame.maxX, firstValue.frame.maxX, accuracy: 2)
            XCTAssertGreaterThanOrEqual(scroller.frame.maxX - firstValue.frame.maxX, 26,
                                        "The final value needs room for the scroller and cell padding.")
            let headerTop = header.frame.minY
            XCTAssertTrue(scroller.descendants(matching: .any)["chart-row-1"].firstMatch.isHittable)
            let last = scroller.descendants(matching: .any)["chart-row-60"].firstMatch
            XCTAssertFalse(last.isHittable)
            let body = scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            for _ in 0..<16 where !last.isHittable { body.scroll(byDeltaX: 0, deltaY: -175) }
            XCTAssertTrue(last.isHittable)
            XCTAssertTrue(header.isHittable)
            XCTAssertEqual(header.frame.minY, headerTop, accuracy: 2)
            XCTAssertTrue(table.staticTexts["60 rows"].exists)
        }
    }

    @MainActor
    func testBarsHover() throws {
        try chartExample { app, localized, locale in
            let bars = app.descendants(matching: .any).matching(identifier: "catalog-category-bar-chart").firstMatch
            XCTAssertTrue(bars.waitForExistence(timeout: 5))
            bars.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.27)).hover()
            try expectHoverReadout(["fees", "0"])
            try capture(app, "bars-hover", locale)
            app.disclosureTriangles["chart-data-toggle"].click()
            let feeRow = app.descendants(matching: .any)["chart-row-fees"].firstMatch
            XCTAssertTrue(feeRow.waitForExistence(timeout: 5))
            let copy = localized.localizedString(forKey: "catalog.charts.copyData", value: nil, table: nil)
            XCTAssertTrue(app.buttons[copy].exists)
            app.popUpButtons["catalog-bars-orientation"].click()
            let vertical = localized.localizedString(forKey: "catalog.charts.vertical", value: nil, table: nil)
            app.menuItems[vertical].firstMatch.click()
            let columns = app.descendants(matching: .any)["catalog-category-column-chart"].firstMatch
            XCTAssertTrue(columns.waitForExistence(timeout: 5))
            XCTAssertFalse(bars.exists)
            columns.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.35)).hover()
            try expectHoverReadout(["CN¥"])
        }
    }

    @MainActor
    func testBusinessHoverKeepsHistoryDay() throws {
        let app = try runningApp()
        defer { app.terminate() }
        let overview = app.descendants(matching: .any)["net-worth-chart"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 8))
        let history = app.buttons["sidebar-assetHistory"]
        overview.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.42)).hover()
        try expectHoverReadout(["2026-"])
        overview.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.54)).hover()
        XCTAssertTrue(history.exists)
        history.click()

        let selected = app.buttons["history-selected-day"]
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        let day = try XCTUnwrap(selected.value as? String)
        let concentration = app.descendants(matching: .any)["history-concentration"].firstMatch
        XCTAssertTrue(concentration.waitForExistence(timeout: 8))
        XCTAssertEqual(selected.value as? String, day)
        let previous = app.buttons["history-previous-day"]
        if previous.isEnabled {
            previous.click()
            XCTAssertNotEqual(selected.value as? String, day)
        }
    }

    @MainActor
    func testMaintenanceTabsScrollTheWholePage() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        app.buttons["sidebar-maintenance"].click()

        let summary = app.descendants(matching: .any)["maintenance-summary"].firstMatch
        let title = app.descendants(matching: .any)["page-title"].firstMatch
        let tabs = app.descendants(matching: .any)["maintenance-tabs"].firstMatch
        let quotesTab = tabs.buttons["maintenance-tabs-instruments"]
        let fxTab = tabs.buttons["maintenance-tabs-fx"]

        func checkPage(_ scroll: XCUIElement, controls: XCUIElement) {
            XCTAssertTrue(scroll.waitForExistence(timeout: 8))
            XCTAssertTrue(quotesTab.waitForExistence(timeout: 8))
            XCTAssertTrue(controls.waitForExistence(timeout: 8), controls.debugDescription)
            let tabsY = quotesTab.frame.minY
            let controlsY = controls.frame.minY
            let titleY = title.frame.minY
            XCTAssertLessThan(quotesTab.frame.maxY, controlsY)
            let upperPage = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.20))
            upperPage.scroll(byDeltaX: 0, deltaY: -55)
            XCTAssertTrue(!quotesTab.exists || quotesTab.frame.minY < tabsY - 8)
            XCTAssertLessThan(controls.frame.minY, controlsY - 8)
            XCTAssertEqual(title.frame.minY, titleY, accuracy: 1)

            let lowerPage = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.80))
            lowerPage.scroll(byDeltaX: 0, deltaY: 600)
            XCTAssertEqual(quotesTab.frame.minY, tabsY, accuracy: 2)
        }

        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertEqual(tabs.buttons.allElementsBoundByIndex.map(\.label), ["Data Health", "Instrument Quotes", "FX Rates"])
        XCTAssertLessThan(quotesTab.frame.maxY, summary.frame.minY)
        let severity = app.descendants(matching: .any)["maintenance-severity"].firstMatch
        checkPage(app.scrollViews["maintenance-issues"], controls: severity)
        quotesTab.click()
        let market = app.scrollViews["maintenance-market-list"]
        checkPage(market, controls: app.textFields["maintenance-market-search"])
        XCTAssertFalse(summary.exists)
        XCTAssertTrue(quotesTab.isSelected)
        XCTAssertFalse(app.descendants(matching: .any)["maintenance-market-kind"].firstMatch.exists)
        let addRate = app.buttons["maintenance-add-fx"]
        XCTAssertFalse(addRate.exists)
        let instrumentRows = market.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "maintenance-market-row-instrument:"))
        XCTAssertTrue(instrumentRows.firstMatch.exists)

        fxTab.click()
        XCTAssertTrue(addRate.waitForExistence(timeout: 8))
        XCTAssertTrue(fxTab.isSelected)
        let rateRows = market.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "maintenance-market-row-fx:"))
        XCTAssertTrue(rateRows.firstMatch.exists)
        XCTAssertFalse(instrumentRows.firstMatch.exists)
        XCTAssertFalse(summary.exists)
    }

    @MainActor
    func testMaintenanceMarketRestoresSeparateSearchesAndBackPosition() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        app.buttons["sidebar-maintenance"].click()

        let instruments = app.buttons["maintenance-tabs-instruments"]
        let fx = app.buttons["maintenance-tabs-fx"]
        let search = app.textFields["maintenance-market-search"]
        XCTAssertTrue(instruments.waitForExistence(timeout: 8))
        instruments.click()
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.click()
        search.typeText("Synthetic unpriced")

        fx.click()
        XCTAssertTrue(app.buttons["maintenance-add-fx"].waitForExistence(timeout: 8))
        XCTAssertTrue((search.value as? String ?? "").isEmpty)
        search.click()
        search.typeText("USD")
        instruments.click()
        XCTAssertEqual(search.value as? String, "Synthetic unpriced")
        fx.click()
        XCTAssertEqual(search.value as? String, "USD")
        instruments.click()

        let list = app.scrollViews["maintenance-market-list"]
        let row = list.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Synthetic unpriced equity 10")).firstMatch
        let point = list.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.72))
        for _ in 0..<4 where !row.isHittable { point.scroll(byDeltaX: 0, deltaY: -180) }
        XCTAssertTrue(row.isHittable)
        app.buttons["sidebar-overview"].click()
        app.buttons["navigation-back"].click()
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))

        let later = list.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Synthetic unpriced equity 15")).firstMatch
        for _ in 0..<4 where !later.isHittable { point.scroll(byDeltaX: 0, deltaY: -180) }
        XCTAssertTrue(later.isHittable)
        app.buttons["sidebar-overview"].click()
        app.buttons["navigation-back"].click()
        XCTAssertTrue(later.wait(for: \.isHittable, toEqual: true, timeout: 8))
    }

    @MainActor
    func testMaintenanceRepairProgressLivesInHealthTab() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        app.buttons["sidebar-maintenance"].click()

        let healthTab = app.buttons["maintenance-tabs-health"]
        let marketTab = app.buttons["maintenance-tabs-instruments"]
        let marketSearch = app.textFields["maintenance-market-search"]
        let progress = app.descendants(matching: .any)["maintenance-market-progress"].firstMatch
        XCTAssertTrue(marketTab.waitForExistence(timeout: 8))
        marketTab.click()
        XCTAssertTrue(marketSearch.waitForExistence(timeout: 8))

        app.buttons["maintenance-review-repair"].click()
        let confirm = app.buttons["maintenance-confirm-plan"]
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        confirm.click()

        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        XCTAssertTrue(healthTab.isSelected)
        XCTAssertLessThan(healthTab.frame.maxY, progress.frame.minY)
        marketTab.click()
        XCTAssertTrue(marketSearch.waitForExistence(timeout: 8))
        XCTAssertFalse(progress.exists)
    }

    @MainActor
    func testMaintenanceWorkRowsStayTogetherWhenScrolling() throws {
        let app = try runningApp()
        defer { app.terminate() }
        app.activate()
        toggleFixture(app)
        app.buttons["maintenance-work-details"].click()

        let scroll = app.scrollViews["maintenance-work-scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let issue = scroll.descendants(matching: .any)["maintenance-work-issue-2"].firstMatch
        let firstQuote = scroll.descendants(matching: .any)["maintenance-work-item-0"].firstMatch
        let secondQuote = scroll.descendants(matching: .any)["maintenance-work-item-1"].firstMatch
        let scroller = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        let initialQuoteY = firstQuote.frame.minY
        scroller.scroll(byDeltaX: 0, deltaY: -110)
        XCTAssertLessThan(firstQuote.frame.minY, initialQuoteY - 20)

        func checkAdjacentRows() {
            XCTAssertTrue(issue.exists)
            XCTAssertTrue(firstQuote.exists)
            XCTAssertTrue(secondQuote.exists)
            let sectionGap = firstQuote.frame.minY - issue.frame.maxY
            XCTAssertGreaterThanOrEqual(sectionGap, 0)
            XCTAssertLessThan(sectionGap, 48)
            let quoteGap = secondQuote.frame.minY - firstQuote.frame.maxY
            XCTAssertGreaterThanOrEqual(quoteGap, 0)
            XCTAssertLessThan(quoteGap, 16)
        }

        checkAdjacentRows()
        scroller.scroll(byDeltaX: 0, deltaY: -250)
        scroller.scroll(byDeltaX: 0, deltaY: 250)
        checkAdjacentRows()
    }

    @MainActor
    func testOverviewCompositionLegendAdaptsToWindowWidth() throws {
        let app = try runningApp()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let scroll = app.scrollViews["overview-scroll"]
        let donut = app.descendants(matching: .any)["catalog-category-donut-chart"].firstMatch
        let property = app.buttons["catalog-chart-legend-property"]
        let cash = app.buttons["catalog-chart-legend-cash"]
        let stock = app.buttons["catalog-chart-legend-stock"]

        XCTAssertTrue(scroll.waitForExistence(timeout: 10))

        func revealLegend() {
            for _ in 0..<8 where !stock.isHittable {
                scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.78))
                    .scroll(byDeltaX: 0, deltaY: -180)
            }
            XCTAssertTrue(stock.isHittable)
            XCTAssertTrue(property.exists)
            XCTAssertTrue(cash.exists)
        }

        func resize(to width: CGFloat, expecting expectedWidths: ClosedRange<CGFloat>) {
            let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -1, dy: 0))
            edge.click(forDuration: 0.15, thenDragTo: edge.withOffset(CGVector(dx: width - window.frame.width, dy: 0)))
            let actualWidth = window.frame.width
            XCTAssertTrue(expectedWidths.contains(actualWidth), "Window width \(actualWidth) outside \(expectedWidths)")
            revealLegend()
        }

        revealLegend()
        XCTAssertTrue(donut.exists)
        XCTAssertGreaterThanOrEqual(property.frame.minY - donut.frame.maxY, 18)
        XCTAssertEqual(property.frame.minY, cash.frame.minY, accuracy: 2)
        XCTAssertEqual(cash.frame.minY, stock.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(stock.frame.minX, cash.frame.maxX)

        resize(to: 550, expecting: 500...630)
        XCTAssertEqual(property.frame.minY, cash.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(stock.frame.minY, property.frame.maxY)

        resize(to: 390, expecting: 398...450)
        XCTAssertEqual(property.frame.minX, cash.frame.minX, accuracy: 2)
        XCTAssertGreaterThan(cash.frame.minY, property.frame.maxY)
        XCTAssertGreaterThan(stock.frame.minY, cash.frame.maxY)
    }

    @MainActor
    func testOverviewCompositionKeepsDonutAndCopiesAllRows() throws {
        let app = try runningApp()
        defer { app.terminate() }
        let scroller = app.scrollViews["overview-scroll"]
        let propertyLegend = app.buttons["catalog-chart-legend-property"]
        for _ in 0..<8 where !propertyLegend.isHittable {
            scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.78))
                .scroll(byDeltaX: 0, deltaY: -280)
        }
        XCTAssertTrue(propertyLegend.isHittable)
        propertyLegend.click()
        XCTAssertTrue(propertyLegend.isSelected)
        expandOverviewSection(app, "overview-composition-table-toggle")

        let disclosure = app.disclosureTriangles["overview-composition-table-toggle"]
        let table = app.descendants(matching: .any)["overview-composition-table"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        // The data table should retain nearly the full disclosure width.
        XCTAssertGreaterThanOrEqual(table.frame.width, disclosure.frame.width - 24)

        let donut = app.descendants(matching: .any)["catalog-category-donut-chart"].firstMatch
        XCTAssertTrue(donut.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["catalog-category-bar-chart"].firstMatch.exists)
        label(app, "overview-composition-heading-0", contains: "Category")
        label(app, "overview-composition-heading-1", contains: "Amount")
        label(app, "overview-composition-heading-2", contains: "Share")
        let assetKeys = ["property", "cash", "stock", "vehicle", "etf", "other_asset", "pension", "collectible", "receivable", "insurance"]
        for key in assetKeys {
            XCTAssertTrue(app.descendants(matching: .any)["overview-composition-row-" + key].firstMatch.exists)
        }
        let etfRow = app.descendants(matching: .any)["overview-composition-row-etf"].firstMatch
        XCTAssertFalse(etfRow.label.contains("Provisional"))
        XCTAssertFalse((app.buttons["catalog-chart-legend-etf"].value as? String ?? "").contains("Provisional"))
        label(app, "overview-composition-row-collectible", contains: "0.0001")
        label(app, "overview-composition-row-collectible", contains: "0.000037%")
        label(app, "overview-composition-row-receivable", contains: "0.00%")
        label(app, "overview-composition-row-insurance", contains: "Unavailable")

        let clipboard = NSPasteboard.general
        let previous = (clipboard.pasteboardItems ?? []).map { source in
            let item = NSPasteboardItem()
            for type in source.types {
                if let content = source.data(forType: type) { item.setData(content, forType: type) }
            }
            return item
        }
        let copy = app.buttons["overview-composition-copy"]
        for _ in 0..<6 where !copy.isHittable {
            app.scrollViews["overview-scroll"].coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.7))
                .scroll(byDeltaX: 0, deltaY: -170)
        }
        XCTAssertTrue(copy.isHittable)
        copy.click()
        let copiedChange = clipboard.changeCount
        defer {
            if clipboard.changeCount == copiedChange {
                clipboard.clearContents()
                if !previous.isEmpty { clipboard.writeObjects(previous) }
            }
        }
        let actual = try XCTUnwrap(clipboard.string(forType: .string))
        XCTAssertEqual(actual.split(separator: "\n").count, assetKeys.count + 1)
        XCTAssertTrue(actual.hasPrefix("Category\tAmount\tShare\t"))
        XCTAssertTrue(actual.contains("0.0001 CNY\t0.000037%"))
        XCTAssertFalse(actual.contains("Provisional"))

        let window = app.windows.firstMatch
        if copy.frame.midY > window.frame.midY {
            scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.78))
                .scroll(byDeltaX: 0, deltaY: window.frame.midY - copy.frame.midY)
        }
        try capture(app, "overview-composition-rows", "en")
    }

    @MainActor
    func testDonutHoverClearsAtCenter() throws {
        try chartExample { app, _, locale in
            let donut = app.descendants(matching: .any)["catalog-category-donut-chart"].firstMatch
            XCTAssertTrue(donut.waitForExistence(timeout: 5))
            let hole = donut.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.50))
            hole.withOffset(CGVector(dx: 45, dy: -60)).hover()
            try expectHoverReadout(["%"])
            try capture(app, "donut-hover", locale)
            hole.hover()
            try expectHoverReadout([])
        }
    }

    @MainActor
    func testWaterfallChartSelection() throws {
        try chartExample { app, _, locale in
            let row = app.buttons["waterfall-step-spending"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue((row.value as? String ?? "").contains("−CN¥\u{00A0}250.06"))
            row.hover()
            try expectHoverReadout(["spending"])
            try capture(app, "waterfall-hover", locale)
            row.click()
            XCTAssertTrue(row.isSelected)
        }
    }

    @MainActor
    func testReturnCalendarSelection() throws {
        try chartExample { app, localized, locale in
            let zero = app.descendants(matching: .any)["calendar-cell-2026-11-03"]
            let missing = app.descendants(matching: .any)["calendar-cell-2026-11-05"]
            let observed = app.descendants(matching: .any)["calendar-cell-2026-11-01"]
            XCTAssertTrue(zero.waitForExistence(timeout: 5))
            XCTAssertTrue(zero.label.contains("CN¥\u{00A0}0.00"))
            XCTAssertTrue(missing.label.contains(localized.localizedString(forKey: "unavailable", value: nil, table: nil)))
            XCTAssertTrue(observed.label.contains("CN¥\u{00A0}12.35"), observed.label)
            XCTAssertTrue(observed.label.contains("1.234567891%"), observed.label)
            center(observed, in: app).hover()
            try expectHoverReadout(["2026-11-01"])
            try capture(app, "calendar-hover", locale)
            if locale == "en" || locale == "zh-Hant" {
                let year = localized.localizedString(forKey: "catalog.calendar.year", value: nil, table: nil)
                let picker = app.popUpButtons["calendar-period"]
                if picker.exists {
                    picker.click()
                    app.menuItems[year].click()
                } else {
                    app.buttons["calendar-period-true"].click()
                }
                let month = app.buttons["calendar-cell-2026-11"]
                XCTAssertTrue(month.label.contains("2.540045157427354013718582819755859137%"))
                center(month, in: app).click()
                XCTAssertTrue(observed.waitForExistence(timeout: 5))
            }
        }
    }

    @MainActor
    func testAssetSankeySelection() throws {
        try chartExample { app, _, locale in
            let node = app.buttons["sankey-node-cash/north/1042"]
            if !node.isHittable {
                let chart = app.descendants(matching: .any).matching(identifier: "catalog-sankey-chart").firstMatch
                chart.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
                    .scroll(byDeltaX: -400, deltaY: 0)
            }
            XCTAssertTrue((node.value as? String ?? "").contains("CN¥\u{00A0}40,500.14"))
            let frame = node.frame
            node.hover()
            try expectHoverReadout(["node-cash/north/1042"])
            XCTAssertEqual(node.frame, frame)
            try capture(app, "sankey-node-hover", locale)
            if locale == "en" {
                center(node, in: app).withOffset(CGVector(dx: -107, dy: 5)).hover()
                try expectHoverReadout(["ribbon-cash/north/1042", "→"])
                XCTAssertEqual(node.frame, frame)
            }
            node.click()
            XCTAssertTrue(node.isSelected)
            let page = app.scrollViews.containing(.any, identifier: "catalog-sankey-sample").firstMatch
            // The page gutter is outside the graph and the table's nested scroll views.
            let gutter = page.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 8, dy: 0))
            let toggle = app.disclosureTriangles["chart-data-toggle"]
            if !toggle.isHittable { gutter.scroll(byDeltaX: 0, deltaY: -650) }
            guard toggle.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
                return XCTFail("Data table disclosure is outside the visible page")
            }
            toggle.click()
            let edge = app.descendants(matching: .any)["chart-row-cash/harbor/4820"].firstMatch
            if !edge.isHittable { gutter.scroll(byDeltaX: 0, deltaY: -650) }
            guard edge.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
                return XCTFail("Harbor Bank account 4820 is outside the visible table")
            }
            edge.click()
            let amount = app.descendants(matching: .any)["chart-value-cash/harbor/4820"].firstMatch
            XCTAssertTrue(amount.label.contains("CN¥\u{00A0}17,000.00") || (amount.value as? String ?? "").contains("CN¥\u{00A0}17,000.00"))
            XCTAssertTrue(edge.label.contains("4820") || (edge.value as? String ?? "").contains("4820"))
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
        NSLog("NESTSALDO_QA_RETRY_READY")
        let sqliteHeader = Data("SQLite format 3\0".utf8)
        let available = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? Data(contentsOf: database, options: .mappedIfSafe).starts(with: sqliteHeader)) == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 15), .completed)
        app.buttons["overview-retry"].click()
        label(app, "net-worth", contains: "CN¥\u{00A0}115.00")
    }
}
