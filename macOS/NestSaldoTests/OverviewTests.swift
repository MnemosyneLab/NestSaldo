import SwiftUI
import XCTest
@testable import NestSaldo

final class OverviewTests: XCTestCase {
    func testChartDisplayAndExportUseTheSameQuantityAndKeepQuality() {
        let amount = Money(amount: "-0.000112", currency: "JPY")
        let row = FinancialChartRow(id: "dual", label: "Account", amount: amount,
                                    state: .partial, percentage: "1.375", hasProvisionalValue: true)
        let strings = AppLocalization(.english)
        XCTAssertEqual(row.exactDisplayValue, "1.375")
        XCTAssertEqual(row.coordinate, 1.375)
        XCTAssertTrue(row.qualityText(strings).contains(strings.text(.provisional)))
        XCTAssertEqual(FinancialChartRow(id: "money", label: "", amount: amount).exactDisplayValue, "-0.000112 JPY")
        XCTAssertEqual(FinancialChartRow(id: "zero", label: "", amount: Money(amount: "0", currency: "KRW")).coordinate, 0)
        XCTAssertNil(FinancialChartRow(id: "missing", label: "", amount: nil, state: .missing).coordinate)
    }

    func testAmountAxisLabelsRemainDistinctAcrossSmallRanges() throws {
        let strings = AppLocalization(.english)
        let ranges = [
            [2670.0], [2670, 2670], [2670, 2670.01, 2670.02], [-0.01, 0, 0.01],
            [999_999_999.98, 999_999_999.99],
        ]
        for values in ranges {
            let axis = try XCTUnwrap(AmountAxis(values: values))
            let labels = axis.ticks.map { MoneyText.axis($0, axis: axis, strings: strings) }
            XCTAssertEqual(Set(labels).count, labels.count, "\(values): \(labels)")
        }
        XCTAssertEqual(MoneyText.axis(2.674, strings: strings, percentage: true), "2.67%")
    }
    func testMoneyUsesCurrencyScaleAndRoundsTiesToEven() {
        XCTAssertEqual(MoneyText.format("0", currency: "CNY", showsCurrency: false), "0.00")
        XCTAssertEqual(MoneyText.format("-12.35", currency: "USD", showsCurrency: false), "−12.35")
        XCTAssertEqual(MoneyText.format("120", currency: "JPY", signed: true, showsCurrency: false), "+120")
        XCTAssertEqual(MoneyText.format("120.0000", currency: "CNY"), "CN¥\u{00A0}120.00")
        XCTAssertEqual(MoneyText.format("-1234.2500", currency: "CNY"), "−CN¥\u{00A0}1,234.25")
        XCTAssertEqual(MoneyText.format("1.225", currency: "CNY"), "CN¥\u{00A0}1.22")
        XCTAssertEqual(MoneyText.format("1.235", currency: "CNY"), "CN¥\u{00A0}1.24")
        XCTAssertEqual(MoneyText.format("0.001", currency: "USD"), "US$\u{00A0}0.001")
        XCTAssertEqual(MoneyText.format("0.001254", currency: "USD"), "US$\u{00A0}0.0013")
        XCTAssertEqual(MoneyText.format("0.000000000000999", currency: "USD"), "US$\u{00A0}1.0e−12")
        XCTAssertEqual(MoneyText.format("99999999999999999999.995", currency: "USD"), "US$\u{00A0}100,000,000,000,000,000,000.00")
        XCTAssertEqual(MoneyText.format("101.50", currency: "JPY"), "JP¥\u{00A0}102")
        XCTAssertEqual(MoneyText.format("-0.00", currency: "KRW"), "₩\u{00A0}0")
        XCTAssertEqual(MoneyText.format("1x", currency: "USD"), "—")
    }

    func testFinancialDisplayPartsSplitsPrefixIntegerAndFraction() {
        XCTAssertEqual(
            MoneyText.displayParts(of: "CN¥\u{00A0}2,641,267.87", decimalSeparator: "."),
            MoneyText.DisplayParts(prefix: "CN¥\u{00A0}", integer: "2,641,267", fraction: ".87")
        )
        XCTAssertEqual(
            MoneyText.displayParts(of: "−CN¥\u{00A0}42,868.94", decimalSeparator: "."),
            MoneyText.DisplayParts(prefix: "−CN¥\u{00A0}", integer: "42,868", fraction: ".94")
        )
        XCTAssertEqual(
            MoneyText.displayParts(of: "CN¥\u{00A0}1 234,22", decimalSeparator: ","),
            MoneyText.DisplayParts(prefix: "CN¥\u{00A0}", integer: "1 234", fraction: ",22")
        )
        XCTAssertEqual(
            MoneyText.displayParts(of: "JP¥\u{00A0}102", decimalSeparator: "."),
            MoneyText.DisplayParts(prefix: "JP¥\u{00A0}", integer: "102", fraction: "")
        )
        XCTAssertEqual(
            MoneyText.displayParts(of: "CN¥\u{00A0}1.23M", decimalSeparator: "."),
            MoneyText.DisplayParts(prefix: "CN¥\u{00A0}", integer: "1.23M", fraction: "")
        )
        XCTAssertEqual(
            MoneyText.displayParts(of: "US$\u{00A0}1.0e−12", decimalSeparator: "."),
            MoneyText.DisplayParts(prefix: "US$\u{00A0}", integer: "1.0e−12", fraction: "")
        )
        XCTAssertEqual(
            MoneyText.displayParts(of: "—", decimalSeparator: "."),
            MoneyText.DisplayParts(prefix: "", integer: "—", fraction: "")
        )
    }

    func testSharedFinancialFormattingKeepsUnitsAndScaleSeparate() {
        let format = AppLocalization(.english).withFormat(decimal: ",", grouping: "space", date: "iso", time: "24h")
        XCTAssertEqual(MoneyText.format("1234.225", currency: "CNY", strings: format), "CN¥\u{00A0}1 234,22")
        XCTAssertEqual(MoneyText.percentage("0.12345", strings: format), "0,12%")
        XCTAssertEqual(MoneyText.ratio("0.12345", strings: format, signed: true), "+12,34%")
        XCTAssertEqual(MoneyText.ratio("-0.000000012", strings: format), "−0,0000012%")
        XCTAssertEqual(MoneyText.basisPoints(8333, strings: format), "83,33%")
        XCTAssertEqual(MoneyText.rate("7.1234565", strings: format), "7,123456")
        XCTAssertEqual(MoneyText.exchangeRate("7.100000", base: "USD", quote: "CNY", strings: format), "1\u{00A0}USD = 7,1\u{00A0}CNY")
        XCTAssertEqual(MoneyText.unitPrice("123", currency: "JPY", strings: format), "123,00\u{00A0}JPY")
        XCTAssertEqual(MoneyText.quantity("1.2345678901", strings: format), "1,2345678901")
    }

    func testIncompleteDaysSeparateVerifiedChartSegments() throws {
        func point(_ day: String, status: String, money: String) -> String {
            let complete = status == "complete"
            let availability = complete ? "full" : "none"
            let coverage = complete ? "verified" : "unavailable"
            let valuation = #"{"total":\#(money),"knownSubtotal":\#(money),"quality":{"availability":"\#(availability)","coverage":"\#(coverage)","unpricedCount":\#(complete ? 0 : 1),"provisionalCount":0}}"#
            let display = #"{"assets":\#(valuation),"liabilities":\#(valuation),"netWorth":\#(valuation)}"#
            return #"{"localDate":"\#(day)","status":"\#(status)","complete":\#(complete),"netWorth":\#(money),"displayValuation":\#(display)}"#
        }
        let values = [
            point("2026-11-27", status: "complete", money: #"{"amount":"0","currency":"CNY"}"#),
            point("2026-11-28", status: "missing", money: "null"),
            point("2026-11-29", status: "complete", money: #"{"amount":"5","currency":"CNY"}"#),
        ]
        let trend = try JSONDecoder().decode(NetWorthTrend.self, from: Data(#"{"points":[\#(values.joined(separator: ","))]}"#.utf8))
        XCTAssertEqual(trend.samples.map(\.amount), [0, 5])
        XCTAssertEqual(trend.samples.map(\.segment), [0, 1])
        XCTAssertEqual(try XCTUnwrap(trend.dateDomain).lowerBound, ChartCivilDay.date("2026-11-27"))
        XCTAssertEqual(try XCTUnwrap(trend.dateDomain).upperBound, ChartCivilDay.date("2026-11-29"))
    }

    func testTrendAxisDatesUseCivilDaysAndFitTheRequestedCount() throws {
        let start = try XCTUnwrap(ChartCivilDay.date("2026-11-19"))
        let end = try XCTUnwrap(ChartCivilDay.date("2026-12-01"))
        let compact = ChartCivilDay.axisDates(in: start...end, maximumCount: 3)
        XCTAssertEqual(compact, [start, try XCTUnwrap(ChartCivilDay.date("2026-11-25")), end])

        let nextDay = try XCTUnwrap(ChartCivilDay.date("2026-11-20"))
        XCTAssertEqual(ChartCivilDay.axisDates(in: start...nextDay, maximumCount: 5), [start, nextDay])
    }

    @MainActor
    func testOverviewRefreshRetriesFailedAndEmptyPagesAndReadsOneSummaryWhenLoaded() async throws {
        let paths = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/overview.sqlite", "NESTSALDO_SETTINGS_PATH": "/synthetic/overview.json"
        ]))
        let empty = try overviewFixture(accountCount: 0)
        let loaded = try overviewFixture()
        let trend = try trendFixture("2026-11-04", change: "20")
        var overviewReads = 0
        var summaryReads = 0
        let navigation = OverviewNavigation(readOverview: { _ in
            overviewReads += 1
            switch overviewReads {
            case 1: throw LedgerFailure.invalidResponse
            case 2: return empty
            default: return loaded
            }
        }, readTrend: { _, _, _, _ in trend }, readOperating: { _ in
            summaryReads += 1
            return .init(upcoming: .init(attention: 0, dataChecks: 0, scheduled: 0, completeness: "complete",
                                         windowStartOn: "2026-12-01", windowEndOn: "2026-12-31"))
        })

        await navigation.load(paths)?.value
        guard case .failed = navigation.state else { return XCTFail("Expected the initial failure") }
        await navigation.refresh(paths)?.value
        guard case .empty = navigation.state else { return XCTFail("Expected an empty ledger") }
        await navigation.refresh(paths)?.value
        guard case .loaded = navigation.state else { return XCTFail("Expected the dashboard") }
        XCTAssertNil(navigation.operatingRead)
        await navigation.refresh(paths)?.value
        await navigation.operatingRead?.value
        XCTAssertEqual(overviewReads, 4)
        XCTAssertEqual(summaryReads, 1)
        XCTAssertEqual(navigation.operating?.upcoming.isClear, true)
    }

    @MainActor
    func testOverviewTrendRejectsLateResponsesAndRetriesCurrentRange() async throws {
        let ledger = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/tmp/overview-trend-test.sqlite3",
            "NESTSALDO_SETTINGS_PATH": "/tmp/overview-trend-test.json",
        ]))
        let overviews = ControlledRead<LedgerPaths, Overview>()
        let trends = ControlledRead<String, NetWorthTrend>()
        let navigation = OverviewNavigation(readOverview: { try await overviews.read($0) },
                                            readTrend: { _, _, _, preset in try await trends.read(preset) })
        let overview = try overviewFixture()
        let month = try trendFixture("2026-11-04", change: "20")
        let year = try trendFixture("2025-12-04", change: "100")

        let initial = navigation.load(ledger)
        let initialRead = await overviews.next()
        XCTAssertEqual(initialRead.input, ledger)
        initialRead.result.resume(returning: overview)
        await initial?.value
        let firstMonth = await trends.next()
        let firstMonthTask = navigation.trendRead
        XCTAssertEqual(firstMonth.input, "1m")

        navigation.trendSelection = .preset("1y")
        XCTAssertNil(navigation.trendStatus(for: ledger).result)
        if case .loaded = navigation.state {} else { XCTFail("Overview cards should stay available") }
        let firstYear = await trends.next()
        let firstYearTask = navigation.trendRead
        XCTAssertEqual(firstYear.input, "1y")
        firstMonth.result.resume(returning: month)
        await firstMonthTask?.value
        XCTAssertNil(navigation.trendStatus(for: ledger).result)
        firstYear.result.resume(returning: year)
        await firstYearTask?.value
        let yearResult = try XCTUnwrap(navigation.trendStatus(for: ledger).result)
        assertTrend(yearResult, startsOn: "2025-12-04", change: "100")

        navigation.trendSelection = .preset("1m")
        XCTAssertEqual(navigation.visibleTrend(for: ledger)?.id, yearResult.id)
        XCTAssertFalse(navigation.isCurrentTrend(yearResult, for: ledger))
        let staleMonth = await trends.next()
        let staleMonthTask = navigation.trendRead
        navigation.trendSelection = .preset("1y")
        let staleYear = await trends.next()
        let staleYearTask = navigation.trendRead
        navigation.trendSelection = .preset("1m")
        let currentMonth = await trends.next()
        let currentMonthTask = navigation.trendRead
        XCTAssertFalse(navigation.isCurrentTrend(yearResult, for: ledger))
        staleMonth.result.resume(returning: try trendFixture("2026-11-04", change: "99"))
        staleYear.result.resume(throwing: LedgerFailure.invalidResponse)
        await staleMonthTask?.value
        await staleYearTask?.value
        if case .loading = navigation.trendStatus(for: ledger) {} else { XCTFail("Superseded results must leave the latest request loading") }
        currentMonth.result.resume(returning: month)
        await currentMonthTask?.value
        let monthResult = try XCTUnwrap(navigation.trendStatus(for: ledger).result)
        assertTrend(monthResult, startsOn: "2026-11-04", change: "20")

        navigation.loadTrend(ledger)
        let supersededByRefresh = await trends.next()
        let supersededTask = navigation.trendRead
        let refresh = navigation.load(ledger)
        let refreshRead = await overviews.next()
        navigation.trendSelection = .preset("1y")
        supersededByRefresh.result.resume(returning: month)
        await supersededTask?.value
        XCTAssertTrue(navigation.refreshing)
        XCTAssertFalse(navigation.isCurrentTrend(monthResult, for: ledger))
        XCTAssertNil(navigation.trendStatus(for: ledger).result)
        XCTAssertNil(navigation.trendRead)
        refreshRead.result.resume(returning: overview)
        await refresh?.value
        let refreshedTrend = await trends.next()
        let refreshedTask = navigation.trendRead
        XCTAssertEqual(refreshedTrend.input, "1y")
        refreshedTrend.result.resume(throwing: LedgerFailure.invalidResponse)
        await refreshedTask?.value
        if case .failed = navigation.trendStatus(for: ledger) {} else { XCTFail("Current failure should be retryable") }
        XCTAssertFalse(navigation.isCurrentTrend(yearResult, for: ledger))

        navigation.loadTrend(ledger)
        let retry = await trends.next()
        let retryTask = navigation.trendRead
        XCTAssertEqual(retry.input, "1y")
        XCTAssertNil(navigation.trendStatus(for: ledger).result)
        retry.result.resume(returning: year)
        await retryTask?.value
        let retriedYear = try XCTUnwrap(navigation.trendStatus(for: ledger).result)
        assertTrend(retriedYear, startsOn: "2025-12-04", change: "100")
        XCTAssertTrue(navigation.isCurrentTrend(retriedYear, for: ledger))
        XCTAssertFalse(navigation.isCurrentTrend(yearResult, for: ledger))
        let otherLedger = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/tmp/other-overview-trend-test.sqlite3",
            "NESTSALDO_SETTINGS_PATH": "/tmp/other-overview-trend-test.json",
        ]))
        XCTAssertNil(navigation.trendStatus(for: otherLedger).result)
        XCTAssertNil(navigation.visibleTrend(for: otherLedger))
    }

    @MainActor
    func testOverviewTrendReusesEquivalentRangesUntilOverviewRefresh() async throws {
        let ledger = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/tmp/overview-cache-test.sqlite3",
            "NESTSALDO_SETTINGS_PATH": "/tmp/overview-cache-test.json",
        ]))
        let overview = try overviewFixture(presets: """
        [{"key":"3m","from":"2026-11-04","to":"2026-12-03"},
         {"key":"6m","from":"2026-11-04","to":"2026-12-03"}]
        """)
        let trends = ControlledRead<ClosedRange<String>?, NetWorthTrend>()
        let navigation = OverviewNavigation(readOverview: { _ in overview },
                                            readTrend: { _, _, range, _ in try await trends.read(range) })
        let range = "2026-11-04"..."2026-12-03"
        let trend = try trendFixture(range.lowerBound, change: "20")

        navigation.trendSelection = .preset("3m")
        await navigation.load(ledger)?.value
        let initial = await trends.next()
        XCTAssertEqual(initial.input, range)
        initial.result.resume(returning: trend)
        await navigation.trendRead?.value
        let first = try XCTUnwrap(navigation.trendStatus(for: ledger).result)

        navigation.trendSelection = .preset("6m")
        XCTAssertNil(navigation.trendRead)
        XCTAssertTrue(navigation.isCurrentTrend(first, for: ledger))
        navigation.trendSelection = .dates(range, shortcut: nil)
        XCTAssertNil(navigation.trendRead)
        XCTAssertTrue(navigation.isCurrentTrend(first, for: ledger))

        await navigation.load(ledger)?.value
        XCTAssertNotNil(navigation.trendRead)
        XCTAssertEqual(navigation.visibleTrend(for: ledger)?.id, first.id)
        XCTAssertFalse(navigation.isCurrentTrend(first, for: ledger))
        let refreshed = await trends.next()
        XCTAssertEqual(refreshed.input, range)
        refreshed.result.resume(returning: trend)
        await navigation.trendRead?.value
        XCTAssertNotEqual(navigation.trendStatus(for: ledger).result?.id, first.id)
    }

    private func assertTrend(_ result: OverviewTrendResult, startsOn start: String, change: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let end = "2026-12-03"
        let range = WealthHistoryRange(from: start, to: end)
        XCTAssertEqual(result.trend.change?.amount, change, file: file, line: line)
        XCTAssertEqual(result.points.map(\.id), [start, end], file: file, line: line)
        XCTAssertEqual(result.records.keys.sorted(), [start, end], file: file, line: line)
        XCTAssertEqual(result.range, range, file: file, line: line)
        XCTAssertEqual(result.historyDay(selection: nil), end, file: file, line: line)
        XCTAssertEqual(result.historyDay(selection: start), start, file: file, line: line)
        XCTAssertEqual(result.dayGap(selection: start), .init(from: start, to: start), file: file, line: line)
        XCTAssertEqual(result.periodGaps, range, file: file, line: line)
    }

    private var displayValuation: String {
        let value = #"{"total":{"amount":"100","currency":"CNY"},"quality":{"availability":"full","coverage":"verified","unpricedCount":0,"provisionalCount":0}}"#
        return #"{"assets":\#(value),"liabilities":\#(value),"netWorth":\#(value)}"#
    }

    private func overviewFixture(accountCount: Int = 1, presets: String = "[]") throws -> Overview {
        let json = #"""
        {"accountCount":\#(accountCount),"currency":"CNY","complete":true,"displayValuation":\#(displayValuation),
         "assetComposition":{"positive":"100","negative":"0","missingCount":0,"zeroCount":0,"paths":[]},
         "missingInputs":[],"assetsByType":[],"liabilitiesByType":[],"byInstitution":[],"byAccountType":[],"byMember":[],"byGroup":[],
         "trendPresets":\#(presets)}
        """#
        return try JSONDecoder().decode(Overview.self, from: Data(json.utf8))
    }

    private func trendFixture(_ start: String, change: String) throws -> NetWorthTrend {
        let json = #"""
        {"startDate":"\#(start)","endDate":"2026-12-03","currentDate":"2026-12-04",
         "change":{"amount":"\#(change)","currency":"CNY"},"historicalCoverage":{"totalDays":2,"valuedDays":1,"missingDays":1},
         "points":[{"localDate":"\#(start)","status":"missing","complete":false,"displayValuation":\#(displayValuation)},
                   {"localDate":"2026-12-03","status":"complete","complete":true,"netWorth":{"amount":"100","currency":"CNY"},
                    "displayValuation":\#(displayValuation)}]}
        """#
        return try JSONDecoder().decode(NetWorthTrend.self, from: Data(json.utf8))
    }
}

extension OverviewTests {
    private func reportWeek(_ rule: String, version: Int = 0) -> WealthReportRow {
        let start = rule == "monday" ? "2026-10-26" : "2026-10-25"
        let end = rule == "monday" ? "2026-11-01" : "2026-10-31"
        let period = WealthReportPeriod(id: "week/\(start)/\(end)/\(rule)", kind: "week", weekStart: rule,
                                        start: start, end: end, from: start, to: end, openingDate: "",
                                        openingBasis: "starting_point", preview: false, available: true)
        return WealthReportRow(period: period, version: version, stale: version > 0, staleFrom: nil,
                               staleReason: nil, generatedAt: "", closing: nil, change: nil)
    }

    @MainActor
    func testWealthReportWeekRuleRecoversAfterPreferenceChange() {
        let navigation = WealthReportsNavigation()
        let monday = reportWeek("monday", version: 1)
        navigation.selection.kind = "week"
        navigation.selection.year = "2025"
        navigation.selection.weekRule = "sunday"
        navigation.reconcileWeeks([monday], weekStart: "monday")
        XCTAssertNil(navigation.selection.weekRule)
        XCTAssertEqual(navigation.selection.year, "")

        navigation.open(monday)
        navigation.reconcileWeeks([monday, reportWeek("sunday")], weekStart: "sunday")
        XCTAssertEqual(navigation.selection.weekRule, "monday")
        XCTAssertEqual(navigation.selection.periodID, monday.id)
        navigation.open(reportWeek("sunday"))
        navigation.reconcileWeeks([monday], weekStart: "monday")
        XCTAssertNil(navigation.selection.periodID)
    }

    func testWealthReportBatchUsesDefaultWeekForMissingAndRetainsOlderRulesForUpdates() {
        XCTAssertTrue(ReportBatchMode.missing.includes(reportWeek("sunday"), weekStart: "sunday"))
        XCTAssertFalse(ReportBatchMode.missing.includes(reportWeek("monday"), weekStart: "sunday"))
        let saved = reportWeek("monday", version: 1)
        XCTAssertFalse(ReportBatchMode.missing.includes(saved, weekStart: "monday"))
        XCTAssertTrue(ReportBatchMode.stale.includes(saved, weekStart: "sunday"))
        XCTAssertTrue(ReportBatchMode.existing.includes(saved, weekStart: "sunday"))
    }

    @MainActor
    func testAnalysisSharesOneSidebarItemAndResumesTheLastVisit() {
        let router = WindowRouter()
        XCTAssertEqual(SidebarPage.returns.sidebarItem, .assetChanges)
        XCTAssertEqual(router.sidebarDestination(.assetChanges), .assetChanges)
        router.navigate(.returns) {}
        router.navigate(.overview) {}
        XCTAssertEqual(router.sidebarDestination(.assetChanges), .returns)
        router.navigate(.assetChanges) {}
        XCTAssertEqual(router.sidebarDestination(.assetChanges), .assetChanges)
        router.move(backward: true)
        router.move(backward: true)
        XCTAssertEqual(router.selection, .returns)
        XCTAssertEqual(router.sidebarDestination(.assetChanges), .returns)
    }

    @MainActor
    func testOverviewReportRequestIsBoundToOneMonthAndLedgerAndNeverReplayed() throws {
        func paths(_ ledger: String) throws -> LedgerPaths {
            try XCTUnwrap(LedgerPaths(environment: ["NESTSALDO_DATABASE_PATH": ledger, "NESTSALDO_SETTINGS_PATH": "test"]))
        }
        let original = try paths("original"), other = try paths("other")
        let navigation = WealthReportsNavigation()
        navigation.openMonth("2026-11-01", paths: original)
        let visit = navigation.captureVisit()
        XCTAssertEqual(navigation.takeMonthRequest(for: original), "2026-11-01")
        visit.restore()
        XCTAssertNil(navigation.takeMonthRequest(for: original))
        navigation.openMonth("2026-11-01", paths: original)
        navigation.prepare(other)
        XCTAssertNil(navigation.takeMonthRequest(for: other))
        XCTAssertNil(navigation.generation)
    }

    @MainActor
    func testOverviewMonthSurvivesFailedListReadsUntilSuccessfulRetry() async throws {
        let paths = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/reports", "NESTSALDO_SETTINGS_PATH": "/synthetic/settings"
        ]))
        let navigation = WealthReportsNavigation()
        let scope = WealthReportsNavigation.ListScope(paths: paths, weekStart: "monday")
        var result = WealthReportsNavigation.ListRead()
        let read = Binding(get: { result }, set: { result = $0 })
        func load(_ operation: () throws -> WealthReportList) async {
            navigation.revision += 1
            let task = ReportReadTask(scope: scope, revision: navigation.revision, retry: 0)
            await navigation.loadList(task, into: read) { try operation() }
        }
        func month(_ start: String, _ end: String) -> WealthReportRow {
            let period = WealthReportPeriod(id: "month/\(start)/\(end)/", kind: "month", weekStart: "",
                                            start: start, end: end, from: start, to: end, openingDate: "",
                                            openingBasis: "starting_point", preview: false, available: true)
            return WealthReportRow(period: period, version: 1, stale: false, staleFrom: nil, staleReason: nil,
                                   generatedAt: "", closing: nil, change: nil)
        }
        let target = month("2026-11-01", "2026-11-30")
        let list = WealthReportList(timezone: "UTC", today: "2027-01-01", originDate: "2026-10-01",
                                    householdName: "Test", baseCurrency: "CNY",
                                    rows: [month("2026-12-01", "2026-12-31"), target])
        navigation.openMonth(target.period.start, paths: paths)
        for _ in 0..<2 {
            await load { throw CocoaError(.fileReadUnknown) }
            XCTAssertTrue(result.failed(for: scope, revision: navigation.revision))
            XCTAssertNil(navigation.selection.periodID)
            XCTAssertFalse(navigation.selection.noLastMonth)
            XCTAssertNil(navigation.generation)
        }
        await load { list }
        XCTAssertEqual(navigation.selection.periodID, target.id)
        XCTAssertNil(navigation.generation)
        XCTAssertNil(navigation.takeMonthRequest(for: paths))

        // A failed refresh must not fulfill the next request from the retained list.
        navigation.openMonth("2026-10-01", paths: paths)
        await load { throw CocoaError(.fileReadUnknown) }
        XCTAssertNotNil(result.retainedValue(for: scope))
        XCTAssertFalse(navigation.selection.noLastMonth)
        await load { list }
        XCTAssertTrue(navigation.selection.noLastMonth)
        XCTAssertNil(navigation.selection.periodID)
        XCTAssertNil(navigation.takeMonthRequest(for: paths))
    }

    @MainActor
    func testLeavingReportsDiscardsPendingMonthBeforeReturning() throws {
        let paths = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/reports", "NESTSALDO_SETTINGS_PATH": "/synthetic/settings"
        ]))
        let router = WindowRouter()
        router.navigate(.wealthReports) { router.reportsNavigation.openMonth("2026-11-01", paths: paths) }
        router.move(backward: true)
        router.move(backward: false)
        XCTAssertEqual(router.selection, .wealthReports)
        XCTAssertNil(router.reportsNavigation.takeMonthRequest(for: paths))
        XCTAssertNil(router.reportsNavigation.generation)
    }

    @MainActor
    func testSteppingToAdjacentReportKeepsCurrencyAndMetricButReleasesVersionAndDate() {
        let navigation = WealthReportsNavigation()
        navigation.open(reportWeek("monday", version: 2))
        navigation.reading.currency = "USD"
        navigation.reading.metric = .liabilities
        navigation.reading.selectedDay = "2026-11-25"
        navigation.reading.selectVersion(1, latest: 2)
        navigation.reading.compare = true
        let missing = reportWeek("sunday")
        XCTAssertTrue(missing.canCreate)
        XCTAssertFalse(reportWeek("monday", version: 2).canCreate)
        navigation.step(to: missing)
        XCTAssertEqual(navigation.reading.currency, "USD")
        XCTAssertEqual(navigation.reading.metric, .liabilities)
        XCTAssertNil(navigation.reading.selectedDay)
        XCTAssertNil(navigation.reading.pinnedVersion)
        XCTAssertFalse(navigation.reading.compare)
        XCTAssertNil(navigation.generation)
        navigation.open(nil)
        XCTAssertNil(navigation.reading.currency)
    }

    @MainActor
    func testWealthReportFollowsBatchUpdatesUnlessReadingHistory() {
        let navigation = WealthReportsNavigation()
        navigation.open(reportWeek("monday", version: 1))
        let newer = reportWeek("monday", version: 2)
        XCTAssertEqual(navigation.reading.version(for: newer), 2)
        navigation.reading.selectVersion(1, latest: 2)
        XCTAssertEqual(navigation.reading.version(for: newer), 1)
        navigation.reading.compare = true
        navigation.reading.comparisonVersion = 2
        navigation.reading.currency = "USD"
        navigation.reading.followLatest()
        XCTAssertEqual(navigation.reading.version(for: reportWeek("monday", version: 4)), 4)
        XCTAssertFalse(navigation.reading.compare)
        XCTAssertNil(navigation.reading.comparisonVersion)
        XCTAssertEqual(navigation.reading.currency, "USD")
        navigation.reading.selectVersion(4, latest: 4)
        XCTAssertEqual(navigation.reading.version(for: reportWeek("monday", version: 5)), 5)
    }

    @MainActor
    func testWealthReportScopeAndRatioPresentation() {
        let scope = WealthReportSummaryFact(key: "scope", driver: nil, money: nil)
        for language in AppLanguage.allCases where language != .system {
            let strings = AppLocalization(language)
            XCTAssertEqual(strings.reportSummary([scope], currency: "USD"), strings.wealthReport("summary.scope"))
        }
        let strings = AppLocalization(.english)
        let tiny = FinancialValueText(reportRatio: "0.00001", strings: strings)
        XCTAssertEqual(tiny.text, "0.001%")
        XCTAssertEqual(tiny.helpText, "0.001%")
        let drawdown = FinancialValueText(reportRatio: "0.012345", strings: strings)
        XCTAssertEqual(drawdown.text, "1.23%")
        XCTAssertEqual(drawdown.helpText, "1.2345%")
    }
}

// Resume reads explicitly under the macOS QA unit-test host, with no live ledger.
@MainActor
private final class ControlledRead<Input: Sendable, Output: Sendable> {
    struct Request {
        let input: Input
        let result: CheckedContinuation<Output, any Error>
    }

    private var requests: [Request] = []
    private var waiting: CheckedContinuation<Request, Never>?

    func read(_ input: Input) async throws -> Output {
        try await withCheckedThrowingContinuation { result in
            let request = Request(input: input, result: result)
            if let waiting {
                self.waiting = nil
                waiting.resume(returning: request)
            } else {
                requests.append(request)
            }
        }
    }

    func next() async -> Request {
        if !requests.isEmpty { return requests.removeFirst() }
        return await withCheckedContinuation { waiting = $0 }
    }
}

extension OverviewTests {
    @MainActor
    func testHistoryLinkRetainsExactClosedDaysAcrossContextRefresh() {
        let navigation = AssetChangesNavigation()
        func context(through last: String) -> AssetChangesContext {
            AssetChangesContext(timezone: "UTC", originDate: "2026-10-29", today: "2026-12-01",
                                lastClosedDate: last, baseCurrency: "CNY", defaultFrom: "2026-11-01",
                                defaultTo: last, maxDays: 36600, scopeKinds: ["household", "account"],
                                accounts: [], instruments: [], members: [], currencies: ["CNY"],
                                assetClasses: [], presets: nil)
        }
        let days = WealthHistoryRange(from: "2026-11-27", to: "2026-11-30")
        navigation.openLinkedQuery(.init(from: "2026-11-01", to: "2026-11-07"))
        navigation.openFromHistory(days, account: nil)
        navigation.setContext(context(through: "2026-11-29"))
        XCTAssertNil(navigation.readyQuery)
        XCTAssertEqual(navigation.query.range, days)
        navigation.setContext(context(through: "2026-11-30"))
        XCTAssertEqual(navigation.readyQuery?.range, days)
        navigation.openFromHistory(days, account: "savings")
        XCTAssertEqual(navigation.query.scopeKind, "account")
        XCTAssertEqual(navigation.query.scopeId, "savings")
        XCTAssertEqual(navigation.readyQuery?.range, days)
    }
}
