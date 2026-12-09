import SwiftUI

struct AssetWaterfallChart: View {
    let plot: AssetWaterfallPlot
    let strings: AppLocalization
    @Binding var selection: String?
    var selectable: (AssetWaterfallStep) -> Bool = { _ in true }
    var changeAmountStyle: MoneyText.Style = .full
    @Environment(\.themePalette) private var palette
    @Namespace private var hoverSpace
    @State private var hover: ChartHover?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            rows(compact: false).frame(minWidth: 410)
            rows(compact: true)
        }
        .coordinateSpace(name: hoverSpace)
        .chartHoverCard(hover)
    }

    private func rows(compact: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(plot.bars) { bar in
                if bar.step.kind == .closing { Divider().padding(.vertical, 3) }
                Group {
                    if selectable(bar.step) {
                        Button { selection = bar.id } label: { rowContent(bar, compact: compact) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(bar.step.row.label)
                            .accessibilityValue(accessibleAmount(bar) + " · " + strings.text(bar.step.row.state.label))
                            .accessibilityAddTraits(selection == bar.id ? .isSelected : [])
                    } else {
                        rowContent(bar, compact: compact).accessibilityElement(children: .combine)
                    }
                }
                .accessibilityIdentifier("waterfall-step-" + bar.id)
                .chartItemHover(detail(bar), in: hoverSpace, hover: $hover)
            }
        }
    }

    private func rowContent(_ bar: AssetWaterfallPlot.Bar, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Image(systemName: symbol(bar))
                    .frame(width: 16)
                    .foregroundStyle(tint(bar))
                    .accessibilityHidden(true)
                Text(bar.step.row.label)
                    .fontWeight(bar.step.kind == .change ? .regular : .semibold)
                    .frame(width: compact ? nil : 124, alignment: .leading)
                if compact { Spacer(minLength: 4) }
                else { track(bar) }
                Text(amount(bar))
                    .monospacedDigit()
                    .frame(width: compact ? nil : 120, alignment: .trailing)
                    .financialValueTone(bar.step.showsChange ? MoneyText.changeTone(bar.step.row.amount) : nil)
                    .accessibilityLabel(accessibleAmount(bar))
            }
            if compact { track(bar) }
        }
        .font(.callout)
        .padding(.horizontal, 5)
        .padding(.vertical, compact ? 5 : 3)
        .frame(maxWidth: .infinity)
        .background {
            if (hover?.detail.id ?? selection) == bar.id {
                RoundedRectangle(cornerRadius: 5).fill(palette.selectionFill)
            }
        }
        .contentShape(Rectangle())
    }

    private func detail(_ bar: AssetWaterfallPlot.Bar) -> ChartHoverDetail {
        let row = bar.step.row
        let quality = row.state == .verified ? nil : strings.text(row.state.label)
        let lines: [String]
        if bar.step.showsChange {
            let opening = plot.bars.first { $0.step.kind == .opening }?.step.row.amount
            let closing = plot.bars.first { $0.step.kind == .closing }?.step.row.amount
            lines = [
                strings.text(.labeledValue, strings.asset("beginning"), strings.assetAmount(opening)),
                strings.text(.labeledValue, strings.asset("change"), strings.assetAmount(row.amount, signed: true, style: changeAmountStyle)),
                strings.text(.labeledValue, strings.asset("ending"), strings.assetAmount(closing)),
                quality
            ].compactMap { $0 }
        } else {
            lines = [row.hoverValue(strings), quality].compactMap { $0 }
        }
        return .init(id: bar.id, title: row.label, lines: lines)
    }

    private func track(_ bar: AssetWaterfallPlot.Bar) -> some View {
        Canvas { context, size in
            let domain = plot.domain
            let scale = max(abs(domain.lowerBound), abs(domain.upperBound))
            let low = domain.lowerBound / scale
            let span = domain.upperBound / scale - low
            func x(_ value: Double) -> CGFloat {
                3 + CGFloat((value / scale - low) / span) * max(0, size.width - 6)
            }
            let mid = size.height / 2
            let axis = CGRect(x: x(0) - 0.5, y: 0, width: 1, height: size.height)
            context.fill(Path(axis), with: .color(palette.chartGrid))
            guard let start = bar.start, let end = bar.end else {
                var gap = Path()
                gap.move(to: CGPoint(x: 0, y: mid))
                gap.addLine(to: CGPoint(x: size.width, y: mid))
                context.stroke(gap, with: .color(palette.chartNeutral), style: StrokeStyle(dash: [2, 4]))
                return
            }
            let startX = x(start)
            let endX = x(end)
            let height: CGFloat = bar.step.kind == .groupSubtotal ? 7 : 11
            let left = min(startX, endX)
            let width = max(2, abs(endX - startX))
            let rect = CGRect(x: left, y: mid - height / 2, width: width, height: height)
            let path = Path(roundedRect: rect, cornerRadius: 2)
            if bar.step.kind == .groupSubtotal {
                context.stroke(path, with: .color(tint(bar)), lineWidth: 1.5)
            } else {
                context.fill(path, with: .color(tint(bar)))
            }
        }
        .frame(height: 20)
        .accessibilityHidden(true)
    }

    private func amount(_ bar: AssetWaterfallPlot.Bar) -> String {
        guard let money = bar.step.row.amount else { return strings.text(.unavailable) }
        return strings.assetAmount(money, signed: bar.step.showsChange, style: bar.step.showsChange ? changeAmountStyle : .full)
    }

    private func accessibleAmount(_ bar: AssetWaterfallPlot.Bar) -> String {
        let exact = bar.step.showsChange && changeAmountStyle == .compact ? bar.step.row.amount?.exactDescription : nil
        return exact ?? amount(bar)
    }

    private func symbol(_ bar: AssetWaterfallPlot.Bar) -> String {
        guard let amount = bar.step.row.amount else { return "questionmark.circle" }
        switch bar.step.kind {
        case .opening: return "circle"
        case .closing: return "circle.inset.filled"
        case .groupSubtotal: return "sum"
        case .change:
            switch MoneyText.direction(of: amount.amount) {
            case 1: return "plus"
            case -1: return "minus"
            default: return "equal"
            }
        }
    }

    private func tint(_ bar: AssetWaterfallPlot.Bar) -> Color {
        guard let amount = bar.step.row.amount, bar.step.kind == .change else {
            return bar.step.kind == .opening || bar.step.kind == .closing ? palette.series : palette.chartNeutral
        }
        switch MoneyText.direction(of: amount.amount) {
        case 1: return palette.chartTone(.success)
        case -1: return palette.chartTone(.loss)
        default: return palette.chartNeutral
        }
    }
}
