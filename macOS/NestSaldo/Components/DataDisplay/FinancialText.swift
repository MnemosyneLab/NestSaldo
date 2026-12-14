import Foundation
import SwiftUI

struct Money: Decodable, Equatable, Sendable {
    let amount: String
    let currency: String

    var exactDescription: String { amount + " " + currency }

    func display(_ strings: AppLocalization, style: MoneyText.Style = .full, signed: Bool = false) -> String {
        MoneyText.format(amount, currency: currency, strings: strings, style: style, signed: signed)
    }

    func signedAccountValue(liability: Bool) -> Money {
        Money(amount: MoneyText.signedAccountValue(amount, liability: liability), currency: currency)
    }
}

extension Font {
    static func financialAmount(_ style: TextStyle, weight: Weight = .semibold) -> Font {
        .system(style, design: .serif, weight: weight).monospacedDigit()
    }

    static func financialAmount(size: CGFloat, weight: Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif).monospacedDigit()
    }
}

enum FinancialAmountRole {
    case title2
    case title3
    case headline
    case body
    case row
    case rowMedium
    case caption
    case captionRegular

    var font: Font {
        switch self {
        case .title2: .financialAmount(.title2)
        case .title3: .financialAmount(.title3)
        case .headline: .financialAmount(.headline)
        case .body: .financialAmount(.body)
        case .row: .financialAmount(.callout)
        case .rowMedium: .financialAmount(.callout, weight: .medium)
        case .caption: .financialAmount(.caption, weight: .medium)
        case .captionRegular: .financialAmount(.caption, weight: .regular)
        }
    }
}

/// Standardized inline, row, detail, and table-cell monetary display using tabular serif typography.
struct FinancialValueText: View {
    let text: String
    var role: FinancialAmountRole = .row
    var tone: ProductTone? = nil
    var helpText: String? = nil

    init(_ text: String, role: FinancialAmountRole = .row, tone: ProductTone? = nil, help: String? = nil) {
        self.text = text
        self.role = role
        self.tone = tone
        self.helpText = help
    }

    init(_ money: Money?, strings: AppLocalization, style: MoneyText.Style = .full, signed: Bool = false,
         role: FinancialAmountRole = .row, tone: ProductTone? = nil, colorBySign: Bool = false,
         unavailable: String? = nil) {
        self.text = money?.display(strings, style: style, signed: signed) ?? (unavailable ?? strings.text(.notAvailableMark))
        self.role = role
        self.tone = tone ?? (colorBySign ? MoneyText.changeTone(money) : nil)
        self.helpText = money?.exactDescription
    }

    var body: some View {
        let label = Text(text)
            .font(role.font)
            .financialValueTone(tone)
        if let helpText {
            label.help(helpText)
        } else {
            label
        }
    }
}

private struct FinancialValueTone: ViewModifier {
    let tone: ProductTone?
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content.foregroundStyle(tone.map(palette.textTone) ?? Color.primary)
    }
}

extension View {
    func financialValueTone(_ tone: ProductTone?) -> some View {
        modifier(FinancialValueTone(tone: tone))
    }

    @ViewBuilder
    func exactAmountHelp(_ amount: Money?) -> some View {
        if let amount { help(amount.exactDescription) }
        else { self }
    }
}

enum MoneyText {
    enum Style { case full, compact }

    struct DisplayParts: Equatable {
        let prefix: String
        let integer: String
        let fraction: String
    }

    static func displayParts(of formatted: String, decimalSeparator: String) -> DisplayParts {
        guard let space = formatted.firstIndex(of: "\u{00A0}") else {
            return DisplayParts(prefix: "", integer: formatted, fraction: "")
        }
        let split = formatted.index(after: space)
        let prefix = String(formatted[..<split])
        let rest = formatted[split...]
        if !decimalSeparator.isEmpty,
           let last = rest.last, last.isASCII, last.isNumber,
           !rest.contains("e"),
           let separatorRange = rest.range(of: decimalSeparator, options: .backwards) {
            let tail = rest[separatorRange.upperBound...]
            if !tail.isEmpty, tail.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return DisplayParts(
                    prefix: prefix,
                    integer: String(rest[..<separatorRange.lowerBound]),
                    fraction: String(rest[separatorRange.lowerBound...])
                )
            }
        }
        return DisplayParts(prefix: prefix, integer: String(rest), fraction: "")
    }

    private static let compactUnits = [(shift: 3, suffix: "K"), (shift: 6, suffix: "M"), (shift: 9, suffix: "B")]
    // Position currency marks consistently even when the configured grouping
    // separator is a space. Currency marks and the value stay together.
    private static let separator = "\u{00A0}"
    private static let prefixes = [
        "AUD": "A$", "CHF": "CHF", "CNY": "CN¥", "EUR": "€", "GBP": "£",
        "HKD": "HK$", "JPY": "JP¥", "KRW": "₩", "SGD": "S$", "TWD": "NT$", "USD": "US$",
    ]

    private struct Digits {
        let negative: Bool
        let whole: [UInt8]
        let fraction: [UInt8]

        init?(_ amount: String) {
            let sign = amount.first
            negative = sign == "-"
            let unsigned = sign == "-" || sign == "+" ? amount.dropFirst() : amount[...]
            let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count),
                  parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
            whole = Array(parts[0].utf8)
            fraction = parts.count == 2 ? Array(parts[1].utf8) : []
        }

        var isZero: Bool { whole.allSatisfy { $0 == 48 } && fraction.allSatisfy { $0 == 48 } }

        func canonical(shifting point: Int) -> String {
            let all = whole + fraction
            let boundary = whole.count + point
            let value: String
            if boundary <= 0 {
                value = "0." + String(repeating: "0", count: -boundary) + String(decoding: all, as: UTF8.self)
            } else if boundary >= all.count {
                value = String(decoding: all, as: UTF8.self) + String(repeating: "0", count: boundary - all.count)
            } else {
                value = String(decoding: all.prefix(boundary), as: UTF8.self) + "."
                    + String(decoding: all.dropFirst(boundary), as: UTF8.self)
            }
            return (negative ? "-" : "") + value
        }
    }

    static func direction(of amount: String) -> Int {
        guard let digits = Digits(amount), !digits.isZero else { return 0 }
        return digits.negative ? -1 : 1
    }

    // Liability accounts store the amount owed. In balance views the same
    // amount is a deduction, with its original decimal precision preserved.
    static func signedAccountValue(_ amount: String, liability: Bool) -> String {
        guard liability else { return amount }
        switch direction(of: amount) {
        case -1: return String(amount.dropFirst())
        case 1: return "-" + (amount.hasPrefix("+") ? String(amount.dropFirst()) : amount)
        default: return amount
        }
    }

    // Accepts an account balance on the user's signed display basis.
    static func cardBalanceKey(_ amount: String) -> String {
        switch direction(of: amount) {
        case 1: "card.overpayment"
        case -1: "card.owed"
        default: "card.settled"
        }
    }

    static func changeTone(_ amount: Money?) -> ProductTone? {
        changeTone(for: amount?.amount)
    }

    static func changeTone(for value: String?) -> ProductTone? {
        guard let value else { return nil }
        switch direction(of: value) {
        case 1: return .success
        case -1: return .loss
        default: return nil
        }
    }

    static func format(_ amount: String, currency: String, strings: AppLocalization = AppLocalization(.english),
                       style: Style = .full, signed: Bool = false, showsCurrency: Bool = true) -> String {
        guard let digits = Digits(amount) else { return strings.text(.notAvailableMark) }
        let prefix = showsCurrency ? (prefixes[currency] ?? currency) + separator : ""
        let head = sign(digits, signed: signed) + prefix
        if style == .compact, let compact = compactMagnitude(digits, strings: strings) { return head + compact }
        let scale = currency == "JPY" || currency == "KRW" ? 0 : 2
        return head + magnitude(digits, minimum: scale, maximum: scale, strings: strings)
    }

    static func audit(_ money: Money, strings: AppLocalization, signed: Bool = false) -> String {
        guard let digits = Digits(money.amount) else { return money.exactDescription }
        let minimum = money.currency == "JPY" || money.currency == "KRW" ? 0 : 2
        let scale = max(minimum, digits.fraction.count)
        let prefix = (prefixes[money.currency] ?? money.currency) + separator
        return sign(digits, signed: signed) + prefix + magnitude(digits, minimum: minimum, maximum: scale, strings: strings)
    }

    // The caller supplies an already scaled percentage (12.5 means 12.50%).
    static func percentage(_ exact: String, strings: AppLocalization, signed: Bool = false,
                           preservesPrecision: Bool = false) -> String {
        guard let digits = Digits(exact) else { return strings.text(.notAvailableMark) }
        let maximum = preservesPrecision ? max(2, digits.fraction.count) : 2
        return sign(digits, signed: signed) + magnitude(digits, minimum: 2, maximum: maximum, strings: strings) + "%"
    }

    static func roundedPercentage(_ exact: String, strings: AppLocalization) -> String {
        percentage(exact, strings: strings, signed: true)
    }

    static func ratio(_ exact: String, strings: AppLocalization, signed: Bool = false,
                      preservesPrecision: Bool = false) -> String {
        guard let digits = Digits(exact) else { return strings.text(.notAvailableMark) }
        return percentage(digits.canonical(shifting: 2), strings: strings, signed: signed,
                          preservesPrecision: preservesPrecision)
    }

    static func basisPoints(_ value: Int, strings: AppLocalization) -> String {
        guard let digits = Digits(String(value)) else { return strings.text(.notAvailableMark) }
        return percentage(digits.canonical(shifting: -2), strings: strings)
    }

    static func exchangeRate(_ exact: String, base: String, quote: String, strings: AppLocalization) -> String {
        "1" + separator + base + " = " + rate(exact, strings: strings) + separator + quote
    }

    static func rate(_ exact: String, strings: AppLocalization) -> String {
        number(exact, minimum: 0, maximum: 6, strings: strings)
    }

    static func unitPrice(_ exact: String, currency: String? = nil, strings: AppLocalization) -> String {
        let value = number(exact, minimum: 2, maximum: 6, strings: strings)
        return currency.map { value + separator + $0 } ?? value
    }

    static func quantity(_ exact: String, unit: String? = nil, precision: Int = 12, strings: AppLocalization) -> String {
        let value = number(exact, minimum: 0, maximum: precision, strings: strings)
        return unit.flatMap { $0.isEmpty ? nil : value + separator + $0 } ?? value
    }

    static func axis(_ value: Double, strings: AppLocalization, percentage: Bool = false) -> String {
        guard value.isFinite else { return strings.text(.notAvailableMark) }
        // Chart geometry is already a Double. Its labels have their own compact scale.
        let steps: [(threshold: Double, suffix: String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
        let step = percentage ? nil : steps.first { abs(value) >= $0.threshold }
        let scaled = value / (step?.threshold ?? 1)
        let canonical = String(format: "%.16f", locale: Locale(identifier: "en_US_POSIX"), scaled)
        return number(canonical, minimum: 0, maximum: 2, strings: strings) + (step?.suffix ?? (percentage ? "%" : ""))
    }

    static func axis(_ value: Double, axis: AmountAxis, strings: AppLocalization) -> String {
        guard value.isFinite else { return strings.text(.notAvailableMark) }
        let scaled = value / axis.scale
        // The unlocalized formatter retains the Double's fractional bits;
        // localized Foundation formatting can round very large values early.
        let canonical = String(format: "%.16f", locale: Locale(identifier: "en_US_POSIX"), scaled)
        return number(canonical, minimum: 0, maximum: axis.precision, strings: strings) + axis.suffix
    }

    private static func number(_ value: String, minimum: Int, maximum: Int, strings: AppLocalization) -> String {
        guard let digits = Digits(value) else { return strings.text(.notAvailableMark) }
        return sign(digits, signed: false) + magnitude(digits, minimum: minimum, maximum: maximum, strings: strings)
    }

    private static func sign(_ digits: Digits, signed: Bool) -> String {
        if digits.isZero { return "" }
        return digits.negative ? "−" : signed ? "+" : ""
    }

    private static func compactMagnitude(_ value: Digits, strings: AppLocalization) -> String? {
        let wholeCount = value.whole.drop(while: { $0 == 48 }).count
        guard let index = compactUnits.lastIndex(where: { wholeCount > $0.shift }),
              let scaled = Digits(value.canonical(shifting: -compactUnits[index].shift)) else { return nil }
        let rounded = round(scaled, scale: 2)
        // A rounded 1000.00 has four whole digits and carries into the next unit.
        if index + 1 < compactUnits.count, rounded.drop(while: { $0 == 48 }).count > 5,
           let promoted = Digits(value.canonical(shifting: -compactUnits[index + 1].shift)) {
            return render(round(promoted, scale: 2), scale: 2, minimum: 2, strings: strings) + compactUnits[index + 1].suffix
        }
        return render(rounded, scale: 2, minimum: 2, strings: strings) + compactUnits[index].suffix
    }

    private static func magnitude(_ value: Digits, minimum: Int, maximum: Int, strings: AppLocalization) -> String {
        let rounded = round(value, scale: maximum)
        if !value.isZero, rounded.allSatisfy({ $0 == 48 }),
           let first = value.fraction.firstIndex(where: { $0 != 48 }) {
            let significant = value.fraction[first...]
            let precision = significant.lastIndex(where: { $0 != 48 }) == first ? 1 : 2
            let scale = first + precision
            if scale > 12 {
                let tail = String(decoding: significant.dropFirst(), as: UTF8.self)
                let firstDigit = String(decoding: significant.prefix(1), as: UTF8.self)
                guard let mantissa = Digits(tail.isEmpty ? firstDigit : firstDigit + "." + tail) else { return firstDigit }
                let places = precision - 1
                let rounded = round(mantissa, scale: places)
                let carried = rounded.first != 48
                let normalized = carried ? Array(rounded.dropLast()) : rounded
                return render(normalized, scale: places, minimum: places, strings: strings)
                    + "e−" + String(carried ? first : first + 1)
            }
            return render(round(value, scale: scale), scale: scale, minimum: minimum, strings: strings)
        }
        return render(rounded, scale: maximum, minimum: minimum, strings: strings)
    }

    private static func round(_ value: Digits, scale: Int) -> [UInt8] {
        var digits = [UInt8(48)] + value.whole + value.fraction.prefix(scale)
        digits += Array(repeating: 48, count: max(0, scale - value.fraction.count))
        guard value.fraction.count > scale else { return digits }
        let next = value.fraction[scale]
        let tail = value.fraction.dropFirst(scale + 1)
        if next > 53 || (next == 53 && (tail.contains { $0 != 48 } || digits[digits.count - 1] % 2 != 0)) {
            for index in digits.indices.reversed() {
                if digits[index] != 57 {
                    digits[index] += 1
                    break
                }
                digits[index] = 48
            }
        }
        return digits
    }

    private static func render(_ digits: [UInt8], scale: Int, minimum: Int, strings: AppLocalization) -> String {
        let integer = digits.dropLast(scale).drop(while: { $0 == 48 })
        let grouped = integer.enumerated().reduce(into: "") { result, item in
            if item.offset > 0 && (integer.count - item.offset) % 3 == 0 { result += strings.groupingSeparator }
            result.append(Character(UnicodeScalar(item.element)))
        }
        var fraction = Array(digits.suffix(scale))
        while fraction.count > minimum && fraction.last == 48 { fraction.removeLast() }
        let decimal = fraction.isEmpty ? "" : strings.decimalSeparator + String(decoding: fraction, as: UTF8.self)
        return (grouped.isEmpty ? "0" : grouped) + decimal
    }
}


struct FinancialAmountText: View {
    let formatted: String
    let decimalSeparator: String
    var size: CGFloat
    var weight: Font.Weight = .semibold
    var tone: ProductTone? = nil
    var emphasizeHierarchy: Bool = true
    @Environment(\.themePalette) private var palette

    var body: some View {
        let color = tone.map(palette.textTone) ?? Color.primary
        let parts = MoneyText.displayParts(of: formatted, decimalSeparator: decimalSeparator)
        let prefixSize = (size * (size >= 36 ? 0.62 : 0.80)).rounded()
        let fractionSize = (size * (size >= 36 ? 0.72 : 0.86)).rounded()
        let prefixOpacity = palette.increasedContrast ? 0.92 : 0.66
        let fractionOpacity = palette.increasedContrast ? 0.92 : 0.62

        composedText(parts: parts, color: color, prefixSize: prefixSize,
                     fractionSize: fractionSize, prefixOpacity: prefixOpacity,
                     fractionOpacity: fractionOpacity)
            .tracking(size >= 36 ? -0.5 : -0.15)
    }

    private func composedText(parts: MoneyText.DisplayParts, color: Color, prefixSize: CGFloat,
                              fractionSize: CGFloat, prefixOpacity: Double, fractionOpacity: Double) -> Text {
        let prefixText = Text(verbatim: parts.prefix)
            .font(.financialAmount(size: prefixSize, weight: .medium))
            .foregroundStyle(color.opacity(prefixOpacity))
        let integerText = Text(verbatim: parts.integer)
            .font(.financialAmount(size: size, weight: weight))
            .foregroundStyle(color)
        let fractionText = Text(verbatim: parts.fraction)
            .font(.financialAmount(size: emphasizeHierarchy ? fractionSize : size,
                                   weight: emphasizeHierarchy ? .regular : weight))
            .foregroundStyle(emphasizeHierarchy ? color.opacity(fractionOpacity) : color)

        switch (!parts.prefix.isEmpty, !parts.fraction.isEmpty) {
        case (true, true):
            return Text("\(prefixText)\(integerText)\(fractionText)")
        case (true, false):
            return Text("\(prefixText)\(integerText)")
        case (false, true):
            return Text("\(integerText)\(fractionText)")
        case (false, false):
            return integerText
        }
    }
}

struct ChangeText: View {
    let value: Money
    let strings: AppLocalization
    var pill: Bool = false
    var style: MoneyText.Style = .full
    var role: FinancialAmountRole = .row
    @Environment(\.themePalette) private var palette

    var body: some View {
        let direction = MoneyText.direction(of: value.amount)
        let tone: ProductTone = direction > 0 ? .success : direction < 0 ? .loss : .neutral
        let symbol = direction > 0 ? "arrow.up.right" : direction < 0 ? "arrow.down.right" : "minus"
        let description = strings.catalog(direction > 0 ? "catalog.change.up" : direction < 0 ? "catalog.change.down" : "catalog.change.flat")
        let iconFont: Font = switch role {
        case .title2: .callout.weight(.semibold)
        case .title3, .headline: .subheadline.weight(.semibold)
        case .body, .row, .rowMedium: .caption.weight(.semibold)
        case .caption, .captionRegular: .caption2.weight(.semibold)
        }
        let label = HStack(spacing: pill ? 4.5 : 3.5) {
            Image(systemName: symbol)
                .font(iconFont)
                .foregroundStyle(palette.textTone(tone))
                .accessibilityHidden(true)
            FinancialValueText(value, strings: strings, style: style, signed: true, role: role, tone: tone)
        }

        Group {
            if pill {
                let badge = RoundedRectangle(cornerRadius: 8, style: .continuous)
                label
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 3.5)
                    .background(palette.pillBackground(tone), in: badge)
                    .overlay {
                        badge.strokeBorder(palette.pillBorder(tone), lineWidth: palette.increasedContrast ? 1 : 0.5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            } else {
                label
            }
        }
        .exactAmountHelp(value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.text(.labeledValue, description, value.display(strings, style: style, signed: true)))
    }
}
