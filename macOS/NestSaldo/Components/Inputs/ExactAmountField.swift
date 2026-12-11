import AppKit
import SwiftUI

struct ExactAmountField: View {
    let title: String
    @Binding var draft: String
    let currency: String
    let rules: DecimalDraftRules
    let displayFractionDigits: Int
    let showError: Bool
    let focus: FocusState<Bool>.Binding
    let strings: AppLocalization
    let accessibilityID: String
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(title) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    TextField(strings.catalog("catalog.inputAmountPlaceholder"), text: $draft)
                        .labelsHidden()
                        .accessibilityLabel(title)
                        .accessibilityHint(currency)
                        .accessibilityIdentifier(accessibilityID)
                        .font(.body.monospacedDigit())
                        .focused(focus)
                    Text(currency)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            switch rules.parse(draft, locale: strings.locale) {
            case .failure(let error) where showError:
                let message = switch error {
                case .empty: strings.catalog("catalog.inputRequired")
                case .invalid: strings.catalog("catalog.inputDecimalInvalid", strings.locale.decimalSeparator ?? ".")
                case .negative: strings.catalog("catalog.inputNegative")
                case .integerLimit: strings.catalog("catalog.inputWholeLimit", strings.count(rules.integerDigits))
                case .fractionLimit: strings.catalog("catalog.inputFractionLimit", strings.count(rules.fractionDigits))
                }
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(palette.textTone(.loss))
                    .accessibilityIdentifier(accessibilityID + "-error")
            case .success(let exact) where rules.roundsForDisplay(exact, fractionScale: displayFractionDigits):
                Text(strings.catalog("catalog.inputRoundsForDisplay"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            default:
                EmptyView()
            }
        }
        .accessibilityElement(children: .contain)
    }
}
