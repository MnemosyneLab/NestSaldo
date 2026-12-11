import AppKit
import SwiftUI

struct LanguageMenu: View {
    @Binding var language: AppLanguage
    let strings: AppLocalization
    var showsSelection = false
    let accessibilityID: String

    var body: some View {
        let title = strings.text(.language)
        Menu {
            Picker(title, selection: $language) {
                ForEach(AppLanguage.allCases, id: \.self) { option in
                    Text(strings.text(option.menuKey)).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 7) {
                if let icon = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: title) {
                    Image(nsImage: icon).frame(width: 18)
                }
                if showsSelection { Text(strings.text(language.menuKey)).lineLimit(1) }
            }
            .padding(.horizontal, showsSelection ? 8 : 4)
            .frame(minHeight: 28)
            .interactiveRow(cornerRadius: 14)
            .contentShape(.capsule)
        }
        .menuIndicator(showsSelection ? .visible : .hidden)
        .menuStyle(.borderlessButton)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(strings.text(language.menuKey))
        .accessibilityIdentifier(accessibilityID)
    }
}
