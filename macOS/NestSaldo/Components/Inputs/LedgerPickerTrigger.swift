import AppKit
import SwiftUI

struct LedgerPickerTrigger: View {
    enum Appearance { case automatic, form, glass }

    enum Presentation {
        case action(() -> Void)
        case popover((LedgerPickerPopoverSession) -> AnyView)
    }

    @Environment(\.isPageAction) private var isPageAction
    @Environment(\.compactPageActions) private var compactPageActions
    @Environment(\.fillsFormControlColumn) private var fillsFormControlColumn

    let title: String
    let label: String
    let value: String
    let accessibilityID: String
    var symbol = "calendar"
    var help: String? = nil
    var appearance: Appearance = .automatic
    let presentation: Presentation

    var body: some View {
        if appearance == .glass || (appearance == .automatic && isPageAction) {
            let inset = compactPageActions ? PageActionGlassMetrics.compactHorizontalInset : PageActionGlassMetrics.horizontalInset
            // Give the native button the whole capsule, including the glass inset.
            nativeButton(inset: inset, iconOnly: compactPageActions)
                .fixedSize(horizontal: true, vertical: false)
                .pageActionGlass(horizontalInset: 0)
        } else if case let .action(action) = presentation {
            Button(action: action) {
                HStack {
                    Label(title, systemImage: symbol)
                    if appearance == .form && fillsFormControlColumn { Spacer(minLength: 0) }
                }
            }
                .accessibilityLabel(label)
                .accessibilityValue(value)
                .accessibilityIdentifier(accessibilityID)
        } else if appearance == .form && fillsFormControlColumn {
            nativeButton(inset: nil, iconOnly: false, fillsColumn: true)
        } else {
            nativeButton(inset: nil, iconOnly: false)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func nativeButton(inset: CGFloat?, iconOnly: Bool, fillsColumn: Bool = false) -> some View {
        NativeLedgerPickerButton(title: title, label: label, value: value, accessibilityID: accessibilityID,
                                 symbol: symbol, iconOnly: iconOnly, help: help, glassHorizontalInset: inset,
                                 fillsColumn: fillsColumn, presentation: presentation)
    }
}
