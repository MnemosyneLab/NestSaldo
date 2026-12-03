import XCTest
@testable import Nestworth

final class OverviewTests: XCTestCase {
    func testAmountAxisLabelsRemainDistinctAcrossSmallRanges() throws {
        let strings = AppLocalization(.english)
        for values in [[2670.0], [2670, 2670], [2670, 2670.01, 2670.02], [-0.01, 0, 0.01], [1_000_000_000_000, 1_000_000_000_000.01]] {
            let axis = try XCTUnwrap(AmountAxis(values: values))
            let labels = axis.ticks.map { MoneyText.axis($0, axis: axis, strings: strings) }
            XCTAssertEqual(Set(labels).count, labels.count, "\(values): \(labels)")
        }
        XCTAssertEqual(MoneyText.axis(2.674, strings: strings, percentage: true), "2.67%")
    }
    func testMoneyUsesCurrencyScaleAndRoundsTiesToEven() {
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
