import SwiftUI

struct ComponentPreviewScreen: View {
    let strings: AppLocalization

    private enum Period { case monthly, yearly }

    @State private var showingAlert = false
    @State private var name = ""
    @State private var notes = ""
    @State private var currency = "CNY"
    @State private var period = Period.monthly
    @State private var date = Date.now
    @State private var includeClosed = false

    var body: some View {
        Form {
            Section(strings.text(.previewButtons)) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { buttons }
                    VStack(alignment: .leading, spacing: 8) { buttons }
                }
            }
            Section(strings.text(.previewTextInput)) {
                TextField(strings.text(.previewAccountName), text: $name,
                          prompt: Text(strings.text(.previewAccountPrompt)))
                    .accessibilityIdentifier("preview-name")

                TextField(strings.text(.previewNotes), text: $notes,
                          prompt: Text(strings.text(.previewNotesPrompt)), axis: .vertical)
                    .lineLimit(2...4)
                    .accessibilityIdentifier("preview-notes")
            }
            Section(strings.text(.previewChoices)) {
                Picker(strings.text(.previewCurrency), selection: $currency) {
                    ForEach(["CNY", "USD", "HKD"], id: \.self) { code in
                        Text(code).tag(code)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("preview-currency")

                Picker(strings.text(.previewPeriod), selection: $period) {
                    Text(strings.text(.previewMonthly)).tag(Period.monthly)
                    Text(strings.text(.previewYearly)).tag(Period.yearly)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("preview-period")

                DatePicker(strings.text(.previewDate), selection: $date, displayedComponents: .date)
                    .accessibilityIdentifier("preview-date")

                Toggle(strings.text(.previewIncludeClosed), isOn: $includeClosed)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("preview-include-closed")
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert(strings.text(.previewAlertTitle), isPresented: $showingAlert) {
            Button(strings.text(.previewDismiss), role: .cancel) {}
                .accessibilityIdentifier("preview-dismiss-alert")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button(strings.text(.previewShowAlert)) { showingAlert = true }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("preview-show-alert")

        Button(strings.text(.previewReset), action: reset)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("preview-reset")

        Button(strings.text(.previewGlassButton)) { showingAlert = true }
            .buttonStyle(.glass)
            .accessibilityIdentifier("preview-glass")

        Button(strings.text(.previewDisabled)) {}
            .buttonStyle(.bordered)
            .disabled(true)
            .accessibilityIdentifier("preview-disabled")
    }

    private func reset() {
        name = ""
        notes = ""
        currency = "CNY"
        period = .monthly
        date = .now
        includeClosed = false
    }
}
