import SwiftUI

struct AssetWaterfallChart: View {
    let plot: AssetWaterfallPlot
    let strings: AppLocalization
    @Binding var selection: String?
    var selectable: (AssetWaterfallStep) -> Bool = { _ in true }
    var changeAmountStyle: MoneyText.Style = .full
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            ForEach(Array(plot.bars.enumerated()), id: \.element.id) { index, bar in
                if bar.step.kind == .closing || bar.step.kind == .groupSubtotal { stepDivider }
                Group {
                    if selectable(bar.step) {
                        Button { selection = bar.id } label: { rowContent(bar, compact: compact, isSelectable: true) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(bar.step.row.label)
                            .accessibilityValue(accessibleAmount(bar) + " · " + strings.text(bar.step.row.state.label))
                            .accessibilityAddTraits(selection == bar.id ? .isSelected : [])
                            .chartItemHover(detail(bar), in: hoverSpace, hover: $hover)
                    } else {
                        rowContent(bar, compact: compact, isSelectable: false)
                            .accessibilityElement(children: .combine)
                            .chartItemHover(detail(bar), in: hoverSpace, hover: $hover)
                    }
                }
                .accessibilityIdentifier("waterfall-step-" + bar.id)
                let nextIsChange = index + 1 < plot.bars.count && plot.bars[index + 1].step.kind == .change
                if bar.step.kind == .opening || (bar.step.kind == .groupSubtotal && nextIsChange) { stepDivider }
            }
        }
        .overlayPreferenceValue(WaterfallTrackBounds.self) { tracks in
            if !compact {
                bridgeLines(tracks)
            }
        }
    }

    private var stepDivider: some View {
        Rectangle()
            .fill(palette.panelBorder)
            .frame(height: 0.5)
            .padding(.vertical, 2)
            .accessibilityHidden(true)
    }

    private func bridgeLines(_ tracks: [String: Anchor<CGRect>]) -> some View {
        GeometryReader { geometry in
            Path { path in
                for (previous, next) in zip(plot.bars, plot.bars.dropFirst()) {
                    let boundary = next.step.kind == .change ? next.start : next.end
                    guard let from = tracks[previous.id], let to = tracks[next.id],
                          let start = previous.end, let end = boundary else { continue }
                    let before = geometry[from], after = geometry[to]
                    let x = before.minX + position(start, width: before.width)
                    let nextX = after.minX + position(end, width: after.width)
                    // A break in the running balance is a gap, not a bridge.
                    guard abs(nextX - x) < 0.75 else { continue }
                    path.move(to: CGPoint(x: x, y: before.midY + barHeight(previous) / 2))
                    path.addLine(to: CGPoint(x: nextX, y: after.midY - barHeight(next) / 2))
                }
            }
            .stroke(palette.chartNeutral, style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func rowContent(_ bar: AssetWaterfallPlot.Bar, compact: Bool, isSelectable: Bool) -> some View {
        let isSelected = isSelectable && selection == bar.id
        let isHovered = hover?.detail.id == bar.id
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(bar.step.row.label)
                    .fontWeight(bar.step.kind == .change ? .regular : .semibold)
                    .padding(.leading, bar.step.kind == .change ? 8 : 0)
                    .frame(width: compact ? nil : 162, alignment: .leading)
                if compact { Spacer(minLength: 4) }
                else { track(bar) }
                Text(amount(bar))
                    .font(.financialAmount(.callout))
                    .frame(width: compact ? nil : 120, alignment: .trailing)
                    .financialValueTone(bar.step.showsChange ? MoneyText.changeTone(bar.step.row.amount) : nil)
                    .accessibilityLabel(accessibleAmount(bar))
                if !compact {
                    Image(systemName: "chevron.forward")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .opacity(isSelectable ? 0.7 : 0)
                        .frame(width: 10)
                        .accessibilityHidden(true)
                }
            }
            if compact { track(bar) }
        }
        .font(.callout)
        .padding(.horizontal, 6)
        .padding(.vertical, compact ? 5 : 3.5)
        .frame(maxWidth: .infinity)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.selectionFill)
            } else if isHovered {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.rowHover)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isSelected)
        .contentShape(Rectangle())
    }

    private func detail(_ bar: AssetWaterfallPlot.Bar) -> ChartHoverDetail {
        let row = bar.step.row
        let tone = bar.step.showsChange ? MoneyText.changeTone(row.amount) : nil
        let primary = bar.step.showsChange
            ? strings.assetAmount(row.amount, signed: true, style: changeAmountStyle) : row.hoverValue(strings)
        var rows: [ChartHoverDetail.Row] = []
        if bar.step.showsChange, let end = bar.end {
            let canonical = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), end)
            rows.append(.init(strings.asset("ending"), MoneyText.format(canonical, currency: plot.currency, strings: strings)))
        }
        return .init(id: bar.id, title: row.label, primary: .init(primary, tone: tone), rows: rows,
                     status: row.state == .verified ? nil : .init(strings.text(row.state.label)))
    }

    private func position(_ value: Double, width: CGFloat) -> CGFloat {
        let domain = plot.domain
        let scale = max(abs(domain.lowerBound), abs(domain.upperBound))
        let low = domain.lowerBound / scale
        let span = domain.upperBound / scale - low
        return 3 + CGFloat((value / scale - low) / span) * max(0, width - 6)
    }

    private func barHeight(_ bar: AssetWaterfallPlot.Bar) -> CGFloat {
        bar.step.kind == .groupSubtotal ? 7 : 11
    }

    private func track(_ bar: AssetWaterfallPlot.Bar) -> some View {
        Canvas { context, size in
            let mid = size.height / 2
            let axis = CGRect(x: position(0, width: size.width) - 0.5, y: 0, width: 1, height: size.height)
            context.fill(Path(axis), with: .color(palette.chartGrid))
            guard let start = bar.start, let end = bar.end else {
                var gap = Path()
                gap.move(to: CGPoint(x: 0, y: mid))
                gap.addLine(to: CGPoint(x: size.width, y: mid))
                context.stroke(gap, with: .color(palette.chartNeutral), style: StrokeStyle(dash: [2, 4]))
                return
            }
            let startX = position(start, width: size.width)
            let endX = position(end, width: size.width)
            let height = barHeight(bar)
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
        .anchorPreference(key: WaterfallTrackBounds.self, value: .bounds) { [bar.id: $0] }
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

private struct WaterfallTrackBounds: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}
