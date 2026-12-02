import SwiftUI

struct ReviewRuleEditor: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let rule: ReviewRule?
    let changed: () -> Void

    @Environment(\.dismiss) private var dismiss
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
    @State private var ruleID: String
    @State private var version = 0

    init(paths: LedgerPaths, strings: AppLocalization, rule: ReviewRule?, changed: @escaping () -> Void) {
        self.paths = paths
        self.strings = strings
        self.rule = rule
        self.changed = changed
        _specification = State(initialValue: rule?.spec)
        _name = State(initialValue: rule?.name ?? "")
        _severity = State(initialValue: rule?.severity ?? "p2")
        _enabled = State(initialValue: rule?.enabled ?? true)
        _ruleID = State(initialValue: rule?.id ?? UUID().uuidString.lowercased())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.review(rule == nil ? "newRule" : "editRule")).font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let catalog, let spec = Binding($specification) {
                        fields(spec, catalog: catalog)
                        trialPanel(spec, catalog: catalog)
                    } else if issue == nil {
                        ProgressView(strings.text(.ledgerLoading)).controlSize(.small)
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.circle")
                            .accessibilityIdentifier("review-rule-error")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(busy)
            Divider()
            HStack {
                Button(strings.catalog("catalog.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if catalog == nil || specification == nil {
                    Button(strings.text(.retry)) { version += 1 }
                } else {
                    Button(strings.review("saveRule")) { save() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("review-save-rule")
                }
            }.disabled(busy)
        }
        .padding(20)
        .frame(minWidth: 355, idealWidth: 585, minHeight: 480, idealHeight: 670)
        .interactiveDismissDisabled(busy)
        .task(id: version) { await load() }
        .onChange(of: specification) { trial = nil; saveRequest = nil }
        .onChange(of: [name, severity, String(enabled)]) { saveRequest = nil }
        .onChange(of: instrument) { trial = nil }
    }

    private func fields(_ spec: Binding<ReviewRuleSpec>, catalog: LedgerFormContext) -> some View {
        let mode = spec.wrappedValue.target.kind
        return VStack(alignment: .leading, spacing: 10) {
            TextField(strings.review("name"), text: $name).accessibilityIdentifier("review-rule-name")
            Toggle(strings.review("enabled"), isOn: $enabled)
            Picker(strings.review("severity"), selection: $severity) {
                ForEach(["p0", "p1", "p2"], id: \.self) { Text(strings.review("priority." + $0)).tag($0) }
            }
            Picker(strings.review("target"), selection: Binding(
                get: { spec.wrappedValue.target.kind },
                set: { spec.wrappedValue.target = .init(kind: $0, instrumentIds: $0 == "instruments" ? [] : nil) })) {
                Text(strings.review("allCurrent")).tag("all_current")
                Text(strings.review("selectedInstruments")).tag("instruments")
            }
            if mode == "instruments" {
                ReviewInstrumentChoices(selection: spec.target.instrumentIds, items: catalog.instruments ?? [], strings: strings)
            }
            Text(strings.review("positiveHoldings")).font(.caption).foregroundStyle(.secondary)
            Picker(strings.review("timezone"), selection: spec.schedule.timezone) {
                ForEach(Set(TimeZone.knownTimeZoneIdentifiers + [spec.wrappedValue.schedule.timezone]).sorted(), id: \.self) {
                    Text($0).tag($0)
                }
            }
            Picker(strings.review("trigger"), selection: Binding(
                get: { spec.wrappedValue.triggerPolicy.kind },
                set: { mode in
                    spec.wrappedValue.triggerPolicy = switch mode {
                    case "consecutive": .init(kind: mode, count: 3)
                    case "rolling": .init(kind: mode, windowDays: 7, minHits: 3)
                    default: .init()
                    }
                }
            )) {
                ForEach(["single", "consecutive", "rolling"], id: \.self) { Text(strings.review($0)).tag($0) }
            }
            if spec.wrappedValue.triggerPolicy.kind == "consecutive" {
                integer("consecutiveDays", value: spec.triggerPolicy.count, fallback: 3)
            }
            if spec.wrappedValue.triggerPolicy.kind == "rolling" {
                integer("windowDays", value: spec.triggerPolicy.windowDays, fallback: 7)
                integer("minHits", value: spec.triggerPolicy.minHits, fallback: 3)
            }
            Text(strings.review("dailyConditions")).font(.headline)
            ReviewPredicateEditor(strings: strings, catalog: catalog, node: spec.predicate, depth: 0)
        }
    }

    private func integer(_ key: String, value: Binding<Int?>, fallback: Int) -> some View {
        TextField(strings.review(key), value: Binding(
            get: { value.wrappedValue ?? fallback }, set: { value.wrappedValue = $0 }), format: .number)
    }

    private func trialPanel(_ spec: Binding<ReviewRuleSpec>, catalog: LedgerFormContext) -> some View {
        let allowed = spec.wrappedValue.target.instrumentIds ?? []
        let candidates = (catalog.instruments ?? []).filter {
            $0.archived != true && (spec.wrappedValue.target.kind == "all_current" || allowed.contains($0.id))
        }
        return SectionPanel {
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.review("preview")).font(.headline)
                Text(strings.review("previewReadOnly")).font(.caption).foregroundStyle(.secondary)
                Picker(strings.review("previewInstrument"), selection: $instrument) {
                    Text(strings.review("selectInstrument")).tag(Optional<String>.none)
                    ForEach(candidates) { Text($0.name).tag(Optional($0.id)) }
                }.accessibilityIdentifier("review-trial-instrument")
                Button(strings.review("preview")) { preview() }
                    .disabled(!candidates.contains { $0.id == instrument })
                    .accessibilityIdentifier("review-preview-rule")
                if let trial {
                    ReviewWindowDetails(value: trial.window, strings: strings)
                    if let days = trial.days, !days.isEmpty {
                        Picker(strings.review("selectDay"), selection: $trialDay) {
                            ForEach(days) { Text(strings.civilDate($0.on)).tag(Optional($0.on)) }
                        }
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
            expectedRevision: rule?.rowRevision ?? 0, enabled: enabled, spec: specification)
        saveRequest = command
        run {
            let _: ReviewRule = try await ReviewClient.send(paths, rule == nil ? "create" : "update", command)
            changed()
            dismiss()
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let leaf = Binding($node.leaf) {
                ReviewLeafEditor(strings: strings, catalog: catalog, leaf: leaf)
            } else {
                Picker(strings.review("matchMode"), selection: Binding(
                    get: { node.group }, set: { node = node.replacing(node.children, mode: $0) })) {
                    Text(strings.review("allConditions")).tag("all")
                    Text(strings.review("anyCondition")).tag("any")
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
                    ReviewPredicateEditor(strings: strings, catalog: catalog, node: child, depth: depth + 1)
                    Button(strings.review("remove"), role: .destructive) {
                        var children = node.children
                        guard children.indices.contains(index) else { return }
                        children.remove(at: index)
                        node = node.replacing(children)
                    }.buttonStyle(.link).disabled(node.children.count < 2)
                    Divider()
                }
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
        .padding(9)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private var defaultLeaf: ReviewPredicate { .init(leaf: .make("amount", currency: catalog.baseCurrency)) }
}

private struct ReviewLeafEditor: View {
    let strings: AppLocalization
    let catalog: LedgerFormContext
    @Binding var leaf: ReviewPredicate.Leaf

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker(strings.review("metric"), selection: Binding(
                get: { leaf.metric }, set: { leaf = .make($0, currency: catalog.baseCurrency) })) {
                ForEach(["amount", "cost", "price_change", "annualized", "type", "instrument"], id: \.self) {
                    Text(strings.review("metrics." + $0)).tag($0)
                }
            }
            switch leaf.metric {
            case "type":
                ForEach(catalog.instrumentTypes ?? [], id: \.self) { type in
                    Toggle(strings.review("types." + type), isOn: membership(type, in: $leaf.types))
                }
            case "instrument":
                Picker(strings.review("instrumentOperator"), selection: text($leaf.comparison, fallback: "in")) {
                    Text(strings.review("includesAny")).tag("in")
                    Text(strings.review("excludesAll")).tag("not_in")
                }
                ReviewInstrumentChoices(selection: $leaf.instrumentIds, items: catalog.instruments ?? [], strings: strings)
            default:
                Picker(strings.review("operator"), selection: text($leaf.comparison, fallback: ">")) {
                    ForEach([">", ">=", "<", "<="], id: \.self) { Text($0).tag($0) }
                }
                TextField(strings.review("value"), text: text($leaf.value)).monospacedDigit()
                if ["amount", "cost"].contains(leaf.metric) {
                    Picker(strings.review("currency"), selection: text($leaf.currency, fallback: catalog.baseCurrency)) {
                        ForEach(Set(catalog.currencies + [leaf.currency ?? catalog.baseCurrency]).sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    Picker(strings.review("fxMode"), selection: text($leaf.fxMode, fallback: "native")) {
                        Text(strings.review("nativeCurrency")).tag("native")
                        Text(strings.review("convertOnDay")).tag("convert_on_day")
                    }
                } else {
                    Picker(strings.review("lookbackDays"), selection: Binding(
                        get: { leaf.lookbackDays ?? 30 }, set: { leaf.lookbackDays = $0 })) {
                        ForEach([7, 30, 90, 180, 365], id: \.self) {
                            Text(strings.review("daysCount", strings.count($0))).tag($0)
                        }
                    }
                }
            }
        }
    }

    private func text(_ value: Binding<String?>, fallback: String = "") -> Binding<String> {
        Binding(get: { value.wrappedValue ?? fallback }, set: { value.wrappedValue = $0 })
    }
}

private struct ReviewInstrumentChoices: View {
    @Binding var selection: [String]?
    let items: [LedgerFormContext.Instrument]
    let strings: AppLocalization

    var body: some View {
        let available = items.filter { $0.archived != true }
        DisclosureGroup(strings.review("selectedCount", strings.count(selection?.count ?? 0))) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(available) { item in
                        Toggle(item.name, isOn: membership(item.id, in: $selection))
                    }
                    ForEach((selection ?? []).filter { id in !available.contains { $0.id == id } }, id: \.self) { id in
                        Toggle(strings.review("unavailableSelectedInstrument"), isOn: membership(id, in: $selection))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 150)
        }
    }
}

private func membership(_ value: String, in collection: Binding<[String]?>) -> Binding<Bool> {
    Binding(get: { collection.wrappedValue?.contains(value) == true }, set: { enabled in
        var values = collection.wrappedValue ?? []
        if enabled {
            if !values.contains(value) { values.append(value) }
        } else {
            values.removeAll { $0 == value }
        }
        collection.wrappedValue = values
    })
}
