import AppKit
import SwiftUI

struct EntitySearchPicker: View {
    let title: String
    let options: [EntitySearchOption]
    @Binding var selection: String?
    let strings: AppLocalization
    let accessibilityID: String
    var searchPrompt: String? = nil
    var resultsLabel: String? = nil
    var emptySelectionTitle: String? = nil
    var allowsClearing = true
    var optionArtwork: ((EntitySearchOption) -> EntityIcon.Artwork?)? = nil
    var optionStatus: ((EntitySearchOption) -> (label: String, symbol: String)?)? = nil
    var presentation: Binding<Bool>? = nil

    @Environment(\.fillsFormControlColumn) private var fillsColumn
    @State private var localPresentation = false
    @State private var query = ""
    @State private var highlightedID: String?

    private var presented: Binding<Bool> { presentation ?? $localPresentation }
    private var selected: EntitySearchOption? { options.first { $0.id == selection } }
    private var results: [EntitySearchOption] { EntitySearchOption.matches(query, in: options, locale: strings.locale) }
    private var highlighted: EntitySearchOption? {
        results.first { $0.id == highlightedID && $0.disabledReason == nil }
    }

    var body: some View {
        Button {
            query = ""
            highlightedID = selection
            presented.wrappedValue = true
        } label: {
            HStack(spacing: 8) {
                if let selected { badge(for: selected, size: 20) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(selected?.title ?? emptySelectionTitle ?? strings.catalog("catalog.inputChooseEntity"))
                        .lineLimit(fillsColumn ? 1 : nil)
                    if let selected, !selected.detail.isEmpty {
                        Text(selected.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(fillsColumn ? 1 : nil)
                    }
                    if let selected, let status = optionStatus?(selected) {
                        Label(status.label, systemImage: status.symbol).font(.caption)
                    }
                }
                if fillsColumn { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(title)
        .accessibilityValue(selected.map { option in
            [option.title, option.detail, optionStatus?(option)?.label ?? ""]
                .filter { !$0.isEmpty }.joined(separator: ", ")
        } ?? strings.catalog("catalog.inputNone"))
        .popover(isPresented: presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                EntityPickerSearchField(query: $query, prompt: searchPrompt ?? strings.catalog("catalog.inputSearchEntity"),
                                       accessibilityID: accessibilityID + "-search", move: moveHighlight,
                                       confirm: { _ = chooseHighlighted() }, cancel: { presented.wrappedValue = false })
                    .frame(height: 24)
                if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    resultList
                }
                HStack {
                    if allowsClearing {
                        Button(strings.catalog("catalog.inputClear")) {
                            selection = nil
                            presented.wrappedValue = false
                        }
                        .disabled(selection == nil)
                        .accessibilityIdentifier(accessibilityID + "-clear")
                    }
                    Spacer()
                    Button(strings.catalog("catalog.inputChoose")) { _ = chooseHighlighted() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(highlighted == nil)
                        .accessibilityIdentifier(accessibilityID + "-choose")
                }
            }
            .padding(12)
            .frame(width: 300, height: 318)
            .onChange(of: query) { _, _ in
                highlightedID = EntitySearchOption.highlight(in: results, keeping: highlightedID)
            }
            .onExitCommand { presented.wrappedValue = false }
        }
        .onDisappear { presentation?.wrappedValue = false }
    }

    private var resultList: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(results) { option in
                        resultButton(option).id(option.id)
                    }
                }
                .padding(3)
            }
            .focusable()
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                moveHighlight(forward: key.key == .downArrow)
                return .handled
            }
            .onChange(of: highlightedID, initial: true) { _, id in
                if let id { scroll.scrollTo(id) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(resultsLabel ?? title)
            .accessibilityIdentifier(accessibilityID + "-list")
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
    }

    private func resultButton(_ option: EntitySearchOption) -> some View {
        let isHighlighted = option.id == highlightedID
        let spokenDetail = [option.detail, optionStatus?(option)?.label ?? "", option.disabledReason ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
        return Button { highlightedID = option.id } label: {
            resultLabel(option, highlighted: isHighlighted)
        }
        .buttonStyle(.plain)
        .disabled(option.disabledReason != nil)
        .accessibilityLabel(option.title)
        .accessibilityValue(spokenDetail)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID + "-row-" + option.id)
    }

    @ViewBuilder private func badge(for option: EntitySearchOption, size: CGFloat) -> some View {
        if let code = option.currencyCode {
            CurrencyBadge(code: code, size: size)
        } else if let artwork = optionArtwork?(option) {
            EntityIcon(artwork: artwork, size: size)
        }
    }

    private func resultLabel(_ option: EntitySearchOption, highlighted: Bool) -> some View {
        HStack {
            badge(for: option, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(option.title)
                if !option.detail.isEmpty {
                    Text(option.detail).font(.caption).foregroundStyle(.secondary)
                }
                if let status = optionStatus?(option) {
                    Label(status.label, systemImage: status.symbol).font(.caption)
                }
                if let reason = option.disabledReason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if highlighted {
                Image(systemName: "checkmark").accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedSelection(highlighted, cornerRadius: 4)
        .contentShape(Rectangle())
    }

    private func moveHighlight(forward: Bool) {
        highlightedID = EntitySearchOption.movingHighlight(in: results, from: highlightedID, forward: forward)
    }

    private func chooseHighlighted() -> Bool {
        guard let highlighted else { return false }
        selection = highlighted.id
        presented.wrappedValue = false
        return true
    }
}

// AppKit delivers field-editor navigation to the delegate before treating Up/Down as text movement.
private struct EntityPickerSearchField: NSViewRepresentable {
    @Binding var query: String
    let prompt: String
    let accessibilityID: String
    let move: (Bool) -> Void
    let confirm: () -> Void
    let cancel: () -> Void

    final class Field: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: EntityPickerSearchField
        init(_ owner: EntityPickerSearchField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            owner.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): owner.move(true)
            case #selector(NSResponder.moveUp(_:)): owner.move(false)
            case #selector(NSResponder.insertNewline(_:)): owner.confirm()
            case #selector(NSResponder.cancelOperation(_:)): owner.cancel()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field(frame: .zero)
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setAccessibilityIdentifier(accessibilityID)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.owner = self
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        if field.stringValue != query, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = query
        }
    }
}
