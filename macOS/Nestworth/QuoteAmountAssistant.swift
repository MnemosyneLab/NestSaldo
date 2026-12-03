import SwiftUI

struct EntryQuoteRequest: Encodable, Equatable, Sendable {
    enum Kind: String, Encodable, Sendable { case fx, trade }

    let kind: Kind
    var currencyA: String? = nil
    let currencyB: String
    var instrumentId: String? = nil
    var quantityUnit: String? = nil
    var effectiveAt: String? = nil
    var effectiveLocalDate: String? = nil
    var effectiveLocalTime: String? = nil
    var amountA: String? = nil
    var amountB: String? = nil
    var expectedQuoteId: String? = nil
}

struct EntryQuoteResult: Decodable, Sendable {
    struct Reference: Decodable, Sendable {
        let id, value, quoteCurrency, sourceKind, sourceKey, referenceDate: String
        let baseCurrency, quantityUnit: String?
        let delayed: Bool
    }

    let status: String
    let quote: Reference?
    let filledSide, value: String?
}

struct QuoteAmountAssistant: View {
    let paths: LedgerPaths
    let request: EntryQuoteRequest
    @Binding var amountA: String
    @Binding var amountB: String
    let strings: AppLocalization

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
            if let reference = current?.quote {
                Text(referenceLabel(reference))
                    .font(.callout).monospacedDigit()
                    .help(reference.value)
                    .accessibilityIdentifier("entry-quote-reference")
            }
            if let explanation {
                Text(explanation).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("entry-quote-status")
            }
            HStack(spacing: 8) {
                Button(strings.investment(request.kind == .fx ? "fill.useRate" : "fill.usePrice"), action: calculate)
                    .disabled(!usable || !sides.oneEmpty || updating)
                    .accessibilityIdentifier("entry-quote-calculate")
                if loadFailed {
                    Button(strings.text(.retry)) { retry += 1 }
                }
                if updating { ProgressView().controlSize(.small) }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))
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
        if current == nil { return strings.investment("fill.loading") }
        if sides.firstEmpty && sides.secondEmpty { return strings.investment("fill.one") }
        if !sides.oneEmpty { return strings.investment("fill.alreadyFilled") }
        return strings.investment(request.kind == .fx ? "fill.fxBeforeFees" : "fill.tradeBeforeFees")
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
