import SwiftUI

enum MainPageLayout {
    static let maximumWidth: CGFloat = 1320
    static let inset: CGFloat = 20
}

extension EnvironmentValues {
    @Entry var mainPageTitle: String? = nil
    @Entry var compactPageActions = false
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
        let title = count == 0 ? strings.account("filters")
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
        strings: AppLocalization, filters: [AppliedPageFilter] = [], clearFilters: @escaping () -> Void = {},
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        MainPage(content: self, actions: actions(), strings: strings, filters: filters, clearFilters: clearFilters)
    }

    func mainPage(strings: AppLocalization) -> some View {
        mainPage(strings: strings) { EmptyView() }
    }
}

private struct MainPage<Content: View, Actions: View>: View {
    @Environment(\.mainPageTitle) private var title
    @State private var compact = false

    let content: Content
    let actions: Actions
    let strings: AppLocalization
    let filters: [AppliedPageFilter]
    let clearFilters: () -> Void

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
                    Spacer(minLength: 0)
                    GlassEffectContainer(spacing: 7) {
                        HStack(spacing: 7) { actions }
                            .fixedSize()
                            .buttonStyle(.glass)
                            .controlSize(.regular)
                            .environment(\.compactPageActions, compact)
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
        .onGeometryChange(for: Bool.self) { $0.size.width < 690 } action: { compact = $0 }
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

struct FullWidthDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        // Keep the native disclosure control and its accessibility semantics.
        // The label owns the extra hit area beside the native arrow.
        DisclosureGroup(isExpanded: configuration.$isExpanded) {
            configuration.content.disclosureGroupStyle(self)
        } label: {
            configuration.label
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { configuration.isExpanded.toggle() }
        }
        .disclosureGroupStyle(.automatic)
    }
}

enum ProductTone {
    case success, warning, loss, neutral

    func color(in scheme: ColorScheme) -> Color {
        switch self {
        case .success:
            scheme == .dark ? Color(red: 0.41, green: 0.78, blue: 0.73) : Color(red: 0.10, green: 0.42, blue: 0.40)
        case .warning: scheme == .dark ? .orange : Color(red: 0.58, green: 0.31, blue: 0.05)
        case .loss: scheme == .dark ? .pink : Color(red: 0.67, green: 0.14, blue: 0.24)
        case .neutral: .secondary
        }
    }
}

struct PageHeader<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                actions()
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                actions()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

struct SectionPanel<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePalette) private var palette
    @ViewBuilder var content: () -> Content

    var body: some View {
        let panel = RoundedRectangle(cornerRadius: 15)
        let fill = colorScheme == .dark
            ? Color(nsColor: .controlBackgroundColor).mix(with: .white, by: 0.035)
            : Color(nsColor: .textBackgroundColor)
        content()
            .padding(19)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: panel)
            .accessibilityElement(children: .contain)
            .overlay {
                if palette.increasedContrast {
                    panel.strokeBorder(.secondary)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

struct StatusBadge: View {
    let label: String
    let symbol: String
    let tone: ProductTone
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label(label, systemImage: symbol)
            .foregroundStyle(tone.color(in: colorScheme))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }
}

struct ProductStateView<Actions: View>: View {
    let title: String
    let symbol: String
    let detail: String
    var titleID: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityIdentifier(titleID ?? "")
        } description: {
            Text(detail)
        } actions: {
            actions()
        }
    }
}

struct EntityIcon: View {
    enum Artwork {
        case brand(Image)
        case symbol(String)
        case emoji(String)
        case initials(String)
    }

    let artwork: Artwork

    var body: some View {
        Group {
            switch artwork {
            case let .brand(image): image.resizable().scaledToFit()
            case let .symbol(name): Image(systemName: name)
            case let .emoji(value): Text(value)
            case let .initials(value): Text(String(value.prefix(2))).font(.caption.weight(.semibold))
            }
        }
        .frame(width: 25, height: 25)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}
