import AppKit
import SwiftUI

@MainActor
final class AppKitTableHost: ObservableObject {
    @Published private var measurement: TableMeasurement?
    // This observation survives recycling of the native table cells.
    private let scrollConfiguration = PageTableScrollConfiguration()

    func height(rowCount: Int) -> CGFloat {
        let estimated = CGFloat(rowCount * 24 + 43)
        guard let measurement, measurement.rowCount == rowCount else { return estimated }
        return max(estimated, measurement.height)
    }

    func probe(rowCount: Int) -> some View {
        PageScrollingTable(rowCount: rowCount, configuration: scrollConfiguration) { [weak self] measured in
            if self?.measurement != measured { self?.measurement = measured }
        }
    }
}

private struct TableMeasurement: Equatable {
    let rowCount: Int
    let height: CGFloat
}

// Native tables manage their own scroll indicators. Configure the inner view
// directly and provide enough height for the rows and any horizontal scroller.
private struct PageScrollingTable: NSViewRepresentable {
    let rowCount: Int
    let configuration: PageTableScrollConfiguration
    let measure: (TableMeasurement) -> Void

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.rowCount = rowCount
        view.configuration = configuration
        view.measure = measure
        view.scheduleConfiguration()
    }

    final class Marker: NSView {
        var rowCount = 0
        var configuration: PageTableScrollConfiguration?
        var measure: ((TableMeasurement) -> Void)?
        private var configurationScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleConfiguration()
        }

        override func layout() {
            super.layout()
            scheduleConfiguration()
        }

        func scheduleConfiguration() {
            guard !configurationScheduled else { return }
            configurationScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.configurationScheduled = false
                self.configureTable()
            }
        }

        private func configureTable() {
            var ancestor = superview
            while let view = ancestor, !(view is NSTableView) { ancestor = view.superview }
            guard let table = ancestor as? NSTableView, let scroll = table.enclosingScrollView else { return }
            configuration?.attach(to: scroll)
            if scroll.verticalScrollElasticity != .none { scroll.verticalScrollElasticity = .none }
            guard rowCount > 0, table.numberOfRows == rowCount else { return }

            // The native document includes bottom padding beyond the last row.
            let rowsHeight = max(table.rect(ofRow: rowCount - 1).maxY, table.bounds.height)
            let header = max(table.headerView?.frame.height ?? 0, scroll.contentInsets.top)
            let scrollerSpace = scroll.bounds.height - scroll.contentView.frame.height
            let height = ceil(rowsHeight + header + scrollerSpace + scroll.contentInsets.bottom)
            measure?(.init(rowCount: rowCount, height: height))
        }
    }
}

@MainActor
private final class PageTableScrollConfiguration {
    private weak var scrollView: NSScrollView?
    private var verticalScrollerObservation: NSKeyValueObservation?

    func attach(to scroll: NSScrollView) {
        guard scrollView !== scroll else { return }
        scrollView = scroll
        // SwiftUI enables the native scroller again when it updates the selection.
        // Undo that change in the same update so AppKit never draws the gutter.
        verticalScrollerObservation = scroll.observe(\.hasVerticalScroller, options: [.new]) { scroll, change in
            guard change.newValue == true else { return }
            // AppKit changes NSScrollView geometry on the main thread.
            MainActor.assumeIsolated { scroll.hasVerticalScroller = false }
        }
        if scroll.hasVerticalScroller { scroll.hasVerticalScroller = false }
    }
}
