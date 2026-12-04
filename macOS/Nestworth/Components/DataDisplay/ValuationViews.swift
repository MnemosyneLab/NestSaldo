import SwiftUI

struct MetricCard: View {
    let title: String
    let value: Valuation
    let id: String
    var prominent = false
    let strings: AppLocalization
    var tone: ProductTone? = nil

    var body: some View {
        let display = value.amount?.display(strings)
        VStack(alignment: .leading, spacing: prominent ? 5 : 4) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(display ?? strings.text(.notAvailableMark))
                .font(.financialAmount(size: prominent ? 46 : 24, weight: prominent ? .semibold : .medium))
                .financialValueTone(tone)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(strings.text(.labeledValue, title, display ?? strings.text(.unavailable)))
                .accessibilityIdentifier(id)
            if let qualifier = value.qualifier {
                let label = strings.text(qualifier)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

    var body: some View {
        let missing = quality.unpricedCount
        let verified = complete && quality.coverage == "verified"
        let status = strings.text(verified ? .complete : (missing > 0 || !complete ? .partial : .provisional))
        VStack(alignment: .leading, spacing: 5) {
            Text(strings.text(.completeness)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            if verified {
                StatusBadge(label: status, symbol: "checkmark.circle.fill", tone: .success)
                    .font(.system(size: 20, weight: .medium))
                    .accessibilityIdentifier("data-completeness")
            } else {
                Label(status, systemImage: "exclamationmark.circle")
                    .font(.system(size: 20, weight: .medium))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(status)
                    .accessibilityIdentifier("data-completeness")
            }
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
        HStack(spacing: 6) {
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
