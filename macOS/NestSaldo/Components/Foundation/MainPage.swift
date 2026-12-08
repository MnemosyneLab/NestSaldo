import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var mainPageHeader: MainPageHeader? = nil
    @Entry var compactPageActions = false
    @Entry var isPageAction = false
}

struct MainPageHeader {
    let title: String
    let contentLeading: CGFloat
    let windowWidth: CGFloat
    let sidebar: WindowNavigationButton
    let back: WindowNavigationButton
    let forward: WindowNavigationButton
}

struct WindowNavigationButton: View {
    let title: String
    let symbol: String
    let id: String
    var enabled = true
    var shortcut: KeyboardShortcut? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .labelStyle(.iconOnly)
            .keyboardShortcut(shortcut)
            .help(title)
            .disabled(!enabled)
            .accessibilityIdentifier(id)
    }
}

struct PageBackAction {
    let title: String
    let id: String
    var belowWidth: CGFloat? = nil
    var closesOnEscape = false
    var replacesPageActions = false
    var splitCloseID: String? = nil
    let action: () -> Void
}

enum ListDetailLayout {
    case listSidebar(width: CGFloat, minimumDetailWidth: CGFloat)
    case detailSidebar(width: CGFloat, minimumListWidth: CGFloat)

    static let workspace = Self.listSidebar(width: 340, minimumDetailWidth: 360)

    var splitWidth: CGFloat {
        switch self {
        case let .listSidebar(width, minimum), let .detailSidebar(width, minimum): width + minimum + 1
        }
    }

    func listWidth(in width: CGFloat) -> CGFloat {
        switch self {
        case let .listSidebar(listWidth, _): listWidth
        case let .detailSidebar(detailWidth, _): width - detailWidth - 1
        }
    }
}

/// Keep the list mounted while inspecting an item so closing the detail
/// restores the same list, including its filters and scroll position.
struct ListDetailView<Items: View, Detail: View>: View {
    let layout: ListDetailLayout
    let back: PageBackAction?
    let accessibilityID: String
    @ViewBuilder let items: (CGFloat) -> Items
    @ViewBuilder let detail: (Bool) -> Detail

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let split = back != nil && width >= layout.splitWidth
            let overlay = back != nil && !split
            let listWidth = split ? layout.listWidth(in: width) : width
            ZStack {
                HStack(spacing: 0) {
                    items(listWidth).frame(width: listWidth)
                    if split {
                        Divider()
                        detail(false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier(accessibilityID + "-pane")
                    }
                }
                .disabled(overlay)
                .accessibilityHidden(overlay)
                .allowsHitTesting(!overlay)

                if overlay {
                    detail(true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .underPageBackgroundColor))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier(accessibilityID + "-overlay")
                }
            }
        }
    }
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
            .foregroundStyle(count == 0 ? Color.primary : palette.controlTint ?? Color(nsColor: .controlAccentColor))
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

struct FilterPopover<Content: View>: View {
    let strings: AppLocalization
    let width: CGFloat
    var showsActions = true
    let cancel: () -> Void
    let apply: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .vertical) {
                fields
                ScrollView { fields }
            }
            if showsActions {
                Divider()
                PageFilterFormActions(strings: strings, cancel: cancel, apply: apply)
            }
        }
        .padding(14)
        .frame(width: width)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 11, content: content)
    }
}

struct ReviewFooter: View {
    let strings: AppLocalization
    let id: String
    let reviewing: Bool
    let busy: Bool
    let uncertain: Bool
    let canPreview: Bool
    let confirmationFocus: FocusState<Bool>.Binding
    let cancel: () -> Void
    let edit: () -> Void
    let preview: () -> Void
    let confirm: () -> Void

    var body: some View {
        HStack {
            Button(strings.catalog("catalog.cancel"), action: cancel)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(id + "-cancel")
                .disabled(busy || uncertain)
            if reviewing && !uncertain {
                Button(strings.ledger("entry.edit"), action: edit)
                    .accessibilityIdentifier(id + "-back")
                    .disabled(busy)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if reviewing {
                Button(strings.ledger(uncertain ? "entry.retryConfirm" : "entry.confirm"), action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .focused(confirmationFocus)
                    .accessibilityIdentifier(id + "-confirm")
                    .disabled(busy)
            } else {
                Button(strings.ledger("entry.preview"), action: preview)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(id + "-preview")
                    .disabled(busy || !canPreview)
            }
        }
    }
}

struct FormIssueBanner: View {
    let message: String
    let id: String
    let focus: AccessibilityFocusState<Bool>.Binding

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.callout)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(id)
            .accessibilityFocused(focus)
    }
}

enum PageActionGlassMetrics {
    static let minimumWidth: CGFloat = 32
    static let height: CGFloat = 28
    static let horizontalInset: CGFloat = 10
    static let compactHorizontalInset: CGFloat = 5
}

extension View {
    func pageActionGlass(horizontalInset: CGFloat = PageActionGlassMetrics.horizontalInset) -> some View {
        modifier(PageActionGlass(horizontalInset: horizontalInset))
    }
}

private struct PageActionGlass: ViewModifier {
    let horizontalInset: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false

    func body(content: Content) -> some View {
        content.padding(.horizontal, horizontalInset)
            .frame(minWidth: PageActionGlassMetrics.minimumWidth,
                   minHeight: PageActionGlassMetrics.height, maxHeight: PageActionGlassMetrics.height)
            .contentShape(.capsule)
            .background(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : .clear, in: .capsule)
            .glassEffect(reduceTransparency ? .identity : .regular.interactive(), in: .capsule)
            .overlay {
                if hovering && isEnabled {
                    Capsule().fill(.primary.opacity(0.07))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onHover { hovering = $0 }
    }
}

private struct PageActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .pageActionGlass()
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct PageRefreshButton: View {
    let title: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PageActionLabel(title: title, symbol: "arrow.clockwise", iconOnly: true)
        }
        .keyboardShortcut("r", modifiers: .command)
        .help(title)
        .accessibilityIdentifier(id)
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
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon).fixedSize()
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
    @Environment(\.mainPageHeader) private var header
    @State private var contentWidth: CGFloat = MainPageLayout.maximumWidth
    @State private var titleOrigin: CGFloat = 0
    @State private var actionWidth: CGFloat = 0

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

    private var showsPageActions: Bool {
        (Actions.self != EmptyView.self || (visibleBack == nil && back?.splitCloseID != nil))
            && visibleBack?.replacesPageActions != true
    }

    // At minimum width, AppKit can repeatedly invalidate hosted toolbar items
    // while trying to fit the title between navigation and page actions.
    private var titleInContent: Bool {
        (header?.windowWidth ?? .infinity) < 600
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if titleInContent, let header {
                titleView(header)
                    .padding(.horizontal, MainPageLayout.inset)
                    .padding(.vertical, 6)
            }
            if !filters.isEmpty {
                AppliedFilterStrip(strings: strings, filters: filters, clear: clearFilters)
                    .padding(.horizontal, MainPageLayout.inset)
                    .padding(.top, 4)
                    .padding(.bottom, 4)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .toolbar {
            if let header {
                ToolbarItem(placement: .navigation) { header.sidebar }
                ToolbarItemGroup(placement: .navigation) {
                    header.back
                    header.forward
                }
                if !titleInContent {
                    ToolbarItem(placement: .navigation) {
                        toolbarTitle(header)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                if showsPageActions {
                    ToolbarSpacer(.flexible, placement: .automatic)
                    ToolbarItem(placement: .automatic) {
                        pageActions
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
        }
    }

    private func toolbarTitle(_ header: MainPageHeader) -> some View {
        let gap: CGFloat = 7
        let leading = titleOrigin > 0 ? max(gap, header.contentLeading - titleOrigin) : gap
        // The toolbar can overflow whole items. Limit this item first so
        // compact controls stay available and the heading can truncate.
        let available = header.windowWidth - titleOrigin - leading - (showsPageActions ? actionWidth : 0)
        let width = max(32, available - 16)
        return titleView(header)
            .frame(maxWidth: width, alignment: .leading)
            .padding(.leading, leading)
            .fixedSize(horizontal: true, vertical: false)
            .background {
                ToolbarPositionReader { titleOrigin = $0 }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private func titleView(_ header: MainPageHeader) -> some View {
        HStack(spacing: 9) {
            Text(header.title)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .help(header.title)
                .contentShape(.rect)
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("page-title")
            if let visibleBack {
                Button(action: visibleBack.action) {
                    Label(visibleBack.title, systemImage: "chevron.backward").labelStyle(.iconOnly)
                }
                .buttonStyle(.glass)
                .tint(nil)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .keyboardShortcut(visibleBack.closesOnEscape ? .cancelAction : nil)
                .help(visibleBack.title)
                .accessibilityIdentifier(visibleBack.id)
            }
        }
    }

    private var pageActions: some View {
        GlassEffectContainer(spacing: 7) {
            HStack(spacing: 7) {
                actions
                if let back, visibleBack == nil, let id = back.splitCloseID {
                    Button(action: back.action) {
                        PageActionLabel(title: back.title, symbol: "xmark", iconOnly: true)
                    }
                    .tint(nil)
                    .keyboardShortcut(back.closesOnEscape ? .cancelAction : nil)
                    .help(back.title)
                    .accessibilityIdentifier(id)
                }
            }
                .fixedSize()
                .environment(\.isPageAction, true)
                .buttonStyle(PageActionButtonStyle())
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .environment(\.compactPageActions, contentWidth < MainPageLayout.compactWidth)
                .padding(.trailing, contentWidth < MainPageLayout.compactWidth ? 6 : 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionWidth = $0 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page-actions")
    }
}

private struct ToolbarPositionReader: NSViewRepresentable {
    let update: (CGFloat) -> Void

    func makeNSView(context: Context) -> PositionView { PositionView() }

    func updateNSView(_ view: PositionView, context: Context) {
        view.update = update
        view.report()
    }

    class PositionView: NSView {
        var update: ((CGFloat) -> Void)?
        private var previous: CGFloat?

        override func layout() {
            super.layout()
            report()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        func report() {
            guard window != nil else { return }
            let origin = convert(bounds.origin, to: nil).x.rounded()
            guard origin > 0, origin != previous else { return }
            previous = origin
            // Layout can run while SwiftUI is updating the hosted toolbar item.
            DispatchQueue.main.async { [weak self] in self?.update?(origin) }
        }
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
        .menuStyle(.button)
        .buttonStyle(PageActionButtonStyle())
        .menuIndicator(.hidden)
        .help(title)
        .accessibilityLabel(title)
    }
}
