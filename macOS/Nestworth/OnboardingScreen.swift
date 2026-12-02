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
            var response = nw_buffer()
            defer { nw_release(&response) }
            let status = BridgeClient.withText(json) { nw_complete_onboarding(handle, $0, &response) }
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

    private enum Step { case welcome, create }
    private enum Field: Hashable { case household, member(UUID), currency, timezone, history }
    private struct Member: Identifiable {
        let id = UUID()
        var name = ""
    }

    @State private var step = Step.welcome
    @State private var household = ""
    @State private var members = [Member()]
    @State private var currency: String?
    @State private var timezone: String
    @State private var selectedDay: String?
    @State private var optionsOpen = false
    @State private var busy = false
    @State private var issue: String?
    @State private var issueField: Field?
    @State private var preview: LocalRestorePreview?
    @State private var terminalIssue: String?
    @FocusState private var focus: Field?
    @AccessibilityFocusState private var issueFocused: Bool

    init(paths: LedgerPaths, setup: LedgerStartup.Setup, strings: AppLocalization, language: Binding<AppLanguage>,
         reopen: @escaping () async -> Void) {
        self.paths = paths
        self.setup = setup
        self.strings = strings
        _language = language
        self.reopen = reopen
        _currency = State(initialValue: setup.currency)
        _timezone = State(initialValue: setup.timezone)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                Group {
                    switch step {
                    case .welcome: welcome
                    case .create:
                        TimelineView(.periodic(from: .now, by: 30)) { _ in form(dates(now: .now)) }
                    }
                }
                .frame(maxWidth: 450)
                .frame(minHeight: max(0, geometry.size.height - 56))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
                .padding(.vertical, 28)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker(strings.text(.language), selection: $language) {
                ForEach(AppLanguage.allCases, id: \.self) { option in
                    Text(strings.text(option.menuKey)).tag(option)
                }
            }
            .fixedSize()
            .accessibilityIdentifier("onboarding-language")
            .disabled(busy)
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .onChange(of: language) { clearIssue() }
        .sheet(item: $preview) { candidate in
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
        VStack(spacing: 16) {
            Image(.brandMark)
                .resizable()
                .scaledToFit()
                .frame(width: 76, height: 76)
                .accessibilityHidden(true)
            Text(strings.text(.onboardingWelcome))
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding-welcome")
            Text(strings.text(.onboardingWelcomeDetail))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 10) {
                Button(strings.text(.onboardingCreate)) {
                    clearIssue()
                    step = .create
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("onboarding-create")

                Button(strings.text(.onboardingRestore), action: chooseBackup)
                    .accessibilityIdentifier("onboarding-restore")
            }
            .controlSize(.large)
            .padding(.top, 8)
            .disabled(busy || preview != nil)
            if busy && preview == nil {
                ProgressView(strings.localData("working")).controlSize(.small)
            }
            inlineIssue(at: nil)
        }
        .multilineTextAlignment(.center)
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested() }
#endif
    }

    private func form(_ dates: OnboardingDates) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(strings.text(.onboardingCreate))
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(strings.text(.onboardingCreateDetail))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 14) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                    GridRow {
                        fieldLabel(.onboardingHousehold)
                        nameInput(strings.text(.onboardingHousehold), text: $household, field: .household,
                                  identifier: "onboarding-household")
                    }
                    GridRow {
                        fieldLabel(.onboardingFirstMember)
                        nameInput(strings.text(.onboardingFirstMember), text: $members[0].name,
                                  field: .member(members[0].id), identifier: "onboarding-member-0")
                    }
                    GridRow {
                        fieldLabel(.onboardingCurrency)
                        VStack(alignment: .leading, spacing: 5) {
                            EntitySearchPicker(title: strings.text(.onboardingCurrency), options: currencyOptions,
                                               selection: $currency, strings: strings, accessibilityID: "onboarding-currency",
                                               searchPrompt: strings.text(.onboardingSearchCurrency),
                                               emptySelectionTitle: strings.text(.onboardingChooseCurrency))
                                .focused($focus, equals: .currency)
                                .onChange(of: currency) { clearIssue(at: .currency) }
                            inlineIssue(at: .currency)
                        }
                    }
                }

                timezoneField
                history(dates)
                DisclosureGroup(isExpanded: $optionsOpen) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach($members) { $member in
                            if let index = members.firstIndex(where: { $0.id == member.id }), index > 0 {
                                additionalMember($member, at: index)
                            }
                        }
                        Button {
                            let member = Member()
                            members.append(member)
                            focus = .member(member.id)
                        } label: {
                            Label(strings.text(.onboardingAddMember), systemImage: "plus")
                        }
                        .accessibilityIdentifier("onboarding-add-member")
                    }
                    .padding(.top, 10)
                } label: {
                    Text(strings.text(.onboardingOptions))
                        .accessibilityIdentifier("onboarding-options")
                }
            }
            .allowsHitTesting(!busy)

            inlineIssue(at: nil)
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
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("onboarding-submit")
                    .disabled(dates.isFuture)
            }
            .controlSize(.large)
            .disabled(busy)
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

    private var currencyOptions: [EntitySearchOption] {
        setup.currencies.map { code in
            EntitySearchOption(id: code, title: strings.locale.localizedString(forCurrencyCode: code) ?? code,
                               detail: code)
        }
    }

    private func fieldLabel(_ title: AppText) -> some View {
        Text(strings.text(title))
            .accessibilityHidden(true)
    }

    private func nameInput(_ title: String, text: Binding<String>, field: Field, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            TextField("", text: text)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: field)
                .onChange(of: text.wrappedValue) { clearIssue(at: field) }
            inlineIssue(at: field)
        }
    }

    private func additionalMember(_ member: Binding<Member>, at index: Int) -> some View {
        let title = strings.text(.onboardingAdditionalMember, strings.count(index + 1))
        let memberID = member.wrappedValue.id
        return HStack(alignment: .top, spacing: 8) {
            LabeledContent(title) {
                nameInput(title, text: member.name, field: .member(memberID),
                          identifier: "onboarding-member-\(index)")
            }
            Button {
                clearIssue(at: .member(memberID))
                members.removeAll { $0.id == memberID }
            } label: {
                Image(systemName: "minus.circle")
            }
            .accessibilityLabel(strings.text(.onboardingRemoveMember, title))
        }
    }

    private var timezoneField: some View {
        let title = strings.preference("timezone")
        let identifiers = Set(TimeZone.knownTimeZoneIdentifiers + [setup.timezone, "UTC"])
        let options = identifiers.sorted().compactMap { id -> EntitySearchOption? in
            guard let zone = TimeZone(identifier: id) else { return nil }
            return EntitySearchOption(id: id, title: id, detail: zone.localizedName(for: .generic, locale: strings.locale) ?? id)
        }
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).accessibilityHidden(true)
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

    private func dates(now: Date) -> OnboardingDates {
        let zone = TimeZone(identifier: timezone) ?? setup.calendar.calendar.timeZone
        return OnboardingDates(timeZone: zone, selectedDay: selectedDay, now: now)
    }

    private func history(_ dates: OnboardingDates) -> some View {
        let civil = OnboardingDates.pickerCalendar
        return VStack(alignment: .leading, spacing: 6) {
            if selectedDay == nil {
                LabeledContent(strings.text(.onboardingHistoryDate)) {
                    Text(strings.civilDate(dates.today))
                        .accessibilityIdentifier("onboarding-history-date")
                }
                Button(strings.text(.onboardingChooseStartDate)) {
                    selectedDay = dates.today
                    focus = .history
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("onboarding-choose-start-date")
            } else if let today = civil.day(dates.today) {
                if dates.isFuture {
                    Text(strings.text(.onboardingHistoryFuture, strings.civilDate(dates.startDay)))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("onboarding-history-future")
                }
                LedgerCivilDateField(title: strings.text(.onboardingHistoryDate), date: Binding(
                    get: { (dates.isFuture ? nil : civil.day(dates.startDay)) ?? today },
                    set: { selectedDay = civil.label($0); clearIssue(at: .history) }
                ), bounds: .distantPast...today, dates: civil, locale: strings.locale,
                   accessibilityID: "onboarding-history-date")
                .focused($focus, equals: .history)
                Button(strings.text(.onboardingUseToday)) {
                    selectedDay = nil
                    clearIssue(at: .history)
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("onboarding-use-today")
            }
            Text(strings.text(.onboardingHistoryHelp))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            inlineIssue(at: .history)
        }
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
        let dates = dates(now: .now)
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
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                busy = false
            }
            do { preview = try await LocalDataClient.inspect(paths, source: url) }
            catch { issue = strings.localData(LocalRestoreFile.errorKey(error)) }
        }
    }

    private func discard(_ candidate: LocalRestorePreview) {
        guard !busy else { return }
        busy = true
        Task {
            do { try await LocalDataClient.discard(paths, token: candidate.token) }
            catch { issue = strings.localData(LocalRestoreFile.errorKey(error)) }
            preview = nil
            busy = false
        }
    }

    private func restore(_ candidate: LocalRestorePreview, word: String, acknowledged: Bool, chrome: Bool, format: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await LocalDataClient.restore(paths, token: candidate.token, confirmation: word,
                                                               acknowledged: acknowledged, chrome: chrome, format: format)
                guard result.restartRequired else { throw LedgerFailure.invalidResponse }
                preview = nil
                if let code = result.errorCode {
                    terminalIssue = strings.localData(LocalRestoreFile.errorKey(LedgerFailure.backend(code)))
                } else {
                    await reopen()
                }
            } catch {
                try? await LocalDataClient.discard(paths, token: candidate.token)
                preview = nil
                issue = strings.localData(LocalRestoreFile.errorKey(error))
            }
        }
    }
}
