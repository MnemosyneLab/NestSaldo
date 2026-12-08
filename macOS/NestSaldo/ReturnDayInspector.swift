import AppKit
import SwiftUI

struct ReturnDayInspector: View {
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let date: String
    let strings: AppLocalization
    let catalog: AssetChangesContext
    let openChanges: () -> Void
    let dismiss: () -> Void

    @State private var day: ReturnAnalysisDay?
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: strings.civilDate(date), subtitle: strings.performance("dayDetail")) {
                Button(strings.history("done"), action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("return-day-close")
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if let day {
                        evidence(day)
                    } else if failed {
                        ReturnAnalysisRetry(title: strings.performance("dayError"), strings: strings) { revision += 1 }
                    } else {
                        ProgressView(strings.performance("loading"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider()
            Button(action: openChanges) {
                Label(strings.performance("viewDayChanges"), systemImage: "arrow.left.arrow.right")
            }
            .padding(16)
            .accessibilityIdentifier("return-day-to-asset")
        }
        .frame(minWidth: 340, idealWidth: 500, maxWidth: 565,
               minHeight: 310, idealHeight: 490, maxHeight: 585, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("return-day-inspector")
        .task(id: revision) { await load() }
    }

    @ViewBuilder
    private func evidence(_ day: ReturnAnalysisDay) -> some View {
        DetailFactRow(label: strings.performance("returnAmount")) {
            strings.signedChangeAmount(day.returnAmount)
                .accessibilityIdentifier("return-day-amount")
        }
        .padding(.horizontal, 5)
        if day.amountStatus != "complete" {
            Text(strings.performanceAmountStatus(day.amountStatus)).font(.caption).foregroundStyle(.secondary)
        }
        DetailFactRow(label: strings.performance("dailyRate")) {
            Text(strings.performanceRate(day.returnRate)).monospacedDigit()
                .financialValueTone(MoneyText.changeTone(for: day.returnRate))
                .help(day.returnRate ?? strings.text(.unavailable))
                .accessibilityIdentifier("return-day-rate")
        }
        .padding(.horizontal, 5)
        if day.returnRate == nil {
            Text(strings.performanceRateReason(day.rateMissingReason, rated: day.ratedDays, total: day.totalDays))
                .font(.caption).foregroundStyle(.secondary)
        }
        Text(strings.performanceCoverage(day.ratedDays, day.totalDays))
            .font(.caption).foregroundStyle(.secondary)
        if !day.currency.isEmpty {
            Text(strings.performance(day.valuation == "native" ? "nativeValuation" : "baseValuation", day.currency))
                .font(.caption).foregroundStyle(.secondary)
        }
        if day.valuationForced != nil {
            Text(strings.performance("forcedValuation")).font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        Group {
            DetailFactRow(label: strings.performance("beginning")) {
                Text(strings.assetAmount(day.beginningInvestedValue))
            }
            DetailFactRow(label: strings.performance("ending")) {
                Text(strings.assetAmount(day.endingInvestedValue))
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 5)
        if let components = day.composition, !components.isEmpty {
            Text(strings.performance("components")).font(.headline).accessibilityAddTraits(.isHeader)
            AlternatingRows(components) { value in
                let label = strings.performanceLabel("component", value.component, fallback: strings.performance("otherComponent"))
                DetailFactRow(label: label) { strings.signedChangeAmount(value.amount).monospacedDigit() }
            }
        }
        if let contributors = day.contributors, !contributors.isEmpty {
            Text(strings.performance("contributors")).font(.headline).accessibilityAddTraits(.isHeader)
            AlternatingRows(contributors) { value in
                let fallback = value.key == "cash" ? strings.asset("cash") : value.label
                let label = catalog.instrumentName(value.key) ?? catalog.accountName(value.key) ?? fallback
                DetailFactRow(label: label) { strings.signedChangeAmount(value.amount).monospacedDigit() }
            }
        }
        if let issues = day.issues, !issues.isEmpty {
            Text(strings.performance("issues")).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(issues.indices, id: \.self) { idx in
                Label(strings.performanceLabel("status", issues[idx].status, fallback: strings.performance("rateUnavailable")),
                      systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        failed = false
        do {
            let result = try await ReturnAnalysisClient.day(paths, query, date: date)
            try Task.checkCancellation()
            day = result
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
