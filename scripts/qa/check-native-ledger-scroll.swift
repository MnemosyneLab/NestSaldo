import AppKit
import ApplicationServices

struct ScrollCheckFailure: Error, CustomStringConvertible {
    let description: String
}

func value<T>(_ element: AXUIElement, _ key: String) -> T? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &raw) == .success else { return nil }
    return raw as? T
}
func id(_ element: AXUIElement) -> String { value(element, kAXIdentifierAttribute) ?? "" }
func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) ?? [] }
func frame(_ element: AXUIElement) -> CGRect {
    var point = CGPoint.zero
    var size = CGSize.zero
    if let raw: AnyObject = value(element, kAXPositionAttribute), CFGetTypeID(raw) == AXValueGetTypeID() {
        AXValueGetValue(raw as! AXValue, .cgPoint, &point)
    }
    if let raw: AnyObject = value(element, kAXSizeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() {
        AXValueGetValue(raw as! AXValue, .cgSize, &size)
    }
    return CGRect(origin: point, size: size)
}
func wait<T>(_ name: String, _ locate: () -> T?) throws -> T {
    let deadline = Date().addingTimeInterval(8)
    repeat {
        if let item = locate() { return item }
        Thread.sleep(forTimeInterval: 0.12)
    } while Date() < deadline
    throw ScrollCheckFailure(description: "Timed out waiting for " + name)
}
func descendants(_ element: AXUIElement) -> [AXUIElement] {
    [element] + children(element).flatMap(descendants)
}
func press(_ element: AXUIElement) throws {
    guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
        throw ScrollCheckFailure(description: "Could not activate " + id(element))
    }
}
func require(_ result: Bool, _ name: String) throws {
    guard result else { throw ScrollCheckFailure(description: name) }
}

setbuf(stdout, nil)
try require(AXIsProcessTrusted(), "Grant Accessibility permission to the terminal running this native QA check.")
let qaURL = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let qa = try wait("owned QA app") {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.mnemosynelab.nestsaldo.qa")
        .first { $0.bundleURL?.resolvingSymlinksInPath() == qaURL }
}
let app = AXUIElementCreateApplication(qa.processIdentifier)
let window = try wait("window") {
    (value(app, kAXWindowsAttribute) as [AXUIElement]?)?.first
}
let screen = try wait("display") { NSScreen.screens.first }
func find(_ name: String) -> AXUIElement? { descendants(window).first { id($0) == name } }
func named(_ name: String) throws -> AXUIElement { try wait(name) { find(name) } }
func activateQA() throws {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier != qa.processIdentifier else { return }
    _ = qa.activate()
    _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    _ = try wait("the QA app to become active") {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == qa.processIdentifier ? true : nil
    }
}
func sendMouse(_ type: CGEventType, _ point: CGPoint) throws {
    try activateQA()
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
}
// A floating window can cover the center even when QA is active.
func exposedPoint(in element: AXUIElement) throws -> CGPoint {
    try activateQA()
    let rect = frame(element)
    for x in [rect.midX, rect.minX + 24, rect.maxX - 36] where rect.minX...rect.maxX ~= x {
        var target: AXUIElement?
        var pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(x), Float(rect.midY), &target) == .success,
              let target, AXUIElementGetPid(target, &pid) == .success, pid == qa.processIdentifier else { continue }
        return CGPoint(x: x, y: rect.midY)
    }
    throw ScrollCheckFailure(description: "No exposed QA point in " + id(element))
}
func hover(_ element: AXUIElement) throws {
    try sendMouse(.mouseMoved, exposedPoint(in: element))
}
func click(_ element: AXUIElement) throws {
    let point = try exposedPoint(in: element)
    try sendMouse(.mouseMoved, point)
    Thread.sleep(forTimeInterval: 0.1)
    try sendMouse(.leftMouseDown, point)
    try sendMouse(.leftMouseUp, point)
}
func wheel(_ amount: Int32, in table: AXUIElement) throws {
    let point = try exposedPoint(in: table)
    try sendMouse(.mouseMoved, point)
    let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0)
    event?.location = point
    event?.post(tap: .cghidEventTap)
}
func visibleRows(_ table: AXUIElement) -> [AXUIElement] {
    let bounds = frame(table)
    return descendants(table).filter {
        guard id($0).hasPrefix("ledger-row-") else { return false }
        let rect = frame($0)
        return rect.height > 8 && rect.minY >= bounds.minY + 35 && rect.maxY <= bounds.maxY
    }.sorted { frame($0).minY < frame($1).minY }
}
struct Sample {
    let id: String
    let rowTop: CGFloat
    let value: Double
    let window: CGRect
}
func sample(_ label: String) throws -> Sample {
    let table = try named("ledger-table")
    let row = try wait("visible row") { visibleRows(table).first }
    let scroller: AXUIElement? = value(table, kAXVerticalScrollBarAttribute)
    let position: NSNumber? = scroller.flatMap { value($0, kAXValueAttribute) }
    let top = frame(row).minY - frame(table).minY
    print("\(label): first=\(id(row).suffix(12)) relativeY=\(top) scroll=\(position?.doubleValue ?? -1) window=\(frame(window))")
    try require(position != nil, "The ledger must have a visible legacy scroller for this check.")
    return Sample(id: id(row), rowTop: top, value: position?.doubleValue ?? -1, window: frame(window))
}
func resize() throws {
    var size = CGSize(width: 1442, height: 867)
    // AX uses top-left coordinates. Keep the exact test size clear of the Dock.
    let visible = screen.visibleFrame
    try require(visible.width >= size.width && visible.height >= size.height, "The test window must fit on the display.")
    var point = CGPoint(x: floor(visible.midX - size.width / 2),
                        y: floor(screen.frame.maxY - visible.midY - size.height / 2))
    _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &point)!)
    _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &point)!)
    _ = try wait("exact frame") { frame(window).size == size && frame(window).origin == point ? true : nil }
}

func checkHeader(_ table: AXUIElement) throws {
    let header = frame(try named("ledger-list-columns"))
    let row = frame(try wait("visible row") { visibleRows(table).first })
    let left = header.minX - row.minX
    let right = row.maxX - header.maxX
    try require(left > 0 && abs(left - right) <= 1, "Fixed header and rows must reserve the same scrollbar gutter.")
}

try activateQA()
try resize()
try press(named("sidebar-transactions"))
let initialTable = try named("ledger-table")
try checkHeader(initialTable)
if frame(initialTable).minX - frame(window).minX < 200 { try press(named("sidebar-toggle")) }
_ = try wait("expanded sidebar") {
    find("ledger-table").flatMap { frame($0).minX - frame(window).minX >= 250 ? true : nil }
}
let initial = try sample("initial")
for _ in 0..<2 {
    try press(named("ledger-load-older"))
    Thread.sleep(forTimeInterval: 0.4)
}
let table = try named("ledger-table")
for _ in 0..<17 {
    try wheel(-310, in: table)
    Thread.sleep(forTimeInterval: 0.12)
}
Thread.sleep(forTimeInterval: 0.4)
let scrolled = try sample("pre click")
try require(initial.id != scrolled.id, "real scroll moved list")
let selected = try wait("middle record") { visibleRows(table).dropFirst(3).first }
try click(selected)
_ = try named("ledger-record-details")
let clicked = try sample("after click")
let selectedRow = try named(id(selected))
try require(frame(selectedRow).intersects(frame(table)), "The selected transaction is visible after opening detail.")
let pane = try named("ledger-detail-pane")
let header = try named("ledger-list-columns")
try require(frame(selectedRow).maxX < frame(pane).minX && frame(header).maxX < frame(pane).minX,
            "The row and header fit inside the list pane.")
Thread.sleep(forTimeInterval: 0.6)
let beforeHover = try sample("before hover")
try checkHeader(table)
var observedJump = false
let anchor = try named(beforeHover.id)
let beforeY = frame(anchor).minY
for button in ["overview", "accounts", "investments", "reviews", "transactions", "wealthReports", "assetHistory", "analysis", "directory", "maintenance", "settings", "overview", "transactions"] {
    try hover(try named("sidebar-" + button))
    Thread.sleep(forTimeInterval: 0.36)
    let next = try sample("hover " + button)
    try require(next.window == beforeHover.window, "The window changed during the hover check.")
    let anchorDelta = frame(anchor).minY - beforeY
    print("  anchor delta: \(anchorDelta) pt")
    if next.id != beforeHover.id || abs(next.rowTop - beforeHover.rowTop) > 2 || abs(anchorDelta) > 2
        || abs(next.value - beforeHover.value) > 0.002 {
        observedJump = true
    }
}
print("Click moved first row: \(clicked.id != scrolled.id). Hover moved visible geometry: \(observedJump).")
if observedJump {
    fputs("Pointer-only sidebar hover moved the ledger viewport.\n", stderr)
    exit(1)
}

try press(named("sidebar-accounts"))
_ = try named("accounts-list")
try press(named("sidebar-transactions"))
_ = try named("ledger-record-details")
let returnedTable = try named("ledger-table")
let returnedAnchor = try named(beforeHover.id)
try require(frame(returnedTable).intersects(frame(returnedAnchor)), "Returning to Ledger Activity lost the visible records.")
let returned = try sample("returned from accounts")
try checkHeader(returnedTable)

try wheel(-600, in: returnedTable)
Thread.sleep(forTimeInterval: 0.45)
let continued = try sample("continued user scroll")
try require(continued.id != returned.id, "The list no longer responds to the scroll wheel.")
try press(named("ledger-detail-close"))
_ = try wait("detail to close") { find("ledger-detail-pane") == nil ? true : nil }
_ = try sample("closed detail")

try press(named("sidebar-overview"))
let recent = try wait("Overview activity") {
    descendants(window).first { id($0).hasPrefix("overview-recent-activity-") }
}
let linkedID = "ledger-row-" + id(recent).dropFirst("overview-recent-activity-".count)
try press(recent)
_ = try named("ledger-record-details")
let linkedRow = try named(linkedID)
try require(frame(linkedRow).intersects(frame(try named("ledger-table"))), "The Overview deep link lost its transaction row.")
print("Overview deep link showed its transaction and detail.")
