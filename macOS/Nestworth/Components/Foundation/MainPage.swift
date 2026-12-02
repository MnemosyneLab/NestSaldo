import SwiftUI

extension EnvironmentValues {
    @Entry var mainPageTitle: String? = nil
    @Entry var compactPageActions = false
}

struct PageBackAction {
    let title: String
    let id: String
    var belowWidth: CGFloat? = nil
    var closesOnEscape = false
    var replacesPageActions = false
    let action: () -> Void
}

struct AppliedPageFilter: Identifiable {
    let id: String
    let label: String
    let value: String
    let remove: () -> Void

    func title(_ strings: AppLocalization) -> String {
        strings.catalog("catalog.pageFilter.condition", label, value)
    }
}

struct PageFilterButton: View {
    @Environment(\.themePalette) private var palette

    let strings: AppLocalization
    let count: Int
    let id: String
    let action: () -> Void

    var body: some View {
        let title = count == 0 ? strings.catalog("catalog.account.filters")
            : strings.catalog("catalog.pageFilter.active", strings.count(count))
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: count == 0 ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                if count > 0 {
                    Text(strings.count(count)).monospacedDigit()
                }
            }
            .foregroundStyle(count == 0 ? Color.primary : palette.accent)
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

struct PageFilterFormActions: View {
    let strings: AppLocalization
    let cancel: () -> Void
    let apply: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(strings.catalog("catalog.cancel"), action: cancel)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("page-filter-cancel")
            Button(strings.catalog("catalog.inputApply"), action: apply)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("page-filter-apply")
        }
    }
}

struct PageActionLabel: View {
    @Environment(\.compactPageActions) private var compact

    let title: String
    let symbol: String
    var iconOnly = false

    var body: some View {
        if compact || iconOnly {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: symbol).fixedSize()
        }
    }
}

struct PageActionLayout<Content: View>: View {
    @Environment(\.compactPageActions) private var compact
    @ViewBuilder var content: (Bool) -> Content

    var body: some View { content(compact) }
}

extension View {
    func mainPage<Actions: View>(
        strings: AppLocalization, back: PageBackAction? = nil,
        filters: [AppliedPageFilter] = [], clearFilters: @escaping () -> Void = {},
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        MainPage(content: self, actions: actions(), strings: strings, back: back, filters: filters, clearFilters: clearFilters)
    }

    func mainPage(strings: AppLocalization) -> some View {
        mainPage(strings: strings) { EmptyView() }
    }
}

private struct MainPage<Content: View, Actions: View>: View {
    @Environment(\.mainPageTitle) private var title
    @State private var contentWidth: CGFloat = MainPageLayout.maximumWidth

    let content: Content
    let actions: Actions
    let strings: AppLocalization
    let back: PageBackAction?
    let filters: [AppliedPageFilter]
    let clearFilters: () -> Void

    private var visibleBack: PageBackAction? {
        guard let back, contentWidth < (back.belowWidth ?? .infinity) else { return nil }
        return back
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: 12) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                        .help(title)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("page-title")
                    if let visibleBack {
                        Button(action: visibleBack.action) {
                            Label(visibleBack.title, systemImage: "chevron.backward").labelStyle(.iconOnly)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .controlSize(.regular)
                        .keyboardShortcut(visibleBack.closesOnEscape ? .cancelAction : nil)
                        .help(visibleBack.title)
                        .accessibilityIdentifier(visibleBack.id)
                    }
                    Spacer(minLength: 0)
                    if visibleBack?.replacesPageActions != true {
                        GlassEffectContainer(spacing: 7) {
                            HStack(spacing: 7) { actions }
                                .fixedSize()
                                .buttonStyle(.glass)
                                .buttonBorderShape(.capsule)
                                .controlSize(.regular)
                                .environment(\.compactPageActions, contentWidth < MainPageLayout.compactWidth)
                        }
                    }
                }
                .padding(.horizontal, MainPageLayout.inset)
                .frame(height: 50)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("page-header")
            }
            if !filters.isEmpty {
                AppliedFilterStrip(strings: strings, filters: filters, clear: clearFilters)
                    .padding(.horizontal, MainPageLayout.inset)
                    .padding(.bottom, 4)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
    }
}

private struct AppliedFilterStrip: View {
    @Environment(\.themePalette) private var palette

    let strings: AppLocalization
    let filters: [AppliedPageFilter]
    let clear: () -> Void

    var body: some View {
        let clearTitle = strings.catalog("catalog.pageFilter.clearAll")
        HStack(spacing: 9) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(filters) { filter in
                        let title = filter.title(strings)
                        let removeTitle = strings.catalog("catalog.pageFilter.remove", title)
                        Button(action: filter.remove) {
                            HStack(spacing: 5) {
                                Text(title).lineLimit(1).frame(maxWidth: 260)
                                Image(systemName: "xmark").font(.caption2.weight(.semibold))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(palette.selectionFill, in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .help(removeTitle)
                        .accessibilityLabel(removeTitle)
                        .accessibilityIdentifier("page-filter-chip-" + filter.id)
                    }
                }
                .padding(.vertical, 2)
            }
            .defaultScrollAnchor(.leading)
            .scrollBounceBehavior(.basedOnSize)
            Button(action: clear) {
                ViewThatFits(in: .horizontal) {
                    Text(clearTitle).fixedSize()
                    Label(clearTitle, systemImage: "xmark.circle").labelStyle(.iconOnly)
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(palette.accent)
            .help(clearTitle)
            .accessibilityLabel(clearTitle)
            .accessibilityIdentifier("page-filters-clear")
        }
        .frame(height: 32)
        .font(.caption)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(strings.catalog("catalog.pageFilter.active", strings.count(filters.count)))
        .accessibilityIdentifier("page-active-filters")
    }
}

struct PageActionMenu<Items: View>: View {
    let title: String
    let symbol: String
    var iconOnly = false
    @ViewBuilder var items: () -> Items

    var body: some View {
        Menu(content: items) {
            PageActionLabel(title: title, symbol: symbol, iconOnly: iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .padding(.horizontal, 10)
        .frame(minHeight: 26)
        .glassEffect(.regular.interactive(), in: .capsule)
        .help(title)
        .accessibilityLabel(title)
    }
}
