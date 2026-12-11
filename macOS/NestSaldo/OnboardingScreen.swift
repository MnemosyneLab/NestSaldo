import AppKit
import SwiftUI

enum OnboardingClient {
    private struct Request: Encodable {
        let householdName: String
        let baseCurrency: String
        let memberNames: [String]
        let timezone: String
        let historyStartDate: String
    }

    static func create(_ paths: LedgerPaths, household: String, currency: String,
                       members: [String], timezone: String, startDate: String) async throws {
        let request = Request(householdName: household, baseCurrency: currency,
                              memberNames: members, timezone: timezone, historyStartDate: startDate)
        let json = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        try await BridgeClient.withManagement(paths: paths) { handle in
            var response = nestsaldo_buffer()
            defer { nestsaldo_release(&response) }
            let status = BridgeClient.withText(json) { nestsaldo_complete_onboarding(handle, $0, &response) }
            try BridgeClient.check(status, response)
        }
    }
}

struct OnboardingDates {
    // The picker carries civil labels in a neutral calendar. Go resolves the
    // submitted label to the start of the day in the selected ledger zone.
    static let pickerCalendar = LedgerCalendar(timeZone: .gmt)

    let today: String
    let selectedDay: String?
    var startDay: String { selectedDay ?? today }
    var isFuture: Bool { startDay > today }

    init(timeZone: TimeZone, selectedDay: String?, now: Date) {
        today = LedgerCalendar(timeZone: timeZone).label(now)
        self.selectedDay = selectedDay
    }
}

struct OnboardingScreen: View {
    let paths: LedgerPaths
    let setup: LedgerStartup.Setup
    let strings: AppLocalization
    @Binding var language: AppLanguage
    let reopen: () async -> Void
    private let clock: () -> Date
    @Environment(\.themePalette) private var palette

    private enum Step { case welcome, create }
    private enum Field: Hashable { case household, member(UUID), currency, timezone, history }
    private struct Member: Identifiable {
        let id = UUID()
        var name = ""
    }

    @MainActor
    private final class TimezoneOptions {
        private var locale: Locale?
        private var initialZone: String?
        private var options: [EntitySearchOption] = []

        func values(locale: Locale, initialZone: String) -> [EntitySearchOption] {
            if self.locale == locale && self.initialZone == initialZone { return options }
            let identifiers = Set(TimeZone.knownTimeZoneIdentifiers + [initialZone, "UTC"])
            options = identifiers.sorted().compactMap { id in
                guard let zone = TimeZone(identifier: id) else { return nil }
                return EntitySearchOption(id: id, title: id, detail: zone.localizedName(for: .generic, locale: locale) ?? id)
            }
            self.locale = locale
            self.initialZone = initialZone
            return options
        }
    }

    @State private var step = Step.welcome
    @State private var household = ""
    @State private var members = [Member()]
    @State private var currency: String?
    @State private var timezone: String
    @State private var timezoneOptions = TimezoneOptions()
    @State private var selectedDay: String?
    @State private var busy = false
    @State private var issue: String?
    @State private var issueField: Field?
    @StateObject private var restoreSession = LocalRestoreSession()
    private var preview: LocalRestorePreview? { restoreSession.preview }
    @State private var terminalIssue: String?
    @FocusState private var focus: Field?
    @AccessibilityFocusState private var issueFocused: Bool

    init(paths: LedgerPaths, setup: LedgerStartup.Setup, strings: AppLocalization, language: Binding<AppLanguage>,
         clock: @escaping () -> Date = Date.init, reopen: @escaping () async -> Void) {
        self.paths = paths
        self.setup = setup
        self.strings = strings
        _language = language
        self.reopen = reopen
        self.clock = clock
        _currency = State(initialValue: setup.currency)
        _timezone = State(initialValue: setup.timezone)
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ScrollView {
                    Group {
                        switch step {
                        case .welcome: welcome
                        case .create:
                            TimelineView(.periodic(from: .now, by: 30)) { _ in form(dates(now: clock())) }
                        }
                    }
                    .frame(maxWidth: step == .create ? 535 : 472)
                    .frame(minHeight: step == .welcome ? max(0, geometry.size.height - 56) : nil)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 28)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollEdgeEffectStyle(.hard, for: .top)
                if step == .create {
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        formActions(dates(now: clock()))
                    }
                }
            }
        }
        .background {
            palette.pageSurface
            if step == .welcome {
                RadialGradient(colors: [palette.series.opacity(0.10), .clear],
                               center: .top, startRadius: 0, endRadius: 420)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            LanguageMenu(language: $language, strings: strings, accessibilityID: "onboarding-language")
            .fixedSize()
            .disabled(busy)
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .background(step == .welcome ? Color.clear : palette.pageSurface)
        }
        .onChange(of: language) { clearIssue() }
        .sheet(item: Binding(get: { preview }, set: { _ in })) { candidate in
            RestoreReview(preview: candidate, strings: strings, busy: busy, firstRun: true,
                          cancel: { discard(candidate) }, install: { word, acknowledged, chrome, format in
                restore(candidate, word: word, acknowledged: acknowledged, chrome: chrome, format: format)
            })
            .interactiveDismissDisabled()
#if DEBUG
            .task { await QAWindowCapture.captureIfRequested(suffix: "restore-preview") }
#endif
        }
        .alert(strings.text(.onboardingReopenTitle), isPresented: Binding(
            get: { terminalIssue != nil }, set: { _ in }
        )) {
            Button(strings.text(.onboardingReopen)) {
                terminalIssue = nil
                Task { await reopen() }
            }
        } message: {
            Text(terminalIssue ?? "")
        }
    }

    private var welcome: some View {
        SectionPanel(style: .prominent) {
            VStack(spacing: 16) {
                Image(.brandMark)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 76, height: 76)
                    .accessibilityHidden(true)
                Text(strings.text(.onboardingWelcome))
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .foregroundStyle(palette.brandWordmark)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("onboarding-welcome")
                Text(strings.text(.onboardingWelcomeDetail))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    welcomeFeature(.onboardingFeaturePrivate, symbol: "lock.shield")
                    welcomeFeature(.onboardingFeatureMultiCurrency, symbol: "arrow.left.arrow.right")
                    welcomeFeature(.onboardingFeatureExact, symbol: "checkmark.seal")
                }
                .font(.callout)
                .padding(.vertical, 4)
                VStack(spacing: 10) {
                    Button {
                        clearIssue()
                        step = .create
                    } label: {
                        Text(strings.text(.onboardingCreate)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("onboarding-create")

                    Button(action: chooseBackup) {
                        Text(strings.text(.onboardingRestore)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("onboarding-restore")
                }
                .frame(maxWidth: 260)
                .controlSize(.large)
                .padding(.top, 8)
                .disabled(busy || preview != nil)
                if busy && preview == nil {
                    ProgressView(strings.localData("working")).controlSize(.small)
                }
                inlineIssue(at: nil)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested() }
#endif
    }

    private func welcomeFeature(_ key: AppText, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(palette.accent)
                .frame(width: 19)
                .accessibilityHidden(true)
            Text(strings.text(key))
                .multilineTextAlignment(.leading)
        }
    }

    private func form(_ dates: OnboardingDates) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Label(strings.text(.onboardingSetup), systemImage: "list.bullet")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
                Text(strings.text(.onboardingCreate))
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(strings.text(.onboardingCreateDetail))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 14) {
                formSection(strings.catalog("onboarding.group.household")) {
                    LabeledContent(strings.text(.onboardingHousehold)) {
                        nameInput(strings.text(.onboardingHousehold), text: $household, field: .household,
                                  identifier: "onboarding-household")
                    }
                }
                formSection(strings.catalog("onboarding.group.members")) {
                    LabeledContent(strings.text(.onboardingFirstMember)) {
                        nameInput(strings.text(.onboardingFirstMember), text: $members[0].name,
                                  field: .member(members[0].id), identifier: "onboarding-member-0")
                    }
                    ForEach(Array(members.dropFirst().enumerated()), id: \.element.id) { offset, member in
                        additionalMember(member.id, at: offset + 1)
                    }
                    LabeledContent {
                        Button {
                            let member = Member()
                            members.append(member)
                            focus = .member(member.id)
                        } label: {
                            Label(strings.text(.onboardingAddMember), systemImage: "plus")
                        }
                        .accessibilityIdentifier("onboarding-add-member")
                    } label: {
                        EmptyView()
                    }
                }
                formSection(strings.catalog("onboarding.group.ledger")) {
                    LabeledContent(strings.text(.onboardingCurrency)) {
                        VStack(alignment: .leading, spacing: 5) {
                            EntitySearchPicker.currency(title: strings.text(.onboardingCurrency), codes: setup.currencies,
                                                        selection: $currency, strings: strings, accessibilityID: "onboarding-currency",
                                                        searchPrompt: strings.text(.onboardingSearchCurrency),
                                                        emptySelectionTitle: strings.text(.onboardingChooseCurrency))
                                .focused($focus, equals: .currency)
                                .onChange(of: currency) { clearIssue(at: .currency) }
                            inlineIssue(at: .currency)
                        }
                    }
                    timezoneField
                    history(dates)
                }
            }
            .allowsHitTesting(!busy)

            inlineIssue(at: nil)
        }
        .onSubmit(create)
        .task {
            // Allow the form to install its native text fields before focusing.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            focus = .household
        }
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested(suffix: "create") }
#endif
    }

    private func formActions(_ dates: OnboardingDates) -> some View {
        HStack {
            Button(strings.text(.onboardingBack)) {
                clearIssue()
                step = .welcome
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("onboarding-back")
            Spacer()
            if busy { ProgressView().controlSize(.small).accessibilityLabel(strings.text(.onboardingCreating)) }
            Button(strings.text(.onboardingCreate), action: create)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("onboarding-submit")
                .disabled(dates.isFuture)
        }
        .controlSize(.large)
        .disabled(busy)
        .frame(maxWidth: 535)
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(palette.pageSurface)
        .overlay(alignment: .top) { Divider() }
    }

    private func formSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let rows = content()
        return SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                ResponsiveFormRows(labelWidth: 144, minimumSideBySideWidth: 417) {
                    VStack(alignment: .leading, spacing: 10) { rows }
                }
            }
        }
    }

    private func nameInput(_ title: String, text: Binding<String>, field: Field, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            TextField(title, text: text, prompt: Text(strings.text(
                field == .household ? .onboardingHouseholdExample : .onboardingMemberExample)))
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: field)
                .onChange(of: text.wrappedValue) { clearIssue(at: field) }
            inlineIssue(at: field)
        }
    }

    private func additionalMember(_ memberID: UUID, at index: Int) -> some View {
        let title = strings.text(.onboardingAdditionalMember, strings.count(index + 1))
        let name = Binding<String>(
            get: { members.first(where: { $0.id == memberID })?.name ?? "" },
            set: { value in
                if let offset = members.firstIndex(where: { $0.id == memberID }) { members[offset].name = value }
            }
        )
        return LabeledContent(title) {
            HStack(alignment: .center, spacing: 8) {
                nameInput(title, text: name, field: .member(memberID), identifier: "onboarding-member-\(index)")
                Button {
                    clearIssue(at: .member(memberID))
                    members.removeAll { $0.id == memberID }
                } label: {
                    Image(systemName: "xmark.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(strings.text(.onboardingRemoveMember, title))
                .accessibilityIdentifier("onboarding-remove-member-\(index)")
            }
        }
    }

    private var timezoneField: some View {
        let title = strings.preference("timezone")
        let options = timezoneOptions.values(locale: strings.locale, initialZone: setup.timezone)
        return LabeledContent(title) {
            VStack(alignment: .leading, spacing: 5) {
                EntitySearchPicker(title: title, options: options, selection: Binding(
                    get: { timezone },
                    set: { if let zone = $0 { timezone = zone; clearIssue() } }
                ), strings: strings, accessibilityID: "onboarding-timezone",
                   searchPrompt: strings.preference("searchTimezones"),
                   resultsLabel: strings.preference("timezoneResults"), allowsClearing: false)
                .focused($focus, equals: .timezone)
                inlineIssue(at: .timezone)
            }
        }
    }

    private func dates(now: Date) -> OnboardingDates {
        let zone = TimeZone(identifier: timezone) ?? setup.calendar.calendar.timeZone
        return OnboardingDates(timeZone: zone, selectedDay: selectedDay, now: now)
    }

    @ViewBuilder private func history(_ dates: OnboardingDates) -> some View {
        let civil = OnboardingDates.pickerCalendar
        if let today = civil.day(dates.today) {
            LedgerDateField(title: strings.text(.onboardingHistoryDate), date: Binding(
                get: { (dates.isFuture ? nil : civil.day(dates.startDay)) ?? today },
                set: { selectedDay = civil.label($0); clearIssue(at: .history) }
            ), bounds: .distantPast...today, dates: civil, strings: strings, clock: { today },
                accessibilityID: "onboarding-history-date")
            .focused($focus, equals: .history)
        }
        if dates.isFuture {
            InlineErrorBanner(message: strings.text(.onboardingHistoryFuture, strings.civilDate(dates.startDay)))
                .accessibilityIdentifier("onboarding-history-future")
        }
        if selectedDay != nil {
            LabeledContent {
                Button(strings.text(.onboardingUseToday)) {
                    selectedDay = nil
                    clearIssue(at: .history)
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("onboarding-use-today")
            } label: {
                EmptyView()
            }
        }
        LabeledContent {
            Text(strings.text(.onboardingHistoryHelp))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            EmptyView()
        }
        inlineIssue(at: .history)
    }

    @ViewBuilder private func inlineIssue(at field: Field?) -> some View {
        if let issue, issueField == field {
            StatusBadge(label: issue, symbol: "exclamationmark.circle", tone: .loss)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("onboarding-error")
                .accessibilityFocused($issueFocused)
                .task(id: issue) { issueFocused = true }
        }
    }

    private func clearIssue(at field: Field? = nil) {
        guard field == nil || field == issueField else { return }
        issue = nil
        issueField = nil
    }

    private func create() {
        let dates = dates(now: clock())
        guard !busy, !dates.isFuture else { return }
        clearIssue()
        busy = true
        let submitted = [members[0]] + members.dropFirst().filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let submittedName = household
        let submittedCurrency = currency ?? ""
        let submittedZone = timezone
        let submittedStart = dates.startDay
        Task {
            defer { busy = false }
            do {
                try await OnboardingClient.create(paths, household: submittedName, currency: submittedCurrency,
                                                  members: submitted.map(\.name), timezone: submittedZone, startDate: submittedStart)
                await reopen()
            } catch LedgerFailure.backend("conflict") {
                await reopen()
            } catch {
                presentCreateIssue(error, members: submitted)
            }
        }
    }

    private func presentCreateIssue(_ error: Error, members: [Member]) {
        guard let failure = error as? LedgerFieldFailure else {
            issue = strings.text(.onboardingCreateError)
            return
        }
        switch failure.field {
        case "householdName": issueField = .household
        case "members": issueField = .member(members[0].id)
        case "baseCurrency", "currency": issueField = .currency
        case "timezone": issueField = .timezone
        case "historyStartDate", "localDate": issueField = .history
        default:
            if failure.field.hasPrefix("memberNames."), let index = Int(failure.field.dropFirst("memberNames.".count)),
               members.indices.contains(index) {
                issueField = .member(members[index].id)
            }
        }
        if let maxLength = failure.maxLength {
            issue = strings.text(.onboardingNameTooLong, strings.count(maxLength))
        } else {
            switch issueField {
            case .household: issue = strings.text(.onboardingHouseholdRequired)
            case .member: issue = strings.text(.onboardingMemberRequired)
            case .currency: issue = strings.text(.onboardingChooseCurrency)
            case .timezone: issue = strings.text(.onboardingCreateError)
            case .history: issue = strings.text(.onboardingInvalidDate)
            case nil: issue = strings.text(.onboardingCreateError)
            }
        }
        focus = issueField
    }

    private func chooseBackup() {
        guard !busy, let url = LocalRestoreFile.choose(strings) else { return }
        clearIssue()
        busy = true
        Task {
            defer { busy = false }
            do { try await restoreSession.inspect(paths, source: url) }
            catch { issue = strings.localData(LocalRestoreFile.errorKey(error)) }
        }
    }

    private func discard(_ candidate: LocalRestorePreview) {
        guard !busy else { return }
        busy = true
        Task {
            do { try await restoreSession.discard(paths, candidate: candidate) }
            catch { issue = strings.localData(LocalRestoreFile.errorKey(error)) }
            busy = false
        }
    }

    private func restore(_ candidate: LocalRestorePreview, word: String, acknowledged: Bool, chrome: Bool, format: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await restoreSession.install(paths, candidate: candidate, word: word,
                                                              acknowledged: acknowledged, chrome: chrome, format: format,
                                                              requiresRestart: true)
                if let code = result.errorCode {
                    terminalIssue = strings.localData(LocalRestoreFile.errorKey(LedgerFailure.backend(code)))
                } else {
                    await reopen()
                }
            } catch {
                issue = strings.localData(LocalRestoreFile.errorKey(error))
            }
        }
    }
}
