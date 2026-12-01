import AppKit
import SwiftUI

enum OnboardingClient {
    private struct Request: Encodable {
        let householdName: String
        let baseCurrency: String
        let memberNames: [String]
        let historyStartDate: String?
    }

    static func create(_ paths: LedgerPaths, household: String, currency: String,
                       members: [String], startDate: String?) async throws {
        let request = Request(householdName: household, baseCurrency: currency,
                              memberNames: members, historyStartDate: startDate)
        let json = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        try await BridgeClient.withManagement(paths: paths) { handle in
            var response = nw_buffer()
            defer { nw_release(&response) }
            let status = BridgeClient.withText(json) { nw_complete_onboarding(handle, $0, &response) }
            try BridgeClient.check(status, response)
        }
    }
}

struct OnboardingScreen: View {
    let paths: LedgerPaths
    let setup: LedgerStartup.Setup
    let strings: AppLocalization
    let reopen: () async -> Void

    private enum Step { case welcome, create }
    private enum Field: Hashable { case household, member(UUID), currency, history }
    private struct Member: Identifiable {
        let id = UUID()
        var name = ""
    }

    @State private var step = Step.welcome
    @State private var household = ""
    @State private var members = [Member()]
    @State private var currency: String?
    @State private var startDate: Date?
    @State private var optionsOpen = false
    @State private var busy = false
    @State private var issue: String?
    @State private var issueField: Field?
    @State private var preferredField: Field = .household
    @State private var preview: LocalRestorePreview?
    @State private var terminalIssue: String?
    @FocusState private var focus: Field?
    @AccessibilityFocusState private var issueFocused: Bool

    init(paths: LedgerPaths, setup: LedgerStartup.Setup, strings: AppLocalization,
         reopen: @escaping () async -> Void) {
        self.paths = paths
        self.setup = setup
        self.strings = strings
        self.reopen = reopen
        _currency = State(initialValue: setup.currency)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                Group {
                    switch step {
                    case .welcome: welcome
                    case .create: form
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
                    preferredField = .household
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

    private var form: some View {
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
                        Divider()
                        history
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
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("onboarding-submit")
            }
            .controlSize(.large)
            .disabled(busy)
        }
        .defaultFocus($focus, preferredField, priority: .userInitiated)
        .task {
            await Task.yield()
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

    private var history: some View {
        VStack(alignment: .leading, spacing: 6) {
            DatePicker(strings.text(.onboardingHistoryDate), selection: Binding(
                get: { startDate ?? setup.today },
                set: { startDate = $0; clearIssue(at: .history) }
            ), in: ...setup.today, displayedComponents: .date)
            .environment(\.calendar, setup.calendar.calendar)
            .environment(\.timeZone, setup.calendar.calendar.timeZone)
            .focused($focus, equals: .history)
            .accessibilityIdentifier("onboarding-history-date")
            if startDate != nil {
                Button(strings.text(.onboardingUseToday)) {
                    startDate = nil
                    clearIssue(at: .history)
                }.buttonStyle(.link)
            }
            let zone = setup.calendar.calendar.timeZone
            Text(strings.text(.onboardingHistoryHelp, zone.localizedName(for: .generic, locale: strings.locale) ?? setup.timezone))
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
        guard !busy else { return }
        clearIssue()
        busy = true
        let submitted = [members[0]] + members.dropFirst().filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let submittedName = household
        let submittedCurrency = currency ?? ""
        let submittedStart = startDate.map(setup.calendar.label)
        Task {
            defer { busy = false }
            do {
                try await OnboardingClient.create(paths, household: submittedName, currency: submittedCurrency,
                                                  members: submitted.map(\.name), startDate: submittedStart)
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
        case "historyStartDate", "localDate":
            issueField = .history
            optionsOpen = true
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
            case .history: issue = strings.text(.onboardingInvalidDate)
            case nil: issue = strings.text(.onboardingCreateError)
            }
        }
        if let issueField {
            preferredField = issueField
            // Keep the native field enabled during validation so focus can stay
            // on the field while the action buttons are disabled.
            focus = issueField
        }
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
