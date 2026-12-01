import XCTest
@testable import Nestworth

final class OverviewTests: XCTestCase {
    func testMoneyUsesExactCurrencyScaleAndTrimsZeros() {
        XCTAssertEqual(MoneyText.format("120.0000", currency: "CNY"), "CN¥120")
        XCTAssertEqual(MoneyText.format("-1234.2500", currency: "CNY"), "−CN¥1,234.25")
        XCTAssertEqual(MoneyText.format("1.225", currency: "CNY"), "CN¥1.22")
        XCTAssertEqual(MoneyText.format("1.235", currency: "CNY"), "CN¥1.24")
        XCTAssertEqual(MoneyText.format("0.001", currency: "USD"), "US$0 · < +US$0.01")
        XCTAssertEqual(MoneyText.format("99999999999999999999.995", currency: "USD"), "US$100,000,000,000,000,000,000")
        XCTAssertEqual(MoneyText.format("101.50", currency: "JPY"), "JP¥102")
        XCTAssertEqual(MoneyText.format("1x", currency: "USD"), "—")
    }

    func testIncompleteDaysSeparateVerifiedChartSegments() throws {
        let valuation = #"{"total":null,"knownSubtotal":null,"quality":{"availability":"full","coverage":"verified","unpricedCount":0,"provisionalCount":0}}"#
        let display = #"{"assets":\#(valuation),"liabilities":\#(valuation),"netWorth":\#(valuation)}"#
        func point(_ day: String, status: String, money: String) -> String {
            #"{"localDate":"\#(day)","status":"\#(status)","complete":\#(status == "complete"),"netWorth":\#(money),"displayValuation":\#(display)}"#
        }
        let values = [
            point("2026-11-27", status: "complete", money: #"{"amount":"0","currency":"CNY"}"#),
            point("2026-11-28", status: "missing", money: "null"),
            point("2026-11-29", status: "complete", money: #"{"amount":"5","currency":"CNY"}"#),
        ]
        let trend = try JSONDecoder().decode(NetWorthTrend.self, from: Data(#"{"points":[\#(values.joined(separator: ","))]}"#.utf8))
        XCTAssertEqual(trend.samples.map(\.amount), [0, 5])
        XCTAssertEqual(trend.samples.map(\.segment), [0, 1])
        XCTAssertEqual(try XCTUnwrap(trend.dateDomain).lowerBound, NetWorthTrend.date("2026-11-27"))
        XCTAssertEqual(try XCTUnwrap(trend.dateDomain).upperBound, NetWorthTrend.date("2026-11-29"))
    }

    func testTrendAxisDatesUseCivilDaysAndFitTheRequestedCount() throws {
        let start = try XCTUnwrap(NetWorthTrend.date("2026-11-19"))
        let end = try XCTUnwrap(NetWorthTrend.date("2026-12-01"))
        let compact = NetWorthTrend.axisDates(in: start...end, maximumCount: 3)
        XCTAssertEqual(compact, [start, try XCTUnwrap(NetWorthTrend.date("2026-11-25")), end])

        let nextDay = try XCTUnwrap(NetWorthTrend.date("2026-11-20"))
        XCTAssertEqual(NetWorthTrend.axisDates(in: start...nextDay, maximumCount: 5), [start, nextDay])
    }
}
