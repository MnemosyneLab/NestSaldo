import SwiftUI

struct BarChartExample: View {
    let strings: AppLocalization

    @State private var orientation: CategoryChartOrientation = .horizontal
    @State private var showPercentage = false

    var body: some View {
        let rows = sample
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    orientationPicker.fixedSize()
                    unitPicker.fixedSize()
                }
                VStack(alignment: .leading) {
                    orientationPicker
                    unitPicker
                }
            }
            ChartPanel(title: strings.catalog("catalog.charts.barsTitle"),
                       subtitle: strings.catalog(showPercentage ? "catalog.charts.barsPercentSubtitle" :
                            "catalog.charts.barsAmountSubtitle"),
                       rows: rows, strings: strings) { selection in
                CategoryBarChart(rows: rows, orientation: orientation, strings: strings, selection: selection)
            }
        }
    }

    private var orientationPicker: some View {
        Picker(strings.catalog("catalog.charts.barDirection"), selection: $orientation) {
            Text(strings.catalog("catalog.charts.horizontal")).tag(CategoryChartOrientation.horizontal)
            Text(strings.catalog("catalog.charts.vertical")).tag(CategoryChartOrientation.vertical)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("catalog-bars-orientation")
    }

    private var unitPicker: some View {
        Picker(strings.catalog("catalog.charts.unit"), selection: $showPercentage) {
            Text(strings.catalog("catalog.charts.amount")).tag(false)
            Text(strings.catalog("catalog.charts.percent")).tag(true)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("catalog-bars-unit")
    }

    private var sample: [FinancialChartRow] {
        // Percentages are independent authoritative fixture strings. Neither
        // display rounding nor plotted coordinates determine these values.
        [
            row("savings", title: "savings", amount: "180", percentage: "18"),
            row("market", title: "market", amount: "-120", percentage: "-12"),
            row("dividend", title: "dividends", amount: "75.007", percentage: "7.5007", state: .provisional),
            row("fees", title: "fees", amount: "0", percentage: "0"),
            row("adjustment", title: "adjustments", amount: nil, percentage: nil, state: .missing)
        ]
    }

    private func row(_ id: String, title: String, amount: String?, percentage: String?,
                     state: ChartValueState = .verified) -> FinancialChartRow {
        FinancialChartRow(id: id, label: strings.catalog("catalog.charts." + title),
                          amount: amount.map { Money(amount: $0, currency: "CNY") },
                          state: state, percentage: showPercentage ? percentage : nil)
    }
}

struct DonutChartExample: View {
    let strings: AppLocalization

    private enum Sample { case assets, liabilities, expanded }
    @State private var sample: Sample = .assets

    var body: some View {
        let rows = sampleRows.map { source in
            var row = source
            row.shareRatio = sampleShares[row.id]
            return row
        }
        VStack(alignment: .leading, spacing: 12) {
            Picker(strings.catalog("catalog.charts.compositionSample"), selection: $sample) {
                Text(strings.text(.assets)).tag(Sample.assets)
                Text(strings.text(.liabilities)).tag(Sample.liabilities)
                Text(strings.catalog("catalog.charts.crowded")).tag(Sample.expanded)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("catalog-donut-sample")

            ChartPanel(title: strings.catalog("catalog.charts.donutTitle"),
                       subtitle: strings.catalog(sample == .liabilities ? "catalog.charts.liabilitiesSubtitle" :
                            "catalog.charts.assetsSubtitle"),
                       rows: rows, strings: strings) { selection in
                CategoryDonutChart(rows: rows, side: sample == .liabilities ? .liabilities : .assets,
                                   strings: strings, selection: selection)
            }
            .id(sample)
        }
    }

    // Authoritative sample fractions for the same valued inputs shown below.
    private var sampleShares: [String: String] {
        switch sample {
        case .assets: [
                "cash": "0.48252773763787392381",
                "stock": "0.32848223178729212269",
                "bond": "0.12733370854332784101",
                "metal": "0.061656322031506112487",
                "receivable": "0E+4",
            ]
        case .expanded: [
                "cash": "0.36682432640354629455",
                "stock": "0.24971678105132259530",
                "bond": "0.096800863912046938841",
                "metal": "0.046871997262675359860",
                "receivable": "0E+4",
                "pension": "0.095781907449814865800",
                "property": "0.071326952356245112830",
                "etf": "0.053316896886293221840",
                "collectible": "0.019360172782409387768",
                "fund": "0.00000010189564622320730404",
            ]
        case .liabilities: [
                "mortgage": "0.80154632555033263980",
                "creditCard": "0.19845367444966736020",
                "autoLoan": "0E+3",
            ]
        }
    }

    private var sampleRows: [FinancialChartRow] {
        switch sample {
        case .assets: assetRows
        case .liabilities:
            [
                liability("mortgage", amount: "-780.125"),
                liability("creditCard", amount: "-193.15", state: .provisional),
                liability("personalLoan", amount: nil, state: .missing),
                liability("autoLoan", amount: "0")
            ]
        case .expanded:
            assetRows + [
                asset("pension", title: .assetPension, amount: "94"),
                asset("property", title: .assetProperty, amount: "70"),
                asset("etf", title: .assetETF, amount: "52.325"),
                asset("collectible", title: .assetCollectible, amount: "19"),
                asset("fund", title: .assetFund, amount: "0.0001")
            ]
        }
    }

    private var assetRows: [FinancialChartRow] {
        [
            asset("cash", title: .assetCash, amount: "360"),
            asset("stock", title: .assetStock, amount: "245.0711", state: .provisional),
            asset("bond", title: .assetBond, amount: "95"),
            asset("metal", title: .assetMetal, amount: "46"),
            asset("receivable", title: .assetReceivable, amount: "0"),
            asset("insurance", title: .assetInsurance, amount: nil, state: .missing)
        ]
    }

    private func asset(_ id: String, title: AppText, amount: String?,
                       state: ChartValueState = .verified) -> FinancialChartRow {
        row(id, title: strings.text(title), amount: amount, state: state)
    }

    private func liability(_ id: String, amount: String?,
                           state: ChartValueState = .verified) -> FinancialChartRow {
        row(id, title: strings.catalog("catalog.charts." + id), amount: amount, state: state)
    }

    private func row(_ id: String, title: String, amount: String?, state: ChartValueState) -> FinancialChartRow {
        FinancialChartRow(id: id, label: title, amount: amount.map { Money(amount: $0, currency: "CNY") }, state: state)
    }
}
