import SwiftUI

struct ClosedLedgerPeriodControl: View {
    let context: AssetChangesContext
    let range: WealthHistoryRange
    let presets: [AssetChangesContext.Preset]
    let strings: AppLocalization
    let accessibilityID: String
    var title: String? = nil
    @Binding var selectedShortcut: String?
    let presetTitle: (AssetChangesContext.Preset) -> String
    let apply: (WealthHistoryRange?) -> Void

    var body: some View {
        if let dates = context.calendar, let first = dates.day(context.originDate),
           let last = dates.day(context.lastClosedDate), first <= last {
            let period = Binding<LedgerDayRange?> {
                context.localRange(range)
            } set: { value in
                apply(value.map { .init(from: dates.label($0.start), to: dates.label($0.end)) })
            }
            let shortcuts: [LedgerDateRangePicker.Shortcut] = presets.compactMap { preset in
                guard let period = context.localRange(preset.range) else { return nil }
                return .init(id: preset.key, title: presetTitle(preset), range: period, width: preset.width)
            }
            LedgerDateRangePicker(title: title ?? strings.asset("period"), selection: period, dates: dates, referenceDay: last,
                                  strings: strings, accessibilityID: accessibilityID, allowedDays: first...last,
                                  maximumDays: context.maxDays, shortcuts: shortcuts, includesCalendarShortcuts: true,
                                  selectedShortcut: $selectedShortcut)
        }
    }
}
