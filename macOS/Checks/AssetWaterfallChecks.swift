import Foundation

enum AssetWaterfallChecks {
    static func run() {
        func step(_ kind: AssetWaterfallStep.Kind, _ id: String, _ value: String?, _ currency: String = "CNY") -> AssetWaterfallStep {
            let money = value.map { Money(amount: $0, currency: currency) }
            return AssetWaterfallStep(kind: kind, row: FinancialChartRow(id: id, label: id, amount: money,
                                                                         state: money == nil ? .missing : .verified))
        }
        let steps = [
            step(.opening, "start", "-10"),
            step(.change, "income", "20.125"),
            step(.change, "spending", "-3"),
            step(.groupSubtotal, "group-cash", "17.125"),
            step(.change, "zero", "0.0000"),
            step(.change, "price", nil),
            step(.change, "adjustment", "3.1250"),
            step(.groupSubtotal, "group-market", nil),
            step(.closing, "end", "10.2500"),
        ]
        let plot = AssetWaterfallPlot(steps: steps, currency: "CNY")
        precondition(plot.bars.map(\.id) == steps.map(\.id))
        precondition(plot.bars[1].start == -10 && plot.bars[1].end == 10.125)
        precondition(plot.bars[3].start == -10 && plot.bars[3].end == 7.125)
        precondition(plot.bars[4].start == 7.125 && plot.bars[4].end == 7.125)
        precondition(plot.bars[4].step.row.amount?.amount == "0.0000")
        precondition(plot.bars[5].end == nil && plot.bars[5].step.row.amount == nil)
        precondition(plot.bars[6].end == nil && plot.bars[6].step.row.amount?.amount == "3.1250")
        precondition(plot.bars[8].start == 0 && plot.bars[8].end == 10.25)
        precondition(plot.bars[8].step.row.amount?.amount == "10.2500")
        precondition(plot.domain == -10...10.25)
        let mixed = AssetWaterfallPlot(steps: [step(.opening, "start", "50"), step(.change, "foreign", "8", "USD")], currency: "CNY")
        precondition(mixed.bars[1].end == nil && mixed.bars[1].step.row.amount?.currency == "USD")

        for subtotal in ["20", nil] {
            let acrossGap = AssetWaterfallPlot(steps: [
                step(.opening, "start", "100"),
                step(.change, "unknown", nil),
                step(.groupSubtotal, "group-cash", subtotal),
                step(.change, "next-group", "5"),
            ], currency: "CNY")
            let missing = acrossGap.bars[1]
            let group = acrossGap.bars[2]
            let next = acrossGap.bars[3]
            precondition(missing.start == nil && missing.end == nil)
            if subtotal != nil {
                precondition(group.start == 100 && group.end == 120)
                precondition(next.start == 120 && next.end == 125)
            } else {
                precondition(group.start == nil && group.end == nil)
                precondition(next.start == nil && next.end == nil)
            }
        }
    }
}
