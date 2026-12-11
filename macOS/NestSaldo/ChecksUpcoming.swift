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
                SemanticBanner(message: issue, tone: .warning, symbol: "exclamationmark.circle")
                    .accessibilityIdentifier("upcoming-target-warning")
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
                SectionPanel {
                    PanelEmptyState(title: strings.checks("upcomingEmpty"), symbol: "calendar", minHeight: 56)
                }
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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                filterPicker
                windowStatus(report)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 5) {
                filterPicker
                windowStatus(report)
            }
        }
    }

    private func windowStatus(_ report: UpcomingItems) -> some View {
        HStack(spacing: 6) {
            Text(strings.text(.dateRange, strings.civilDate(report.windowStartOn), strings.civilDate(report.windowEndOn)))
                .help(strings.checks("upcomingReadAt", strings.historyTime(report.asOf, timezone: report.timezone)))
            if report.completeness != "complete" {
                StatusBadge(label: strings.text(.partial), symbol: "exclamationmark.circle", tone: .warning)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var filterPicker: some View {
        GlassSegmentedPicker(title: strings.checks("upcoming"), selection: $navigation.route.upcomingFilter,
                             options: UpcomingFilter.allCases, accessibilityID: "tasks-upcoming-filter") {
            strings.checks("group." + $0.rawValue)
        }
        .onChange(of: navigation.route.upcomingFilter) {
            navigation.upcomingLimit = 12
            navigation.upcomingScrollID = nil
        }
    }

    @ViewBuilder private func actionGroup(_ group: UpcomingFilter, report: UpcomingItems, force: Bool) -> some View {
        let rows = report.items.filter { $0.group == group.rawValue }
        if force || !rows.isEmpty {
            GroupedSectionCard {
                groupHeading(group, count: rows.count)
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    if rows.isEmpty { PanelEmptyState(title: strings.checks("upcomingEmptyFilter"), symbol: "calendar", minHeight: 56) }
                    VStack(spacing: 0) {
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
            GroupedSectionCard {
                groupHeading(.checks, count: report.dataChecks.count)
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    if report.dataChecks.isEmpty { PanelEmptyState(title: strings.checks("upcomingEmptyFilter"), symbol: "checklist", minHeight: 56) }
                    VStack(spacing: 0) {
                        AlternatingRows(report.dataChecks.prefix(navigation.upcomingLimit)) { check in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(check.displayName).font(.subheadline.weight(.semibold))
                                if let day = check.anchorOn {
                                    Text(strings.civilDate(day))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(check.reasonCodes, id: \.self) { code in
                                    Text(reason(code)).font(.callout).foregroundStyle(.secondary)
                                }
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
        let overdue = (item.daysFromToday ?? 0) < 0
        let phase = overdue && ["receipt_due", "blocked"].contains(item.phase) ? item.phase + "_overdue" : item.phase
        let dateParts = [
            item.maturityOn.map { "\(strings.checks("maturityDate")) \(strings.civilDate($0))" },
            item.eligibilityOn.map { "\(strings.checks("eligibilityDate")) \(strings.civilDate($0))" },
            item.estimatedReceiptOn.map { "\(strings.checks("estimatedReceipt")) \(strings.civilDate($0))" }
        ].compactMap { $0 }
        let needsMaintenanceLink = ([item.primaryTarget] + item.targets).contains(where: { $0.kind == "data_health" }) || !item.reasonCodes.isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    let subtitle = [item.accountName, dateParts.joined(separator: " · ")]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .help(item.assumptions.contains("weekdays_no_holidays") ? strings.checks("weekdays") : "")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(item.amount?.display(strings) ?? strings.text(.unavailable))
                        .font(.financialAmount(.callout))
                        .help(item.phase == "receipt_due" ? strings.checks("notActual") : "")
                    HStack(spacing: 6) {
                        if item.amountStatus == "partial" {
                            Text(strings.text(.partial)).font(.caption2).foregroundStyle(.secondary)
                        }
                        StatusBadge(label: phaseTitle(phase), symbol: overdue ? "clock.badge.exclamationmark" : "calendar",
                                    tone: overdue ? .loss : item.group == "attention" ? .warning : .neutral)
                    }
                }
            }
            ForEach(item.reasonCodes, id: \.self) { code in
                Label(reason(code), systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
            }
            if item.productId != nil || needsMaintenanceLink {
                HStack(spacing: 10) {
                    if let id = item.productId {
                        Button(strings.checks(item.phase == "receipt_due" ? "verifyReceipt" : "viewTerms"),
                               systemImage: item.phase == "receipt_due" ? "checkmark.circle" : "doc.text") {
                            openProduct(id, expected: item)
                        }
                        .buttonStyle(.bordered).disabled(opening || !navigation.upcoming.isReady)
                        .accessibilityIdentifier("upcoming-product-" + id)
                    }
                    if needsMaintenanceLink {
                        Button(strings.checks("reviewData"), systemImage: "arrow.up.right") {
                            openMaintenance(item.reasonCodes.contains("missing_fx") ? observedOn : nil)
                        }
                        .buttonStyle(.link)
                    }
                }
                .controlSize(.small)
            }
        }.padding(.vertical, 5)
    }

    private func groupHeading(_ group: UpcomingFilter, count: Int) -> some View {
        let (tone, symbol): (ProductTone, String) = switch group {
        case .attention: (.warning, "exclamationmark.circle")
        case .checks: (.neutral, "checklist")
        case .scheduled: (.neutral, "calendar")
        case .eligible: (.success, "checkmark.circle")
        case .all: (.neutral, "list.bullet")
        }
        return StatusBadge(label: strings.checks("withCount", strings.checks("group." + group.rawValue), strings.count(count)),
                           symbol: symbol, tone: tone, style: .inline)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    private var more: some View {
        Button(strings.checks("showMore")) { navigation.upcomingLimit += 12 }
            .accessibilityIdentifier("upcoming-show-more")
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
