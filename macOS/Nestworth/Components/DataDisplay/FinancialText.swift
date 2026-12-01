import Foundation
import SwiftUI

enum MoneyText {
    private static let prefixes = [
        "AUD": "A$", "CHF": "CHF ", "CNY": "CN¥", "EUR": "€", "GBP": "£",
        "HKD": "HK$", "JPY": "JP¥", "KRW": "₩", "SGD": "S$", "TWD": "NT$", "USD": "US$",
    ]

    private static func parts(_ amount: String) -> (negative: Bool, digits: [Substring])? {
        let negative = amount.hasPrefix("-")
        let parts = (negative ? amount.dropFirst() : amount[...]).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return (negative, parts)
    }

    static func direction(of amount: String) -> Int {
        guard let (negative, parts) = parts(amount), parts.contains(where: { $0.utf8.contains { $0 != 48 } }) else { return 0 }
        return negative ? -1 : 1
    }

    static func percentage(_ exact: String, strings: AppLocalization) -> String {
        guard let (_, digits) = parts(exact) else { return strings.text(.notAvailableMark) }
        let sign = direction(of: exact) < 0 ? "−" : ""
        return sign + digits.joined(separator: strings.decimalSeparator) + "%"
    }

    static func roundedPercentage(_ exact: String, strings: AppLocalization) -> String {
        guard let (negative, parts) = parts(exact) else { return strings.text(.notAvailableMark) }
        let rounded = roundedNumber(parts, scale: 2, strings: strings)
        let sign = rounded.zero ? "" : negative ? "−" : "+"
        return sign + rounded.text + "%"
    }

    static func format(_ amount: String, currency: String, strings: AppLocalization = AppLocalization(.english)) -> String {
        guard let (negative, parts) = parts(amount) else { return strings.text(.notAvailableMark) }
        let scale = currency == "JPY" || currency == "KRW" ? 0 : 2
        let prefix = prefixes[currency] ?? "\(currency) "
        let rounded = roundedNumber(parts, scale: scale, strings: strings)
        if rounded.zero && direction(of: amount) != 0 {
            let minorUnit = scale == 0 ? "1" : "0" + strings.decimalSeparator + "01"
            return strings.text(.tinyAmount, prefix, negative ? "−" : "+", minorUnit)
        }
        return (negative && !rounded.zero ? "−" : "") + prefix + rounded.text
    }

    private static func roundedNumber(_ parts: [Substring], scale: Int, strings: AppLocalization) -> (text: String, zero: Bool) {
        let fraction = parts.count == 2 ? Array(parts[1].utf8) : []
        var digits = [UInt8(48)] + parts[0].utf8 + fraction.prefix(scale)
        digits += Array(repeating: 48, count: max(0, scale - fraction.count))

        // Money and displayed ratios both use ties-to-even on canonical decimal digits.
        if fraction.count > scale {
            let next = fraction[scale]
            let tail = fraction.dropFirst(scale + 1)
            if next > 53 || (next == 53 && (tail.contains { $0 != 48 } || digits[digits.count - 1] % 2 != 0)) {
                for index in digits.indices.reversed() {
                    if digits[index] != 57 {
                        digits[index] += 1
                        break
                    }
                    digits[index] = 48
                }
            }
        }

        let integer = digits.dropLast(scale).drop(while: { $0 == 48 })
        let grouped = integer.enumerated().reduce(into: "") { result, item in
            if item.offset > 0 && (integer.count - item.offset) % 3 == 0 { result += strings.groupingSeparator }
            result.append(Character(UnicodeScalar(item.element)))
        }
        var displayedFraction = Array(digits.suffix(scale))
        while displayedFraction.last == 48 { displayedFraction.removeLast() }
        let decimal = displayedFraction.isEmpty ? "" : strings.decimalSeparator + String(decoding: displayedFraction, as: UTF8.self)
        return ((grouped.isEmpty ? "0" : grouped) + decimal, digits.allSatisfy { $0 == 48 })
    }

}


struct ChangeText: View {
    let value: Money
    let strings: AppLocalization
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let direction = MoneyText.direction(of: value.amount)
        let tone: ProductTone = direction > 0 ? .success : direction < 0 ? .loss : .neutral
        let symbol = direction > 0 ? "arrow.up.right" : direction < 0 ? "arrow.down.right" : "minus"
        let description = strings.catalog(direction > 0 ? "catalog.change.up" : direction < 0 ? "catalog.change.down" : "catalog.change.flat")
        Label {
            Text(value.display(strings)).monospacedDigit()
        } icon: {
            Image(systemName: symbol)
        }
        .foregroundStyle(tone.color(in: colorScheme))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.text(.labeledValue, description, value.display(strings)))
    }
}
