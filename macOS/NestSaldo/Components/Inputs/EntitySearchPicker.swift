import AppKit
import SwiftUI

struct EntitySearchPicker: View {
    private enum Selection {
        case single(Binding<String?>)
        case multiple(Binding<Set<String>>, maximum: Int?)

        var ids: Set<String> {
            switch self {
            case .single(let value): value.wrappedValue.map { [$0] } ?? []
            case .multiple(let value, _): value.wrappedValue
            }
        }
    }

    let title: String
    let options: [EntitySearchOption]
    let strings: AppLocalization
    let accessibilityID: String
    let searchPrompt: String?
    let resultsLabel: String?
    let emptySelectionTitle: String?
    let allowsClearing: Bool
    let optionArtwork: ((EntitySearchOption) -> EntityIcon.Artwork?)?
    let optionStatus: ((EntitySearchOption) -> (label: String, symbol: String)?)?
    let presentation: Binding<Bool>?
    private let selection: Selection
    private var selectionCountKey = "catalog.inputSelectedCount"

    @Environment(\.fillsFormControlColumn) private var fillsColumn
    @Environment(\.themePalette) private var palette
    @State private var localPresentation = false
    @State private var query = ""
    @State private var highlightedID: String?
    @State private var draft = EntitySelectionDraft()
    @State private var restoreTriggerFocus = false
    @FocusState private var triggerFocused: Bool
    @FocusState private var listFocused: Bool

    init(title: String, options: [EntitySearchOption], selection: Binding<String?>, strings: AppLocalization,
         accessibilityID: String, searchPrompt: String? = nil, resultsLabel: String? = nil,
         emptySelectionTitle: String? = nil, allowsClearing: Bool = true,
         optionArtwork: ((EntitySearchOption) -> EntityIcon.Artwork?)? = nil,
         optionStatus: ((EntitySearchOption) -> (label: String, symbol: String)?)? = nil,
         presentation: Binding<Bool>? = nil) {
        self.init(title: title, options: options, selection: .single(selection), strings: strings,
                  accessibilityID: accessibilityID, searchPrompt: searchPrompt, resultsLabel: resultsLabel,
                  emptySelectionTitle: emptySelectionTitle, allowsClearing: allowsClearing, optionArtwork: optionArtwork,
                  optionStatus: optionStatus, presentation: presentation)
    }

    init(title: String, options: [EntitySearchOption], selection: Binding<Set<String>>, strings: AppLocalization,
         accessibilityID: String, searchPrompt: String? = nil, resultsLabel: String? = nil,
         emptySelectionTitle: String? = nil, allowsClearing: Bool = true, maximumSelections: Int? = nil,
         selectionCountKey: String = "catalog.inputSelectedCount",
         optionArtwork: ((EntitySearchOption) -> EntityIcon.Artwork?)? = nil,
         optionStatus: ((EntitySearchOption) -> (label: String, symbol: String)?)? = nil,
         presentation: Binding<Bool>? = nil) {
        self.init(title: title, options: options, selection: .multiple(selection, maximum: maximumSelections),
                  strings: strings, accessibilityID: accessibilityID, searchPrompt: searchPrompt, resultsLabel: resultsLabel,
                  emptySelectionTitle: emptySelectionTitle, allowsClearing: allowsClearing, optionArtwork: optionArtwork,
                  optionStatus: optionStatus, presentation: presentation)
        self.selectionCountKey = selectionCountKey
    }

    private init(title: String, options: [EntitySearchOption], selection: Selection, strings: AppLocalization,
                 accessibilityID: String, searchPrompt: String?, resultsLabel: String?, emptySelectionTitle: String?,
                 allowsClearing: Bool, optionArtwork: ((EntitySearchOption) -> EntityIcon.Artwork?)?,
                 optionStatus: ((EntitySearchOption) -> (label: String, symbol: String)?)?, presentation: Binding<Bool>?) {
        self.title = title
        self.options = options
        self.selection = selection
        self.strings = strings
        self.accessibilityID = accessibilityID
        self.searchPrompt = searchPrompt
        self.resultsLabel = resultsLabel
        self.emptySelectionTitle = emptySelectionTitle
        self.allowsClearing = allowsClearing
        self.optionArtwork = optionArtwork
        self.optionStatus = optionStatus
        self.presentation = presentation
    }

    private var presented: Binding<Bool> { presentation ?? $localPresentation }

    private var multiple: Bool {
        if case .multiple = selection { return true }
        return false
    }

    private var selected: EntitySearchOption? {
        let ids = selection.ids
        guard ids.count == 1, let id = ids.first else { return nil }
        return options.first { $0.id == id }
    }

    private var results: [EntitySearchOption] {
        let matches = EntitySearchOption.matches(query, in: options, locale: strings.locale)
        guard let maximum = draft.maximum else { return matches }
        return matches.map { option in
            guard option.disabledReason == nil, !draft.canToggle(option.id) else { return option }
            var disabled = option
            disabled.disabledReason = strings.catalog("catalog.inputSelectionLimit", strings.count(maximum))
            return disabled
        }
    }

    private var triggerValue: String {
        if multiple {
            let ids = selection.ids
            let names = options.filter { ids.contains($0.id) }.map(\.title)
            let detail = names.isEmpty ? emptySelectionTitle ?? strings.catalog("catalog.inputNone")
                : names.formatted(.list(type: .and).locale(strings.locale))
            return [selectedCount(ids.count), detail].joined(separator: ", ")
        }
        return selected.map { spokenDetail($0) } ?? strings.catalog("catalog.inputNone")
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                if let selected { badge(for: selected, size: 20) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(selected?.title ?? triggerTitle).lineLimit(fillsColumn ? 1 : nil)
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
        .focusable(interactions: .edit)
        .focused($triggerFocused)
        .onKeyPress(.space, phases: .down) { key in
            guard key.modifiers.isEmpty else { return .ignored }
            open()
            return .handled
        }
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(title)
        .accessibilityValue(triggerValue)
        .popover(isPresented: presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                EntityPickerSearchField(query: $query, prompt: searchPrompt ?? strings.catalog("catalog.inputSearchEntity"),
                                       accessibilityID: accessibilityID + "-search", move: moveHighlight,
                                       confirm: chooseHighlighted, cancel: close,
                                       isBrowsingResults: { listFocused })
                    .frame(height: 24)
                if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    resultList
                }
                if multiple || allowsClearing { actions }
            }
            .padding(12)
            .frame(width: 300, height: 318)
            .onAppear(perform: prepare)
            .onChange(of: results) { _, current in
                highlightedID = EntitySearchOption.highlight(in: current, keeping: highlightedID)
            }
            .onExitCommand(perform: close)
            .onDisappear {
                guard restoreTriggerFocus else { return }
                restoreTriggerFocus = false
                Task { @MainActor in
                    await Task.yield()
                    if !presented.wrappedValue { triggerFocused = true }
                }
            }
        }
        .onDisappear { presentation?.wrappedValue = false }
    }

    private var triggerTitle: String {
        if multiple, !selection.ids.isEmpty { return selectedCount(selection.ids.count) }
        return emptySelectionTitle ?? strings.catalog("catalog.inputChooseEntity")
    }

    private func selectedCount(_ count: Int) -> String {
        strings.catalog(selectionCountKey, strings.count(count))
    }

    private func prepare() {
        query = ""
        switch selection {
        case .single(let value):
            highlightedID = EntitySearchOption.highlight(in: options, keeping: value.wrappedValue)
        case .multiple(let value, let maximum):
            draft = EntitySelectionDraft(ids: value.wrappedValue, maximum: maximum)
            highlightedID = nil
        }
    }

    private func open() {
        prepare()
        presented.wrappedValue = true
    }

    private func close() {
        restoreTriggerFocus = true
        presented.wrappedValue = false
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if multiple {
                Text(selectedCount(draft.ids.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(accessibilityID + "-selection-count")
            }
            HStack(spacing: 8) {
                if allowsClearing {
                    Button(strings.catalog("catalog.inputClear"), action: clear)
                        .disabled((multiple ? draft.ids : selection.ids).isEmpty)
                        .accessibilityIdentifier(accessibilityID + "-clear")
                }
                Spacer(minLength: 0)
                if case .multiple(let value, _) = selection {
                    Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                        .accessibilityIdentifier(accessibilityID + "-cancel")
                    Button(strings.catalog("catalog.inputApply")) {
                        if draft.ids != value.wrappedValue { value.wrappedValue = draft.ids }
                        close()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(accessibilityID + "-apply")
                }
            }
        }
    }

    private func clear() {
        switch selection {
        case .single(let selection):
            selection.wrappedValue = nil
            close()
        case .multiple:
            draft.clear()
        }
    }

    private var resultList: some View {
        ScrollViewReader { scroll in
            VerticalScrollView(trailingPadding: 3) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(results) { option in
                        resultButton(option).id(option.id)
                    }
                }
                .padding([.top, .leading, .bottom], 3)
            }
            .focusable(interactions: .edit)
            .focused($listFocused)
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
        .background(palette.panelSurface, in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(palette.panelBorder, lineWidth: palette.increasedContrast ? 1 : 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func resultButton(_ option: EntitySearchOption) -> some View {
        let isSelected = (multiple ? draft.ids : selection.ids).contains(option.id)
        return Button { choose(option) } label: {
            resultLabel(option, highlighted: option.id == highlightedID, selected: isSelected)
        }
        .buttonStyle(.plain)
        .disabled(option.disabledReason != nil)
        .accessibilityLabel(option.title)
        .accessibilityValue(spokenDetail(option, includeTitle: false))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID + "-row-" + option.id)
    }

    private func spokenDetail(_ option: EntitySearchOption, includeTitle: Bool = true) -> String {
        [includeTitle ? option.title : "", option.detail, optionStatus?(option)?.label ?? "", option.disabledReason ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    @ViewBuilder private func badge(for option: EntitySearchOption, size: CGFloat) -> some View {
        if let code = option.currencyCode {
            CurrencyBadge(code: code, size: size)
        } else if let artwork = optionArtwork?(option) {
            EntityIcon(artwork: artwork, size: size)
        }
    }

    private func resultLabel(_ option: EntitySearchOption, highlighted: Bool, selected: Bool) -> some View {
        HStack {
            if multiple {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(selected ? palette.accent : .secondary)
                    .accessibilityHidden(true)
            }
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
            if selected && !multiple {
                Image(systemName: "checkmark").foregroundStyle(palette.accent).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .interactiveRow(cornerRadius: 4, enabled: option.disabledReason == nil)
        .themedSelection(highlighted, cornerRadius: 4)
        .contentShape(Rectangle())
    }

    private func moveHighlight(forward: Bool) {
        let choices = results
        let next = EntitySearchOption.movingHighlight(in: choices, from: highlightedID, forward: forward)
        guard next != highlightedID else { return }
        highlightedID = next
        if let option = choices.first(where: { $0.id == next }) {
            AccessibilityNotification.Announcement(spokenDetail(option)).post()
        }
    }

    private func chooseHighlighted() {
        guard let highlighted = results.first(where: { $0.id == highlightedID }) else { return }
        choose(highlighted)
    }

    private func choose(_ option: EntitySearchOption) {
        guard option.disabledReason == nil else { return }
        switch selection {
        case .single(let value):
            value.wrappedValue = option.id
            close()
        case .multiple:
            highlightedID = option.id
            draft.toggle(option.id)
            AccessibilityNotification.Announcement(selectedCount(draft.ids.count)).post()
        }
    }
}

// MARK: - Canonical Entity Picker Factories

extension EntitySearchPicker {
    static func currency(
        title: String,
        codes: [String],
        selection: Binding<String?>,
        strings: AppLocalization,
        accessibilityID: String,
        searchPrompt: String? = nil,
        emptySelectionTitle: String? = nil,
        allowsClearing: Bool = true
    ) -> EntitySearchPicker {
        EntitySearchPicker(
            title: title,
            options: codes.map { .currency($0, locale: strings.locale) },
            selection: selection,
            strings: strings,
            accessibilityID: accessibilityID,
            searchPrompt: searchPrompt,
            emptySelectionTitle: emptySelectionTitle,
            allowsClearing: allowsClearing
        )
    }

    static func currency(
        title: String,
        codes: [String],
        selection: Binding<String>,
        fallback: String? = nil,
        strings: AppLocalization,
        accessibilityID: String,
        allowsClearing: Bool = false
    ) -> EntitySearchPicker {
        currency(
            title: title,
            codes: codes,
            selection: Binding<String?>(
                get: { selection.wrappedValue },
                set: { code in
                    if let code {
                        selection.wrappedValue = code
                    } else if let fallback {
                        selection.wrappedValue = fallback
                    }
                }
            ),
            strings: strings,
            accessibilityID: accessibilityID,
            allowsClearing: allowsClearing
        )
    }

    static func account(
        title: String,
        accounts: [LedgerAccountRecord],
        selection: Binding<String?>,
        strings: AppLocalization,
        accessibilityID: String,
        emptySelectionTitle: String? = nil,
        allowsClearing: Bool = true,
        includeCurrency: Bool = false
    ) -> EntitySearchPicker {
        let byID = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return EntitySearchPicker(
            title: title,
            options: accounts.map { $0.searchOption(strings: strings, includeCurrency: includeCurrency) },
            selection: selection,
            strings: strings,
            accessibilityID: accessibilityID,
            emptySelectionTitle: emptySelectionTitle,
            allowsClearing: allowsClearing,
            optionArtwork: { byID[$0.id].map(DirectoryIcons.accountArtwork) }
        )
    }

    static func instrument(
        title: String,
        instruments: [LedgerFormContext.Instrument],
        selection: Binding<String?>,
        strings: AppLocalization,
        accessibilityID: String,
        fallback: String? = nil,
        includeCurrency: Bool = false,
        emptySelectionTitle: String? = nil,
        allowsClearing: Bool = true
    ) -> EntitySearchPicker {
        let byID = Dictionary(instruments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return EntitySearchPicker(
            title: title,
            options: LedgerFormContext.Instrument.searchOptions(
                instruments,
                fallback: fallback ?? strings.text(.unavailable),
                includeCurrency: includeCurrency
            ),
            selection: selection,
            strings: strings,
            accessibilityID: accessibilityID,
            emptySelectionTitle: emptySelectionTitle,
            allowsClearing: allowsClearing,
            optionArtwork: { byID[$0.id].map(DirectoryIcons.instrumentArtwork) }
        )
    }

    static func instruments(
        title: String,
        instruments: [LedgerFormContext.Instrument],
        allInstruments: [LedgerFormContext.Instrument]? = nil,
        unavailableIDs: [String] = [],
        unavailableTitle: String? = nil,
        selection: Binding<Set<String>>,
        strings: AppLocalization,
        accessibilityID: String,
        fallback: String? = nil,
        includeCurrency: Bool = false,
        emptySelectionTitle: String? = nil,
        allowsClearing: Bool = true
    ) -> EntitySearchPicker {
        let lookup = allInstruments ?? instruments
        let byID = Dictionary(lookup.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let availableOptions = LedgerFormContext.Instrument.searchOptions(
            instruments,
            fallback: fallback ?? strings.text(.unavailable),
            includeCurrency: includeCurrency
        )
        let missingOptions = unavailableIDs.map { id in
            let item = byID[id]
            return EntitySearchOption(
                id: id,
                title: unavailableTitle ?? strings.text(.unavailable),
                detail: item?.displayName ?? "",
                searchTerms: item?.searchTerms ?? []
            )
        }
        return EntitySearchPicker(
            title: title,
            options: availableOptions + missingOptions,
            selection: selection,
            strings: strings,
            accessibilityID: accessibilityID,
            emptySelectionTitle: emptySelectionTitle,
            allowsClearing: allowsClearing,
            optionArtwork: { byID[$0.id].map(DirectoryIcons.instrumentArtwork) }
        )
    }

    static func directory(
        title: String,
        kind: DirectoryKind,
        entries: [DirectoryEntry],
        selection: Binding<String?>,
        strings: AppLocalization,
        accessibilityID: String,
        searchPrompt: String? = nil,
        emptySelectionTitle: String? = nil,
        allowsClearing: Bool = true,
        entryTitle: ((DirectoryEntry) -> String)? = nil,
        entryDetail: ((DirectoryEntry) -> String)? = nil
    ) -> EntitySearchPicker {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let options = entries.map { entry in
            EntitySearchOption(
                id: entry.id,
                title: entryTitle?(entry) ?? entry.name,
                detail: entryDetail?(entry) ?? (entry.archived ? strings.directory("archived") : "")
            )
        }
        return EntitySearchPicker(
            title: title,
            options: options,
            selection: selection,
            strings: strings,
            accessibilityID: accessibilityID,
            searchPrompt: searchPrompt,
            emptySelectionTitle: emptySelectionTitle,
            allowsClearing: allowsClearing,
            optionArtwork: { byID[$0.id].map { DirectoryIcons.directoryArtwork($0, kind: kind) } }
        )
    }

    static func directory(
        title: String,
        kind: DirectoryKind,
        entries: [DirectoryEntry],
        selection: Binding<Set<String>>,
        strings: AppLocalization,
        accessibilityID: String,
        searchPrompt: String? = nil,
        emptySelectionTitle: String? = nil,
        allowsClearing: Bool = true,
        selectionCountKey: String = "catalog.inputSelectedCount",
        entryTitle: ((DirectoryEntry) -> String)? = nil,
        entryDetail: ((DirectoryEntry) -> String)? = nil
    ) -> EntitySearchPicker {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let options = entries.map { entry in
            EntitySearchOption(
                id: entry.id,
                title: entryTitle?(entry) ?? entry.name,
                detail: entryDetail?(entry) ?? (entry.archived ? strings.directory("archived") : "")
            )
        }
        return EntitySearchPicker(
            title: title,
            options: options,
            selection: selection,
            strings: strings,
            accessibilityID: accessibilityID,
            searchPrompt: searchPrompt,
            emptySelectionTitle: emptySelectionTitle,
            allowsClearing: allowsClearing,
            selectionCountKey: selectionCountKey,
            optionArtwork: { byID[$0.id].map { DirectoryIcons.directoryArtwork($0, kind: kind) } }
        )
    }

    enum AnalysisEntityKind {
        case account, instrument, member
    }

    static func analysisEntity(
        title: String,
        kind: AnalysisEntityKind,
        options: [AssetChangesContext.Option],
        selection: Binding<String?>,
        strings: AppLocalization,
        accessibilityID: String,
        emptySelectionTitle: String? = nil,
        allowsClearing: Bool = true
    ) -> EntitySearchPicker {
        let byID = Dictionary(options.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let items: [EntitySearchOption]
        switch kind {
        case .instrument:
            items = AssetChangesContext.Option.instrumentSearchOptions(options, fallback: strings.asset("unknownInstrument"),
                                                                      archivedLabel: strings.asset("archived"))
        case .account, .member:
            items = options.map { option in
                let flags = option.archived == true ? strings.asset("archived") : nil
                let details = [option.institutionName, option.currency, flags].compactMap { $0 }.filter { !$0.isEmpty }
                return EntitySearchOption(id: option.id, title: option.name, detail: details.joined(separator: " · "))
            }
        }
        return EntitySearchPicker(
            title: title,
            options: items,
            selection: selection,
            strings: strings,
            accessibilityID: accessibilityID,
            emptySelectionTitle: emptySelectionTitle,
            allowsClearing: allowsClearing,
            optionArtwork: { item in
                guard let option = byID[item.id] else { return nil }
                switch kind {
                case .account: return DirectoryIcons.analysisAccountArtwork(option)
                case .instrument: return DirectoryIcons.analysisInstrumentArtwork(option)
                case .member: return DirectoryIcons.analysisMemberArtwork(option)
                }
            }
        )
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
    let isBrowsingResults: () -> Bool

    final class Field: NSSearchField {
        var handleKey: ((NSEvent) -> Bool)?
        private var keyMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let consume = MainActor.assumeIsolated {
                    guard let self, let window = self.window, window.isVisible,
                          (event.window ?? NSApp.keyWindow) === window else { return false }
                    return self.handleKey?(event) == true
                }
                return consume ? nil : event
            }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                window.makeFirstResponder(self)
            }
        }

        func stopMonitoring() {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: EntityPickerSearchField
        init(_ owner: EntityPickerSearchField) { self.owner = owner }

        // The enclosing form may also have Apply or Cancel keyboard shortcuts.
        func handleKey(_ event: NSEvent, in field: NSSearchField) -> Bool {
            guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
            let editor = field.currentEditor() as? NSTextView
            guard editor?.hasMarkedText() != true else { return false }
            if event.keyCode == 53 { // Escape
                owner.cancel()
                return true
            }
            let browsing = owner.isBrowsingResults()
            let editing = editor != nil && editor === field.window?.firstResponder
            switch event.keyCode {
            case 36, 76: // Return, keypad Enter
                guard editing || browsing else { return false }
                if !event.isARepeat { owner.confirm() }
                return true
            case 49 where browsing: // Space
                if !event.isARepeat { owner.confirm() }
                return true
            default:
                return false
            }
        }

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
        field.handleKey = { [weak field, weak coordinator = context.coordinator] event in
            guard let field, let coordinator else { return false }
            return coordinator.handleKey(event, in: field)
        }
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

    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        field.stopMonitoring()
    }
}
