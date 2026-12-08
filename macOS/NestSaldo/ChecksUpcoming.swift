import SwiftUI

struct ChecksUpcoming: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    @ObservedObject var navigation: ChecksNavigation
    let openMaintenance: (String?) -> Void

    @State private var product: ProductRoute?
    @State private var opening = false
    @State private var issue: String?

    private struct ProductRoute: Identifiable {
        let id: String
        let account: LedgerAccount
        let options: AccountFormContext
        let receipt: Bool
    }

    var body: some View {
        ChecksReadPanel(read: navigation.upcoming, strings: strings, retry: { navigation.refresh(.upcoming) },
                        scrollID: $navigation.upcomingScrollID) { report in
            header(report)
            if let issue {
                Label(issue, systemImage: "exclamationmark.circle").accessibilityIdentifier("upcoming-target-warning")
            }
            let filter = navigation.route.upcomingFilter
            let groups: [UpcomingFilter] = filter == .all ? [.attention, .scheduled, .eligible, .checks] : [filter]
            ForEach(groups, id: \.self) { group in
                if group == .checks {
                    checkGroup(report, force: filter != .all).id(group.rawValue)
                } else {
                    actionGroup(group, report: report, force: filter != .all).id(group.rawValue)
                }
            }
            if filter == .all && report.items.isEmpty && report.dataChecks.isEmpty {
                Text(strings.checks("upcomingEmpty")).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $product) { route in
            AccountProductSheet(paths: paths, account: route.account, options: route.options, selectedID: route.id,
                                strings: strings, beginReceipt: route.receipt) {
                if route.receipt { product = nil }
            }
        }
    }

    private func header(_ report: UpcomingItems) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.checks("upcomingWindow", strings.civilDate(report.windowStartOn),
                                strings.civilDate(report.windowEndOn), report.timezone))
                .font(.subheadline)
            Text(strings.checks("upcomingReadAt", strings.historyTime(report.asOf, timezone: report.timezone)))
                .font(.caption).foregroundStyle(.secondary)
            if report.completeness != "complete" {
                StatusBadge(label: strings.text(.partial), symbol: "exclamationmark.circle", tone: .warning)
            }
            ForEach(report.scopeWarnings, id: \.self) { warning in
                Text(reason(warning)).font(.caption).foregroundStyle(.secondary)
            }
            Picker(strings.checks("upcoming"), selection: $navigation.route.upcomingFilter) {
                ForEach(UpcomingFilter.allCases, id: \.self) { option in
                    Text(strings.checks("group." + option.rawValue)).tag(option)
                }
            }
            .accessibilityIdentifier("tasks-upcoming-filter")
            .onChange(of: navigation.route.upcomingFilter) {
                navigation.upcomingLimit = 12
                navigation.upcomingScrollID = nil
            }
        }
    }

    @ViewBuilder private func actionGroup(_ group: UpcomingFilter, report: UpcomingItems, force: Bool) -> some View {
        let rows = report.items.filter { $0.group == group.rawValue }
        if force || !rows.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 8) {
                    groupHeading(group, count: count(group, report: report))
                    if rows.isEmpty { Text(strings.checks("upcomingEmptyFilter")).foregroundStyle(.secondary) }
                    VStack(spacing: 2) {
                        AlternatingRows(rows.prefix(navigation.upcomingLimit)) { item in
                            actionRow(item, observedOn: report.localDate)
                        }
                    }
                    if rows.count > navigation.upcomingLimit { more }
                }
            }
        }
    }

    @ViewBuilder private func checkGroup(_ report: UpcomingItems, force: Bool) -> some View {
        if force || !report.dataChecks.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 8) {
                    groupHeading(.checks, count: report.counts.dataChecks)
                    if report.dataChecks.isEmpty { Text(strings.checks("upcomingEmptyFilter")).foregroundStyle(.secondary) }
                    VStack(spacing: 2) {
                        AlternatingRows(report.dataChecks.prefix(navigation.upcomingLimit)) { check in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(check.displayName).font(.subheadline.weight(.semibold))
                                if let day = check.anchorOn { Text(strings.civilDate(day)).font(.caption) }
                                ForEach(check.reasonCodes, id: \.self) { code in Text(reason(code)).font(.callout) }
                                if check.productId != nil || check.category == "data_issue" || ([check.target] + check.targets).contains(where: { $0.kind == "data_health" }) {
                                    HStack(spacing: 8) {
                                        if let id = check.productId {
                                            Button(strings.checks("viewTerms"), systemImage: "doc.text") {
                                                openProduct(id, expected: nil)
                                            }.disabled(opening)
                                        }
                                        if check.category == "data_issue" || ([check.target] + check.targets).contains(where: { $0.kind == "data_health" }) {
                                            Button(strings.checks("reviewData"), systemImage: "arrow.up.right") { openMaintenance(check.anchorOn) }
                                                .accessibilityIdentifier("upcoming-data-" + check.id)
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }.padding(.vertical, 4)
                        }
                    }
                    if report.dataChecks.count > navigation.upcomingLimit { more }
                }
            }
        }
    }

    private func actionRow(_ item: UpcomingItems.Item, observedOn: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let overdue = (item.daysFromToday ?? 0) < 0
            let phase = overdue && ["receipt_due", "blocked"].contains(item.phase) ? item.phase + "_overdue" : item.phase
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.displayName).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                StatusBadge(label: phaseTitle(phase), symbol: overdue ? "clock.badge.exclamationmark" : "calendar",
                            tone: overdue ? .loss : item.group == "attention" ? .warning : .neutral)
            }
            if let name = item.accountName { Text(name).font(.caption).foregroundStyle(.secondary) }
            if let day = item.maturityOn { dated("maturityDate", day) }
            if let day = item.eligibilityOn { dated("eligibilityDate", day) }
            if let day = item.estimatedReceiptOn {
                dated("estimatedReceipt", day)
                let label = strings.checks("receiptBasis." + item.receiptBasis)
                if label != "catalog.tasks.receiptBasis." + item.receiptBasis {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                }
            }
            if item.phase == "receipt_due" { Text(strings.checks("notActual")).font(.callout) }
            LabeledContent(strings.checks("estimatedAmount"), value: item.amount?.display(strings) ?? strings.text(.unavailable))
                .monospacedDigit()
            if item.amountStatus == "partial" {
                Text(strings.text(.partial)).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(item.reasonCodes, id: \.self) { code in
                Label(reason(code), systemImage: "exclamationmark.circle").font(.caption)
            }
            if item.assumptions.contains("weekdays_no_holidays") {
                Text(strings.checks("weekdays")).font(.caption).foregroundStyle(.secondary)
            }
            if item.productId != nil || ([item.primaryTarget] + item.targets).contains(where: { $0.kind == "data_health" }) || !item.reasonCodes.isEmpty {
                HStack(spacing: 10) {
                    if let id = item.productId {
                        Button(strings.checks(item.phase == "receipt_due" ? "verifyReceipt" : "viewTerms"),
                               systemImage: item.phase == "receipt_due" ? "checkmark.circle" : "doc.text") {
                            openProduct(id, expected: item)
                        }
                        .buttonStyle(.bordered).disabled(opening || !navigation.upcoming.isReady)
                        .accessibilityIdentifier("upcoming-product-" + id)
                    }
                    if ([item.primaryTarget] + item.targets).contains(where: { $0.kind == "data_health" }) || !item.reasonCodes.isEmpty {
                        Button(strings.checks("reviewData"), systemImage: "arrow.up.right") {
                            openMaintenance(item.reasonCodes.contains("missing_fx") ? observedOn : nil)
                        }
                        .buttonStyle(.link)
                    }
                }
                .controlSize(.small)
            }
        }.padding(.vertical, 4)
    }

    private func groupHeading(_ group: UpcomingFilter, count: Int) -> some View {
        Text(strings.checks("withCount", strings.checks("group." + group.rawValue), strings.count(count)))
            .font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func count(_ group: UpcomingFilter, report: UpcomingItems) -> Int {
        switch group {
        case .attention: report.counts.attention
        case .scheduled: report.counts.scheduled
        case .eligible: report.counts.eligible
        case .all, .checks: report.counts.dataChecks
        }
    }

    private var more: some View {
        Button(strings.checks("showMore")) { navigation.upcomingLimit += 12 }
            .accessibilityIdentifier("upcoming-show-more")
    }

    private func dated(_ key: String, _ value: String) -> some View {
        LabeledContent(strings.checks(key), value: strings.civilDate(value)).font(.callout)
    }

    private func phaseTitle(_ phase: String) -> String {
        let key = "phase." + phase
        let value = strings.checks(key)
        return value == "catalog.tasks." + key ? strings.text(.unavailable) : value
    }

    private func reason(_ code: String) -> String {
        let key = "upcomingReason." + code
        let value = strings.checks(key)
        return value == "catalog.tasks." + key ? strings.checks("unknownUpcomingReason") : value
    }

    private func openProduct(_ id: String, expected: UpcomingItems.Item?) {
        guard !opening else { return }
        opening = true
        issue = nil
        Task {
            defer { opening = false }
            do {
                let context = try await ChecksClient.upcoming(paths)
                if let expected,
                   !context.items.contains(where: { $0.id == expected.id && $0.occurrenceKey == expected.occurrenceKey &&
                       $0.productId == id && $0.phase == expected.phase }) {
                    issue = strings.checks("staleUpcoming")
                    navigation.refresh(.upcoming)
                    return
                }
                let read: AccountProductDetail = try await AccountService.call(paths, .products, "detail", AccountService.ID(id: id))
                let receipt = expected?.phase == "receipt_due"
                if receipt && !read.permittedActions.contains("settle") {
                    issue = strings.checks("staleUpcoming")
                    navigation.refresh(.upcoming)
                    return
                }
                async let account = AccountClient.detail(paths, id: read.product.accountId)
                async let options = AccountClient.options(paths)
                let (record, form) = try await (account, options)
                product = ProductRoute(id: id, account: record.record.account, options: form, receipt: receipt)
            } catch {
                issue = AccountService.error(error, strings: strings)
                navigation.refresh(.upcoming)
            }
        }
    }
}
