import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var fillsFormControlColumn = false
}

// A native popup accepts the width proposed by the form instead of sizing
// its bezel to the selected title.
struct FormMenuPicker<Value: Hashable>: NSViewRepresentable {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    var accessibilityID: String? = nil
    var optionImage: ((Value, ColorScheme) -> NSImage?)? = nil
    let optionTitle: (Value) -> String

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.bezelStyle = .rounded
        button.alignment = .left
        button.lineBreakMode = .byTruncatingTail
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectionChanged(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.owner = self
        let titles = options.map(optionTitle)
        let rebuildItems = button.itemTitles != titles
        if rebuildItems {
            button.removeAllItems()
            // NSMenu items may share a localized title. The selection is indexed
            // by the underlying option, so retain each item.
            for title in titles {
                button.menu?.addItem(withTitle: title, action: nil, keyEquivalent: "")
            }
        }
        let appearance = context.environment.colorScheme
        if let optionImage, rebuildItems || context.coordinator.imageOptions != options || context.coordinator.imageAppearance != appearance {
            for (option, item) in zip(options, button.itemArray) {
                item.image = optionImage(option, appearance)
            }
            context.coordinator.imageOptions = options
            context.coordinator.imageAppearance = appearance
        }
        button.selectItem(at: options.firstIndex(of: selection) ?? -1)
        button.isEnabled = context.environment.isEnabled
        button.setAccessibilityLabel(title)
        button.setAccessibilityIdentifier(accessibilityID)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: NSPopUpButton, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: button.intrinsicContentSize.height)
    }

    @MainActor
    final class Coordinator: NSObject {
        var owner: FormMenuPicker
        var imageOptions: [Value]?
        var imageAppearance: ColorScheme?

        init(owner: FormMenuPicker) { self.owner = owner }

        @objc func selectionChanged(_ button: NSPopUpButton) {
            let index = button.indexOfSelectedItem
            guard owner.options.indices.contains(index) else { return }
            owner.selection = owner.options[index]
        }
    }
}

struct FormPickerRow<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    var accessibilityID: String? = nil
    var optionImage: ((Value, ColorScheme) -> NSImage?)? = nil
    let optionTitle: (Value) -> String

    var body: some View {
        LabeledContent(title) {
            FormMenuPicker(title: title, selection: $selection, options: options,
                           accessibilityID: accessibilityID, optionImage: optionImage, optionTitle: optionTitle)
        }
    }
}

/// Keeps a group of editing rows aligned to the same label column.
struct ResponsiveFormRows<Content: View>: View {
    var labelWidth: CGFloat = 132
    var minimumSideBySideWidth: CGFloat = 395
    var fillsControls = true
    @ViewBuilder var content: () -> Content
    @State private var stacked = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let threshold = minimumSideBySideWidth
        let stackedBinding = $stacked
        return content()
            .labeledContentStyle(FormRowStyle(labelWidth: labelWidth, stacked: stacked || textSize.isAccessibilitySize))
            .environment(\.fillsFormControlColumn, fillsControls)
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.size.width < threshold } action: { stackedBinding.wrappedValue = $0 }
    }

    private struct FormRowStyle: LabeledContentStyle {
        let labelWidth: CGFloat
        let stacked: Bool

        func makeBody(configuration: Configuration) -> some View {
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            layout {
                configuration.label
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: stacked ? nil : labelWidth, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 6) { configuration.content }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
