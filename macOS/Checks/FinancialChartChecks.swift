import Foundation

@main
private enum FinancialChartChecks {
    private struct Evidence: Decodable {
        let overview: Overview
        let trend: NetWorthTrend
    }

    static func main() throws {
        let verified = Money(amount: "99999999999999999999.995", currency: "CNY")
        let provisional = Money(amount: "2.12345678", currency: "USD")
        let known = Money(amount: "5", currency: "CNY")
        let points = DailyChartPoint.make([
            .init(day: "2026-11-27", amount: verified, state: .verified),
            .init(day: "2026-11-28", amount: provisional, state: .provisional),
            .init(day: "2026-11-29", amount: nil, state: .missing),
            .init(day: "2026-11-30", amount: known, state: .knownSubtotal),
            .init(day: "2026-12-01", amount: Money(amount: "0", currency: "CNY"), state: .verified),
            .init(day: "2026-12-03", amount: verified, state: .verified),
        ])
        precondition(points.count == 6)
        precondition(points.map(\.segment) == [0, 0, 1, 2, 3, 4])
        precondition(points[0].row.amount?.amount == verified.amount)
        precondition(points[1].row.coordinate != nil && points[1].row.state == .provisional)
        precondition(points[2].row.coordinate == nil && points[2].row.amount == nil)
        precondition(points[3].row.coordinate == nil && points[3].row.amount == known)
        precondition(points[4].row.coordinate == 0)
        precondition(DailyChartPoint.nearestID(to: points[2].date, in: points) == points[2].row.id)
        precondition(NetWorthTrend.date("2026-11-31") == nil)

        let strings = AppLocalization(.english)
        precondition(MoneyText.format("1.235", currency: "CNY", strings: strings) == "CN¥1.24")
        precondition(MoneyText.format(verified.amount, currency: verified.currency, strings: strings) ==
                     "CN¥100,000,000,000,000,000,000")
        precondition(MoneyText.percentage("-0.125", strings: strings) == "−0.125%")
        precondition(MoneyText.percentage("-0.000", strings: strings) == "0.000%")
        precondition(MoneyText.direction(of: "-0.00000000001") == -1)

        AssetWaterfallChecks.run()
        ReturnCalendarChecks.run()
        AssetSankeyChecks.run()
        checkCrowdedComposition(strings)

        if let fixturePath = CommandLine.arguments.dropFirst().first {
            let root = URL(filePath: fixturePath, directoryHint: .isDirectory)
            let decoder = JSONDecoder()
            let complete = try decoder.decode(Evidence.self, from: Data(contentsOf: root.appending(path: "complete.json")))
            let partial = try decoder.decode(Evidence.self, from: Data(contentsOf: root.appending(path: "partial.json")))
            precondition(complete.overview.displayValuation.netWorth.total?.amount == "115")
            precondition(complete.trend.chartPoints.allSatisfy { $0.row.state == .verified })
            precondition(partial.overview.displayValuation.netWorth.total == nil)
            precondition(partial.overview.displayValuation.netWorth.knownSubtotal?.amount == "115")
            precondition(partial.trend.chartPoints.contains {
                $0.row.state == .knownSubtotal && $0.row.amount?.amount == "115" && $0.row.coordinate == nil
            })
        }
        print("Financial chart selection, crowded composition, exact display, civil dates, and Go valuation mapping passed.")
    }

    private static func checkCrowdedComposition(_ strings: AppLocalization) {
        func row(_ id: String, _ amount: String?, state: ChartValueState = .verified) -> FinancialChartRow {
            FinancialChartRow(id: id, label: id, amount: amount.map { Money(amount: $0, currency: "CNY") }, state: state)
        }

        let assets = (1...7).map { row("asset-\($0)", "\($0).1234567800", state: $0 == 7 ? .provisional : .verified) }
        let liabilities = (1...7).map { row("liability-\($0)", "-\($0).8765432100") }
        let excluded = [
            row("zero", "0.000"),
            row("known-asset", "50", state: .knownSubtotal),
            row("known-liability", "-60", state: .knownSubtotal),
            row("missing", nil, state: .missing),
            row("unavailable-liability", "-90", state: .missing),
        ]
        let mixed = zip(assets, liabilities).flatMap { [$0.0, $0.1] } + excluded
        let cases: [(CategoryDonutSide, [FinancialChartRow])] = [(.assets, assets), (.liabilities, liabilities)]
        for (side, expected) in cases {
            let crowded = CategoryDonutPlot(rows: mixed, side: side)
            guard case .bars(let plotted) = crowded.presentation else {
                preconditionFailure("Seven eligible categories must use the horizontal fallback.")
            }
            precondition(plotted.map(\.id) == expected.map(\.id))
            precondition(plotted.map(\.amount) == expected.map(\.amount))
            precondition(plotted.map(\.state) == expected.map(\.state))
            precondition(crowded.zeroCount == 1 && crowded.unplottedCount == 11)
            if side == .liabilities {
                precondition(plotted.allSatisfy { ($0.coordinate ?? 0) < 0 && $0.amount?.display(strings).hasPrefix("−") == true })
            }

            let reduced = Array(expected.dropLast())
            let compact = CategoryDonutPlot(rows: reduced + excluded, side: side)
            guard case .sectors(let slices) = compact.presentation else {
                preconditionFailure("Six eligible categories must fit in the donut.")
            }
            precondition(slices.map(\.id) == reduced.map(\.id))
            precondition(slices.allSatisfy { $0.sectorSize > 0 })
        }
    }
}
