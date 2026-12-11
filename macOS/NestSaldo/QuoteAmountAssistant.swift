import SwiftUI

struct QuoteAmountAssistant: View {
    let paths: LedgerPaths
    let request: EntryQuoteRequest
    @Binding var amountA: String
    @Binding var amountB: String
    let strings: AppLocalization

    @Environment(\.themePalette) private var palette
    @State private var loadedRequest: EntryQuoteRequest?
    @State private var result: EntryQuoteResult?
    @State private var loadFailed = false
    @State private var message: String?
    @State private var calculating = false
    @State private var retry = 0
    @State private var calculationID: UUID?

    private struct Load: Equatable {
        let request: EntryQuoteRequest
        let retry: Int
    }

    private struct Sides: Equatable {
        let a, b: String
        var firstEmpty: Bool { a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var secondEmpty: Bool { b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var oneEmpty: Bool { firstEmpty != secondEmpty }
    }

    private var sides: Sides { Sides(a: amountA, b: amountB) }
    private var current: EntryQuoteResult? { loadedRequest == request ? result : nil }
    private var updating: Bool { calculating || (current == nil && !loadFailed) }
    private var usable: Bool { current?.status == "ready" || current?.status == "changed" }
    private static let moneyRules = DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 4)
    private static let quantityRules = DecimalDraftRules(allowsNegative: false, integerDigits: 18, fractionDigits: 8)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                if let reference = current?.quote {
                    Text(referenceLabel(reference))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(reference.value + " · " + strings.investment(request.kind == .fx ? "fill.fxBeforeFees" : "fill.tradeBeforeFees"))
                        .accessibilityIdentifier("entry-quote-reference")
                } else if let explanation {
                    Label(explanation, systemImage: explanationTone == .loss ? "exclamationmark.circle" : "clock")
                        .font(.caption).foregroundStyle(palette.textTone(explanationTone))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("entry-quote-status")
                }
                Spacer(minLength: 4)
                if updating { ProgressView().controlSize(.small) }
                if loadFailed {
                    Button(strings.text(.retry)) { retry += 1 }
                        .controlSize(.small)
                }
                if usable, sides.oneEmpty {
                    Button(strings.investment(request.kind == .fx ? "fill.useRate" : "fill.usePrice"), action: calculate)
                        .controlSize(.small)
                        .disabled(updating)
                        .help(strings.investment(request.kind == .fx ? "fill.fxBeforeFees" : "fill.tradeBeforeFees"))
                        .accessibilityIdentifier("entry-quote-calculate")
                }
            }
            if current?.quote != nil, let explanation {
                Label(explanation, systemImage: explanationTone == .loss ? "exclamationmark.circle" : "clock")
                    .font(.caption).foregroundStyle(palette.textTone(explanationTone))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("entry-quote-status")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.insetSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.panelBorder, lineWidth: palette.increasedContrast ? 1 : 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("entry-quote-assistant")
        .task(id: Load(request: request, retry: retry)) { await load() }
        .onChange(of: request) { calculationID = nil; calculating = false }
        .onChange(of: sides) { message = nil }
        .onDisappear { calculationID = nil; calculating = false }
    }

    private var explanation: String? {
        if let message { return strings.investment("fill." + message) }
        if loadFailed { return strings.investment("fill.failed") }
        if let current, current.status != "ready" {
            return strings.investment("fill." + current.status)
        }
        return nil
    }

    private var explanationTone: ProductTone {
        if loadFailed || message != nil { return .loss }
        return current?.status == "ready" ? .neutral : .warning
    }

    private func referenceLabel(_ reference: EntryQuoteResult.Reference) -> String {
        let value: String
        if let base = reference.baseCurrency {
            value = MoneyText.exchangeRate(reference.value, base: base, quote: reference.quoteCurrency, strings: strings)
        } else {
            let price = MoneyText.unitPrice(reference.value, currency: reference.quoteCurrency, strings: strings)
            if let unit = reference.quantityUnit, !unit.isEmpty {
                value = price + " / " + strings.investment(unit == "g" ? "entry.grams" : "entry.troyOunces")
            } else {
                value = price
            }
        }
        let source = MarketPresentation.source(reference.sourceKind, key: reference.sourceKey, strings: strings)
        return [value, source, strings.civilDate(reference.referenceDate),
                reference.delayed ? strings.investment("delayed") : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        let source = request
        result = nil
        message = nil
        loadFailed = false
        do {
            let response = try await LedgerClient.entryQuote(paths, request: source)
            guard !Task.isCancelled, source == request else { return }
            loadedRequest = source
            result = response
        } catch {
            if !Task.isCancelled, source == request { loadFailed = true }
        }
    }

    private func calculate() {
        let source = request
        let input = sides
        guard !calculating, usable, let expectedID = current?.quote?.id, input.oneEmpty else { return }
        let rules = source.kind == .trade && !input.firstEmpty ? Self.quantityRules : Self.moneyRules
        guard case let .success(canonical) = rules.parse(input.firstEmpty ? input.b : input.a, locale: strings.locale),
              MoneyText.direction(of: canonical) > 0 else {
            message = "invalid_amount"
            return
        }
        var lookup = source
        lookup.expectedQuoteId = expectedID
        if input.firstEmpty { lookup.amountB = canonical } else { lookup.amountA = canonical }
        message = nil
        calculating = true
        let id = UUID()
        calculationID = id
        Task {
            defer {
                if calculationID == id {
                    calculationID = nil
                    calculating = false
                }
            }
            do {
                let response = try await LedgerClient.entryQuote(paths, request: lookup)
                guard calculationID == id, loadedRequest == source, sides == input else { return }
                if response.status != "ready" {
                    if ["changed", "stale", "missing", "after_entry", "unit_mismatch", "reference_mismatch"].contains(response.status) {
                        result = response
                    } else {
                        message = response.status
                    }
                    return
                }
                guard let value = response.value else { return }
                let localized = value.replacingOccurrences(of: ".", with: strings.locale.decimalSeparator ?? ".")
                if response.filledSide == "a", input.firstEmpty { amountA = localized }
                if response.filledSide == "b", input.secondEmpty { amountB = localized }
            } catch {
                if calculationID == id, sides == input { message = "failed" }
            }
        }
    }
}
