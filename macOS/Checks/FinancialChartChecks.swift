import Foundation

@main
private enum FinancialChartChecks {
    private struct Evidence: Decodable {
        let overview: Overview
        let trend: NetWorthTrend
    }

    static func main() throws {
        // Workspace width excludes the docked sidebar or collapsed rail.
        for (window, sidebar, expected) in [(480, 60, 0), (1050, 232, 0), (1552, 232, 0),
                                            (1600, 232, 24), (1920, 232, 184), (1920, 60, 270)] {
            let width = CGFloat(window - sidebar)
            let gutter = MainPageLayout.gutter(for: width)
            precondition(gutter == CGFloat(expected))
            precondition(width - 2 * gutter == min(width, MainPageLayout.maximumWidth))
        }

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
        precondition(ChartCivilDay.date("2026-11-31") == nil)

        let strings = AppLocalization(.english)
        precondition(MoneyText.format("1.235", currency: "CNY", strings: strings) == "CN¥\u{00a0}1.24")
        precondition(MoneyText.format(verified.amount, currency: verified.currency, strings: strings) ==
                     "CN¥\u{00a0}100,000,000,000,000,000,000.00")
        precondition(MoneyText.percentage("-0.125", strings: strings) == "−0.12%")
        precondition(MoneyText.percentage("-0.000", strings: strings) == "0.00%")
        precondition(MoneyText.direction(of: "-0.00000000001") == -1)
        let owed = Money(amount: "1925.51000000001", currency: "CNY")
        let balance = owed.signedAccountValue(liability: true)
        precondition(balance.exactDescription == "-1925.51000000001 CNY")
        precondition(balance.display(strings) == "−CN¥\u{00a0}1,925.51")
        precondition(owed.signedAccountValue(liability: false) == owed)
        precondition(MoneyText.signedAccountValue("0.00", liability: true) == "0.00")
        precondition(MoneyText.signedAccountValue("-10.25", liability: true) == "10.25")
        checkCompactAmounts(strings)

        AssetWaterfallChecks.run()
        ReturnCalendarChecks.run()
        AssetSankeyChecks.run()
        checkCrowdedComposition(strings)
        try checkOverviewConnections()

        if let fixturePath = CommandLine.arguments.dropFirst().first {
            let root = URL(filePath: fixturePath, directoryHint: .isDirectory)
            let decoder = JSONDecoder()
            let composition = root.appending(path: "composition.json")
            if FileManager.default.fileExists(atPath: composition.path) {
                let fixture = try decoder.decode(Evidence.self, from: Data(contentsOf: composition))
                checkCompositionReadback(fixture.overview, strings: strings)
            }
            let complete = try decoder.decode(Evidence.self, from: Data(contentsOf: root.appending(path: "complete.json")))
            let partial = try decoder.decode(Evidence.self, from: Data(contentsOf: root.appending(path: "partial.json")))
            precondition(complete.overview.displayValuation.netWorth.total?.amount == "115")
            precondition(complete.trend.chartPoints.dropLast().allSatisfy { $0.row.state == .verified })
            precondition(complete.trend.chartPoints.last?.row.state == .provisional)
            precondition(partial.overview.displayValuation.netWorth.total == nil)
            precondition(partial.overview.displayValuation.netWorth.knownSubtotal?.amount == "115")
            precondition(partial.trend.chartPoints.contains {
                $0.row.state == .knownSubtotal && $0.row.amount?.amount == "115" && $0.row.coordinate == nil
            })
        }
        print("Financial chart selection, crowded composition, exact display, civil dates, and Go valuation mapping passed.")
    }

    private static func checkCompactAmounts(_ strings: AppLocalization) {
        let cases = [
            ("999.99", "CNY", "CN¥\u{00a0}999.99"),
            ("1000", "USD", "US$\u{00a0}1.00K"),
            ("001000", "HKD", "HK$\u{00a0}1.00K"),
            ("1005", "JPY", "JP¥\u{00a0}1.00K"),
            ("1005.000000000000000001", "KRW", "₩\u{00a0}1.01K"),
            ("1015", "EUR", "€\u{00a0}1.02K"),
            ("999994.99", "CNY", "CN¥\u{00a0}999.99K"),
            ("999995", "CNY", "CN¥\u{00a0}1.00M"),
            ("999999", "USD", "US$\u{00a0}1.00M"),
            ("1000000", "SGD", "S$\u{00a0}1.00M"),
            ("1230512.02", "CNY", "CN¥\u{00a0}1.23M"),
            ("999994999.99", "CNY", "CN¥\u{00a0}999.99M"),
            ("-999995000", "GBP", "−£\u{00a0}1.00B"),
            ("1000000000", "CHF", "CHF\u{00a0}1.00B"),
            ("1234560000000", "CAD", "CAD\u{00a0}1,234.56B"),
        ]
        for (amount, currency, expected) in cases {
            let actual = Money(amount: amount, currency: currency).display(strings, style: .compact)
            precondition(actual == expected, "\(amount) \(currency): \(actual) != \(expected)")
        }
        for (amount, currency) in [("0", "USD"), ("-0.000", "CNY"), ("0.00000000000001", "EUR"), ("-0.0045", "CNY"),
                                   ("999.9", "JPY"), ("999.999", "USD"), ("", "CNY"), ("NaN", "USD")] {
            let money = Money(amount: amount, currency: currency)
            precondition(money.display(strings, style: .compact, signed: true) == money.display(strings, signed: true))
        }
        let money = Money(amount: "+1230512.02", currency: "CNY")
        precondition(money.display(strings, style: .compact, signed: true) == "+CN¥\u{00a0}1.23M")
        precondition(money.display(strings) == "CN¥\u{00a0}1,230,512.02")
        precondition(money.exactDescription == "+1230512.02 CNY")
        precondition(MoneyText.format("", currency: "CNY", strings: strings, style: .compact) == strings.text(.notAvailableMark))

        for language in [AppLanguage.english, .simplifiedChinese, .traditionalChinese, .japanese] {
            for (grouping, separator) in [("space", " "), (".", "."), ("none", "")] {
                let local = AppLocalization(language).withFormat(decimal: ",", grouping: grouping, date: "iso", time: "24h")
                precondition(MoneyText.format("1234560000000", currency: "CNY", strings: local, style: .compact) ==
                             "CN¥\u{00a0}1\(separator)234,56B")
            }
        }
    }

    private static func checkCrowdedComposition(_ strings: AppLocalization) {
        func row(_ id: String, _ amount: String?, state: ChartValueState = .verified) -> FinancialChartRow {
            FinancialChartRow(id: id, label: id, amount: amount.map { Money(amount: $0, currency: "CNY") }, state: state)
        }

        let assets = (1...12).map { row("asset-\($0)", $0 == 12 ? "0.0001" : "\($0).1234567800",
                                            state: $0 == 7 ? .provisional : .verified) }
        let liabilities = [row("loan", "-1.06"), row("other_liability", "-5.3456")]
        let excluded = [
            row("zero", "0.000"),
            row("known-only", "50", state: .knownSubtotal),
            row("missing", nil, state: .missing),
        ]
        let mixed = assets + liabilities + excluded
        let cases: [(CategoryDonutSide, [FinancialChartRow])] = [(.assets, assets), (.liabilities, liabilities)]
        for (side, expected) in cases {
            let plot = CategoryDonutPlot(rows: mixed, side: side)
            precondition(plot.slices.map(\.row.id) == expected.map(\.id))
            precondition(plot.slices.map(\.row.amount) == expected.map(\.amount))
            precondition(plot.slices.map(\.row.state) == expected.map(\.state))
            precondition(plot.slices.allSatisfy { $0.sectorSize > 0 })
            precondition(plot.zeroCount == 1 && plot.unplottedCount == mixed.count - 1 - expected.count)
        }

        let empty = CategoryDonutPlot(rows: excluded, side: .assets)
        precondition(empty.slices.isEmpty && empty.zeroCount == 1 && empty.unplottedCount == 2)
        let table = OverviewCompositionTableData(rows: [
            assetRow("Exact tiny", "0.0001", ratio: "0.000000372092"),
            assetRow("Real zero", "0", ratio: "0"),
            row("unknown", nil, state: .missing),
        ], strings: strings)
        let lines = table.tsv.split(separator: "\n")
        precondition(lines.count == 4)
        precondition(lines[0].split(separator: "\t").count == 4)
        precondition(lines[1].contains("0.0001 CNY") && lines[1].contains("0.000037%"))
        precondition(lines[2].contains("0 CNY") && lines[2].contains("0.00%"))
        precondition(!lines[3].contains("0 CNY") && lines[3].contains(strings.text(.unavailable)))

        let ratioRow = FinancialChartRow(id: "ratio", label: "Ratio", amount: nil, shareRatio: "0.65")
        let bpsRow = FinancialChartRow(id: "bps", label: "Bps", amount: nil, shareBps: 6500)
        let bothRow = FinancialChartRow(id: "both", label: "Both", amount: nil, shareRatio: "0.65", shareBps: 1200)
        let emptyShareRow = FinancialChartRow(id: "none", label: "None", amount: nil)
        precondition(ratioRow.shareText(strings) == "65.00%")
        precondition(bpsRow.shareText(strings) == "65.00%")
        precondition(bothRow.shareText(strings) == "65.00%")
        precondition(emptyShareRow.shareText(strings) == nil)

        func assetRow(_ label: String, _ amount: String, ratio: String) -> FinancialChartRow {
            .init(id: label, label: label, amount: Money(amount: amount, currency: "CNY"), shareRatio: ratio)
        }
    }

    private static func checkCompositionReadback(_ overview: Overview, strings: AppLocalization) {
        let assets = OverviewCompositionSide.assets.categories(overview)
        let debts = OverviewCompositionSide.liabilities.categories(overview)
        precondition(assets.count == 10 && debts.count == 2)
        precondition(assets.first { $0.key == "collectible" }?.amount == "0.0001")
        precondition(assets.first { $0.key == "etf" }?.state == .provisional)
        precondition(assets.first { $0.key == "receivable" }?.amount == "0")
        let missing = assets.first { $0.key == "insurance" }
        precondition(missing?.state == .missing && missing?.amount == nil && missing?.shareRatio == nil)
        let other = debts.first { $0.key == "other_liability" }
        precondition(other?.amount == "7.5" && other?.shareRatio == "0.6")
        for language in [AppLanguage.english, .simplifiedChinese, .traditionalChinese, .japanese] {
            let local = AppLocalization(language)
            let row = other?.row(side: .liabilities, currency: "CNY", strings: local)
            precondition(row?.label == local.catalog("catalog.history.category.other_liability"))
            precondition(row?.label != local.text(.assetOther))
        }
        let rows = debts.map { $0.row(side: .liabilities, currency: "CNY", strings: strings) }
        precondition(CategoryDonutPlot(rows: rows, side: .debtMagnitudes).slices.count == 2)
    }

    private static func checkOverviewConnections() throws {
        let sample: [(String, ChartValueState)] = [
            ("2026-11-23", .verified), ("2026-11-24", .verified),
            ("2026-11-25", .provisional), ("2026-11-26", .provisional),
            ("2026-11-27", .missing), ("2026-11-28", .verified),
            ("2026-11-29", .knownSubtotal), ("2026-11-30", .provisional),
            ("2026-12-02", .verified),
            ("2026-12-04", .verified),
        ]
        var points = DailyChartPoint.make(sample.enumerated().map { index, entry in
            .init(day: entry.0, amount: entry.1 == .missing ? nil : Money(amount: String(index), currency: "CNY"), state: entry.1)
        })
        // The closed-day wire response has a display total but no verified amount.
        let total = #"{"total":{"amount":"200","currency":"CNY"},"knownSubtotal":{"amount":"200","currency":"CNY"},"quality":{"availability":"full","coverage":"provisional","unpricedCount":0,"provisionalCount":1}}"#
        let decoded = try JSONDecoder().decode(NetWorthTrend.self, from: Data(#"""
        {"points":[{"localDate":"2026-12-03","status":"incomplete","complete":false,"netWorth":null,
                    "displayValuation":{"assets":\#(total),"liabilities":\#(total),"netWorth":\#(total)}}]}
        """#.utf8))
        let provisional = decoded.chartPoints[0]
        precondition(provisional.row.state == .provisional && provisional.row.coordinate == 200)
        points.insert(provisional, at: points.count - 1)
        let daily = DailyChartConnection.make(daily: points, shown: points)
        precondition(daily.map(\.id) == [
            "2026-11-23/2026-11-24", "2026-11-24/2026-11-25", "2026-11-25/2026-11-26",
            "2026-12-02/2026-12-03", "2026-12-03/2026-12-04",
        ])
        precondition(daily.map(\.provisional) == [false, true, true, true, true])

        let weekly = points.filter { ["2026-11-23", "2026-11-26", "2026-11-30", "2026-12-02", "2026-12-04"].contains($0.id) }
        precondition(DailyChartConnection.make(daily: points, shown: weekly).map(\.id) ==
                     ["2026-11-23/2026-11-26", "2026-12-02/2026-12-04"])
        let days = (1...31).map { String(format: "2026-10-%02d", $0) } + ["2026-11-01"]
        let monthBoundary = DailyChartPoint.make(days.map {
            .init(day: $0, amount: Money(amount: "0", currency: "CNY"), state: .verified)
        })
        precondition(DailyChartConnection.make(daily: monthBoundary, shown: [monthBoundary[0], monthBoundary[31]]).count == 1)
    }
}
