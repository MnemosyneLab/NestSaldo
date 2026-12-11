import SwiftUI

struct ReviewRuleEditor: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let rule: ReviewRule?
    let changed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var issueFocused: Bool
    @State private var catalog: LedgerFormContext?
    @State private var specification: ReviewRuleSpec?
    @State private var name: String
    @State private var severity: String
    @State private var enabled: Bool
    @State private var instrument: String?
    @State private var trial: ReviewRuleTrial?
    @State private var trialDay: String?
    @State private var issue: String?
    @State private var busy = false
    @State private var saveRequest: ReviewClient.RuleSave?
    @State private var baseRule: ReviewRule?
    @State private var merge: ReviewClient.RuleMerge?
    @State private var conflicts: [String] = []
    @State private var useDraft: [String: Bool] = [:]
    @State private var archived = false
    @State private var ruleID: String
    @State private var version = 0

    init(paths: LedgerPaths, strings: AppLocalization, rule: ReviewRule?, changed: @escaping () -> Void) {
        self.paths = paths
        self.strings = strings
        self.rule = rule
        self.changed = changed
        _baseRule = State(initialValue: rule)
        _specification = State(initialValue: rule?.spec)
        _name = State(initialValue: rule?.name ?? "")
        _severity = State(initialValue: rule?.severity ?? "p2")
        _enabled = State(initialValue: rule?.enabled ?? true)
        _ruleID = State(initialValue: rule?.id ?? UUID().uuidString.lowercased())
    }

    var body: some View {
        EditorSheet(title: strings.review(rule == nil ? "newRule" : "editRule"),
                    issueField: issue != nil ? "issue" : nil, busy: busy, dismissLocked: busy,
                    preferredWidth: 585, scrollHeight: 520, maxWidth: 620) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 12) {
                    if let catalog, let spec = Binding($specification) {
                        if let merge {
                            ForEach(conflicts, id: \.self) { field in
                                FormPickerRow(title: strings.review(field), selection: Binding<Bool?>(
                                    get: { useDraft[field] }, set: { choice in
                                        useDraft[field] = choice
                                        show(merge.applying(useDraft).save)
                                    }), options: [nil, true, false]) {
                                    switch $0 {
                                    case true: versionTitle(field, merge: merge, draft: true)
                                    case false: versionTitle(field, merge: merge, draft: false)
                                    default: strings.review("chooseVersion")
                                    }
                                }
                            }
                        }
                        fields(spec, catalog: catalog)
                            .disabled(merge != nil || archived)
                        if merge == nil && !archived { trialPanel(spec, catalog: catalog) }
                    } else if issue == nil {
                        ProgressView(strings.text(.ledgerLoading)).controlSize(.small)
                            .frame(maxWidth: .infinity, minHeight: 150)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 4)
            }
        } banner: {
            if let issue {
                FormIssueBanner(message: issue, id: "review-rule-error", focus: $issueFocused)
            }
        } footer: {
            HStack {
                Button(strings.catalog("catalog.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("review-rule-cancel")
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if catalog == nil || specification == nil {
                    Button(strings.text(.retry)) { version += 1 }
                } else if merge != nil {
                    Button(strings.review("continueEditing")) { merge = nil }
                        .disabled(useDraft.count != conflicts.count)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(strings.review("saveRule")) { save() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(archived || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("review-save-rule")
                }
            }
            .disabled(busy)
        }
        .task(id: version) { await load() }
        .onChange(of: specification) { trial = nil; saveRequest = nil }
        .onChange(of: [name, severity, String(enabled)]) { saveRequest = nil }
        .onChange(of: instrument) { trial = nil }
    }

    private func fields(_ spec: Binding<ReviewRuleSpec>, catalog: LedgerFormContext) -> some View {
        let mode = spec.wrappedValue.target.kind
        return VStack(alignment: .leading, spacing: 12) {
            formSection("rule.group.basics") {
                LabeledContent(strings.review("name")) {
                    TextField(strings.review("name"), text: $name).labelsHidden().accessibilityIdentifier("review-rule-name")
                }
                LabeledContent(strings.review("enabled")) {
                    Toggle(strings.review("enabled"), isOn: $enabled).labelsHidden()
                }
                FormPickerRow(title: strings.review("severity"), selection: $severity, options: ["p0", "p1", "p2"]) {
                    strings.review("priority." + $0)
                }
            }
            formSection("rule.group.scope") {
                FormPickerRow(title: strings.review("target"), selection: Binding(
                    get: { spec.wrappedValue.target.kind },
                    set: { spec.wrappedValue.target = .init(kind: $0, instrumentIds: $0 == "instruments" ? [] : nil) }
                ), options: ["all_current", "instruments"], accessibilityID: "review-rule-target") {
                    strings.review($0 == "all_current" ? "allCurrent" : "selectedInstruments")
                }
                if mode == "instruments" {
                    reviewInstrumentPicker(selection: spec.target.instrumentIds, items: catalog.instruments ?? [],
                                           strings: strings, id: "review-rule-target-instruments")
                }
                Text(strings.review("positiveHoldings")).font(.caption).foregroundStyle(.secondary)
                let timezones = Set(TimeZone.knownTimeZoneIdentifiers + [spec.wrappedValue.schedule.timezone]).sorted()
                LabeledContent(strings.review("timezone")) {
                    EntitySearchPicker(title: strings.review("timezone"),
                                       options: timezones.map { EntitySearchOption(id: $0, title: $0, detail: "") },
                                       selection: Binding(get: { spec.wrappedValue.schedule.timezone },
                                                          set: { if let id = $0 { spec.wrappedValue.schedule.timezone = id } }),
                                       strings: strings, accessibilityID: "review-rule-timezone", allowsClearing: false)
                }
            }
            formSection("rule.group.condition") {
                FormPickerRow(title: strings.review("trigger"), selection: Binding(
                    get: { spec.wrappedValue.triggerPolicy.kind },
                    set: { mode in
                        spec.wrappedValue.triggerPolicy = switch mode {
                        case "consecutive": .init(kind: mode, count: 3)
                        case "rolling": .init(kind: mode, windowDays: 7, minHits: 3)
                        default: .init()
                        }
                    }
                ), options: ["single", "consecutive", "rolling"]) { strings.review($0) }
                if spec.wrappedValue.triggerPolicy.kind == "consecutive" {
                    integer("consecutiveDays", value: spec.triggerPolicy.count, fallback: 3)
                }
                if spec.wrappedValue.triggerPolicy.kind == "rolling" {
                    integer("windowDays", value: spec.triggerPolicy.windowDays, fallback: 7)
                    integer("minHits", value: spec.triggerPolicy.minHits, fallback: 3)
                }
                Text(strings.review("dailyConditions")).font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ReviewPredicateEditor(strings: strings, catalog: catalog, node: spec.predicate, depth: 0)
            }
        }
    }

    private func formSection<Content: View>(_ key: String, @ViewBuilder content: () -> Content) -> some View {
        let rows = content()
        return SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.review(key)).font(.headline).accessibilityAddTraits(.isHeader)
                ResponsiveFormRows {
                    VStack(alignment: .leading, spacing: 10) { rows }
                }
            }
        }
    }

    private func integer(_ key: String, value: Binding<Int?>, fallback: Int) -> some View {
        LabeledContent(strings.review(key)) {
            TextField(strings.review(key), value: Binding(
                get: { value.wrappedValue ?? fallback }, set: { value.wrappedValue = $0 }), format: .number)
                .labelsHidden()
        }
    }

    private func trialPanel(_ spec: Binding<ReviewRuleSpec>, catalog: LedgerFormContext) -> some View {
        let allowed = spec.wrappedValue.target.instrumentIds ?? []
        let candidates = (catalog.instruments ?? []).filter {
            $0.archived != true && (spec.wrappedValue.target.kind == "all_current" || allowed.contains($0.id))
        }
        return SectionPanel {
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.review("preview")).font(.headline)
                let title = strings.review("previewInstrument")
                LabeledContent(title) {
                    EntitySearchPicker.instrument(title: title, instruments: candidates,
                                                  selection: $instrument, strings: strings,
                                                  accessibilityID: "review-trial-instrument",
                                                  fallback: strings.review("unknownInvestment"),
                                                  emptySelectionTitle: strings.review("selectInstrument"))
                }
                Button(strings.review("preview")) { preview() }
                    .disabled(!candidates.contains { $0.id == instrument })
                    .accessibilityIdentifier("review-preview-rule")
                if let trial {
                    ReviewWindowDetails(value: trial.window, strings: strings)
                    if let days = trial.days, !days.isEmpty {
                        FormPickerRow(title: strings.review("selectDay"), selection: $trialDay,
                                      options: days.map { Optional($0.on) }) { $0.map(strings.civilDate) ?? "" }
                        if let day = days.first(where: { $0.on == trialDay }) {
                            ReviewAssessmentDetails(value: day.result, strings: strings)
                            ForEach(day.coverage.missing ?? [], id: \.self) { Text(strings.reviewReason($0)) }
                        }
                    }
                }
            }
        }
    }

    private func load() async {
        do {
            catalog = try await LedgerClient.options(paths)
            if specification == nil, let catalog {
                var spec: ReviewRuleSpec = try await ReviewClient.send(paths, "defaults", ChecksClient.Empty())
                spec.schedule.timezone = catalog.timezone
                spec.predicate = .init(all: [.init(leaf: .make("amount", currency: catalog.baseCurrency))])
                specification = spec
            }
            issue = nil
        } catch { issue = AccountService.error(error, strings: strings) }
    }

    private func preview() {
        guard let spec = specification, let instrument else { return }
        run {
            let result: ReviewRuleTrial = try await ReviewClient.send(paths, "preview",
                ReviewClient.Trial(spec: spec, instrumentId: instrument))
            trial = result
            trialDay = result.days?.last?.on
        }
    }

    private func save() {
        guard let specification else { return }
        let command = saveRequest ?? ReviewClient.RuleSave(ruleId: ruleID, name: name, severity: severity,
            expectedRevision: baseRule?.rowRevision ?? 0, enabled: enabled, spec: specification)
        saveRequest = command
        run {
            do {
                let _: ReviewRule = try await ReviewClient.send(paths, rule == nil ? "create" : "update", command)
            } catch {
                guard let original = baseRule, AccountService.code(error) == "conflict" else { throw error }
                try await reconcile(command, from: original)
                return
            }
            changed()
            dismiss()
        }
    }

    private func reconcile(_ draft: ReviewClient.RuleSave, from original: ReviewRule) async throws {
        changed()
        trial = nil
        guard let latest = try await ReviewClient.latestRule(paths, id: original.id), latest.archivedAt == nil else {
            archived = true
            issue = strings.review("archived")
            return
        }
        guard latest.rowRevision != original.rowRevision else { throw LedgerFailure.backend("conflict") }
        let operation = ReviewClient.RuleMerge(original: original, latest: latest, draft: draft)
        let result = operation.applying([:])
        baseRule = latest
        useDraft = [:]
        conflicts = result.conflicts
        merge = conflicts.isEmpty ? nil : operation
        saveRequest = nil
        show(result.save)
    }

    private func show(_ command: ReviewClient.RuleSave) {
        name = command.name
        enabled = command.enabled
        severity = command.severity
        specification = command.spec
    }

    private func versionTitle(_ field: String, merge: ReviewClient.RuleMerge, draft: Bool) -> String {
        let label = strings.review(draft ? "useDraft" : "useLedger")
        let value: String
        switch field {
        case "name": value = draft ? merge.draft.name : merge.latest.name
        case "severity": value = strings.review("priority." + (draft ? merge.draft.severity : merge.latest.severity))
        case "enabled": value = strings.review((draft ? merge.draft.enabled : merge.latest.enabled) ? "enabled" : "paused")
        case "timezone": value = (draft ? merge.draft.spec : merge.latest.spec).schedule.timezone
        default: return label // Selecting a version previews the complete conditions in the form.
        }
        return label + " · " + value
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do { try await work() }
            catch {
                let copy = AccountService.error(error, strings: strings)
                issue = AccountService.code(error) == "validation" ? strings.review("invalidRule") : copy
                if AccountService.code(error) == "stale_preview" || AccountService.code(error) == "conflict" {
                    trial = nil
                }
            }
        }
    }
}

private struct ReviewPredicateEditor: View {
    let strings: AppLocalization
    let catalog: LedgerFormContext
    @Binding var node: ReviewPredicate
    let depth: Int
    @Environment(\.themePalette) private var palette

    var body: some View {
        SectionPanel(style: .inset) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 10) {
                    if let leaf = Binding($node.leaf) {
                        ReviewLeafEditor(strings: strings, catalog: catalog, leaf: leaf)
                    } else {
                        FormPickerRow(title: strings.review("matchMode"), selection: Binding(
                            get: { node.group }, set: { node = node.replacing(node.children, mode: $0) }
                        ), options: ["all", "any"]) {
                            strings.review($0 == "all" ? "allConditions" : "anyCondition")
                        }
                        ForEach(Array(node.children.indices), id: \.self) { index in
                            let child = Binding<ReviewPredicate>(
                                get: { node.children.indices.contains(index) ? node.children[index] : .init() },
                                set: { updated in
                                    var children = node.children
                                    guard children.indices.contains(index) else { return }
                                    children[index] = updated
                                    node = node.replacing(children)
                                }
                            )
                            HStack(alignment: .top, spacing: 8) {
                                ReviewPredicateEditor(strings: strings, catalog: catalog, node: child, depth: depth + 1)
                                Button {
                                    var children = node.children
                                    guard children.indices.contains(index) else { return }
                                    children.remove(at: index)
                                    node = node.replacing(children)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.secondary)
                                        .padding(6)
                                }
                                .buttonStyle(.plain)
                                .disabled(node.children.count < 2)
                                .help(strings.review("remove"))
                                .accessibilityLabel(strings.review("remove"))
                            }
                        }
                        HStack(spacing: 10) {
                            Button(strings.review("addCondition"), systemImage: "plus") {
                                node = node.replacing(node.children + [defaultLeaf])
                            }.disabled(node.children.count >= 20)
                            if depth == 0 {
                                Button(strings.review("addConditionGroup"), systemImage: "square.stack") {
                                    node = node.replacing(node.children + [.init(all: [defaultLeaf])])
                                }.disabled(node.children.count >= 20)
                            }
                        }
                    }
                }
            }
        }
        .overlay(alignment: .leading) {
            if node.leaf == nil {
                Capsule()
                    .fill(node.group == "any" ? palette.textTone(.warning) : palette.accent)
                    .frame(width: 2)
                    .padding(.vertical, 9)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var defaultLeaf: ReviewPredicate { .init(leaf: .make("amount", currency: catalog.baseCurrency)) }
}

private struct ReviewLeafEditor: View {
    let strings: AppLocalization
    let catalog: LedgerFormContext
    @Binding var leaf: ReviewPredicate.Leaf
    @FocusState private var thresholdFocused: Bool
    private static let amountRules = DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            FormPickerRow(title: strings.review("metric"), selection: Binding(
                get: { leaf.metric }, set: { leaf = .make($0, currency: catalog.baseCurrency) }
            ), options: ["amount", "cost", "price_change", "annualized", "type", "instrument"],
                          accessibilityID: "review-rule-predicate-metric") {
                strings.review("metrics." + $0)
            }
            switch leaf.metric {
            case "type":
                let title = strings.review("metrics.type")
                LabeledContent(title) {
                    EntitySearchPicker(title: title, options: (catalog.instrumentTypes ?? []).map {
                        EntitySearchOption(id: $0, title: strings.review("types." + $0), detail: "")
                    }, selection: selectionIDs($leaf.types), strings: strings, accessibilityID: "review-rule-predicate-types",
                                       optionArtwork: { DirectoryIcons.instrumentTypeArtwork($0.id) })
                }
            case "instrument":
                FormPickerRow(title: strings.review("instrumentOperator"), selection: text($leaf.comparison, fallback: "in"),
                              options: ["in", "not_in"]) {
                    strings.review($0 == "in" ? "includesAny" : "excludesAll")
                }
                reviewInstrumentPicker(selection: $leaf.instrumentIds, items: catalog.instruments ?? [],
                                       strings: strings, id: "review-rule-predicate-instruments")
            default:
                FormPickerRow(title: strings.review("operator"), selection: text($leaf.comparison, fallback: ">"),
                              options: [">", ">=", "<", "<="]) { $0 }
                if ["amount", "cost"].contains(leaf.metric) {
                    let currency = leaf.currency ?? catalog.baseCurrency
                    ExactAmountField(title: strings.review("value"), draft: numericDraft, currency: currency,
                                     rules: Self.amountRules, displayFractionDigits: Self.amountRules.fractionDigits,
                                     showError: leaf.value?.isEmpty == false && !thresholdFocused,
                                     focus: $thresholdFocused, strings: strings, accessibilityID: "review-rule-threshold")
                    LabeledContent(strings.review("currency")) {
                        EntitySearchPicker.currency(title: strings.review("currency"),
                                                    codes: Set(catalog.currencies + [currency]).sorted(),
                                                    selection: Binding(get: { leaf.currency ?? catalog.baseCurrency }, set: { leaf.currency = $0 }),
                                                    strings: strings, accessibilityID: "review-rule-currency", allowsClearing: false)
                    }
                    FormPickerRow(title: strings.review("fxMode"), selection: text($leaf.fxMode, fallback: "native"),
                                  options: ["native", "convert_on_day"]) {
                        strings.review($0 == "native" ? "nativeCurrency" : "convertOnDay")
                    }
                } else {
                    LabeledContent(strings.review("value")) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            TextField(strings.review("value"), text: numericDraft).labelsHidden().monospacedDigit()
                                .accessibilityHint("%")
                                .accessibilityIdentifier("review-rule-threshold")
                            Text(verbatim: "%").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                    FormPickerRow(title: strings.review("lookbackDays"), selection: Binding(
                        get: { leaf.lookbackDays ?? 30 }, set: { leaf.lookbackDays = $0 }
                    ), options: [7, 30, 90, 180, 365]) { strings.review("daysCount", strings.count($0)) }
                }
            }
        }
    }

    private var numericDraft: Binding<String> {
        let separator = strings.locale.decimalSeparator ?? "."
        return Binding(
            get: { (leaf.value ?? "").replacingOccurrences(of: ".", with: separator) },
            set: { leaf.value = $0.replacingOccurrences(of: separator, with: ".") }
        )
    }

    private func text(_ value: Binding<String?>, fallback: String = "") -> Binding<String> {
        Binding(get: { value.wrappedValue ?? fallback }, set: { value.wrappedValue = $0 })
    }
}

@MainActor
private func reviewInstrumentPicker(selection: Binding<[String]?>, items: [LedgerFormContext.Instrument],
                                    strings: AppLocalization, id: String) -> some View {
    let title = strings.review("selectedInstruments")
    let available = items.filter { $0.archived != true }
    let unavailable = (selection.wrappedValue ?? []).filter { id in !available.contains { $0.id == id } }
    return LabeledContent(title) {
        EntitySearchPicker.instruments(title: title, instruments: available, allInstruments: items,
                                       unavailableIDs: unavailable,
                                       unavailableTitle: strings.review("unavailableSelectedInstrument"),
                                       selection: selectionIDs(selection), strings: strings, accessibilityID: id,
                                       fallback: strings.review("unknownInvestment"))
    }
}

private func selectionIDs(_ collection: Binding<[String]?>) -> Binding<Set<String>> {
    Binding(get: { Set(collection.wrappedValue ?? []) },
            set: { collection.wrappedValue = EntitySelectionDraft.orderedIDs($0, preserving: collection.wrappedValue ?? []) })
}
