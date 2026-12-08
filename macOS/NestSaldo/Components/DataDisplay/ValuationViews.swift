import SwiftUI

extension VerticalAlignment {
    private struct FinancialAmountCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }

    static let financialAmountCenter = VerticalAlignment(FinancialAmountCenter.self)
}

struct MetricCard: View {
    let title: String
    let value: Valuation
    let id: String
    var prominent = false
    let strings: AppLocalization
    var tone: ProductTone? = nil
    var showsProvisionalQualifier = true

    var body: some View {
        let display = value.amount?.display(strings)
        VStack(alignment: .leading, spacing: prominent ? 6 : 4) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            FinancialAmountText(
                formatted: display ?? strings.text(.notAvailableMark),
                decimalSeparator: strings.decimalSeparator,
                size: prominent ? 42 : 23,
                weight: prominent ? .semibold : .medium,
                tone: tone
            )
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .alignmentGuide(.financialAmountCenter) { $0[VerticalAlignment.center] }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(strings.text(.labeledValue, title, display ?? strings.text(.unavailable)))
            .accessibilityIdentifier(id)
            if let qualifier = value.qualifier, showsProvisionalQualifier || qualifier != .provisional {
                let label = strings.text(qualifier)
                StatusBadge(label: label,
                            symbol: qualifier == .provisional ? "clock" : "info.circle",
                            tone: qualifier == .provisional ? .warning : .neutral)
                    .font(.caption.weight(.medium))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
                    .accessibilityIdentifier(id + "-qualifier")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ValuationQualityView: View {
    let quality: Valuation.Quality
    let complete: Bool
    let strings: AppLocalization
    let openDataHealth: () -> Void

    var body: some View {
        let missing = quality.unpricedCount
        let verified = complete && quality.coverage == "verified"
        let status = strings.text(verified ? .complete : (missing > 0 || !complete ? .partial : .provisional))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(strings.text(.completeness))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("overview-completeness-title")
                let destination = strings.maintenance("tab.health")
                Button(action: openDataHealth) {
                    Label(destination, systemImage: "arrow.up.right.circle")
                        .labelStyle(.iconOnly)
                        .font(.subheadline)
                        .foregroundStyle(.tint)
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .help(destination)
                .accessibilityIdentifier("overview-data-health")
            }
            StatusBadge(label: status,
                        symbol: verified ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
                        tone: verified ? .success : .warning)
                .font(.callout.weight(.semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(status)
                .accessibilityIdentifier("data-completeness")
            if missing > 0 {
                let missingLabel = missing == 1 ? strings.text(.missingValue) : strings.text(.missingValues, strings.count(missing))
                Text(missingLabel)
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(missingLabel)
                    .accessibilityIdentifier("missing-values")
            } else if !verified {
                Text(strings.text(.needsVerification)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReferenceDateLabel: View {
    let label: String
    let value: String
    let id: String
    let strings: AppLocalization

    var body: some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(strings.text(.labeledValue, label, value))
                .accessibilityIdentifier(id)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }
}
