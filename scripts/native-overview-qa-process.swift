#!/usr/bin/swift
import AppKit
import Darwin
import Foundation

let qaID = "com.mnemosynelab.nestworth.qa"
let ownerKey = "NESTWORTHUI_QA_RUN_OWNER"
let args = Array(CommandLine.arguments.dropFirst())
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("QA harness: " + message + "\n").utf8))
    exit(1)
}

// Hold this user's lock across exec, including builds and hosted XCTest.
// Both manual fixture launches and test suites enter through this lock.
if args.first == "lock", args.count >= 2 {
    let fd = open("/tmp/\(qaID)-\(getuid()).lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { fail("another QA launch or test suite holds the lock") }
    setenv(ownerKey, UUID().uuidString, 1)
    let command = args.dropFirst().map { strdup($0) } + [nil]
    command.withUnsafeBufferPointer { _ = execv(args[1], $0.baseAddress!) }
    fail("could not execute \(args[1])")
}

guard args.count >= 2, let owner = ProcessInfo.processInfo.environment[ownerKey],
      UUID(uuidString: owner) != nil else { fail("missing operation, QA app or run owner") }
let app = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath().standardizedFileURL
guard let bundle = Bundle(url: app), bundle.bundleIdentifier == qaID,
      let binary = bundle.executableURL?.resolvingSymlinksInPath() else { fail("unexpected QA bundle at \(app.path)") }

// Inspect only this QA executable. The argv token identifies Launch Services
// launches; TEST_RUNNER_ supplies the equivalent environment to hosted XCTest.
func owned(_ process: NSRunningApplication) -> Bool {
    guard process.bundleIdentifier == qaID,
          process.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == app.path,
          process.executableURL?.resolvingSymlinksInPath().path == binary.path else { return false }
    var query: [Int32] = [CTL_KERN, KERN_PROCARGS2, process.processIdentifier]
    var size = 0
    guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > 4 else { return false }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctl(&query, 3, &bytes, &size, nil, 0) == 0 else { return false }
    let fields = bytes[4..<size].split(separator: 0)
    return fields.contains { $0.elementsEqual(("--nestworth-qa-owner=" + owner).utf8)
                          || $0.elementsEqual((ownerKey + "=" + owner).utf8) }
}
func instances() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: qaID).filter { !$0.isTerminated }
}
func idle() {
    let pids = instances().map(\.processIdentifier)
    guard pids.isEmpty else { fail("QA already running, PID(s) \(pids); leaving them untouched") }
}
// The receipt records an already verified PID for reporting only. Cleanup
// always verifies live process identity again before requesting termination.
let receipt = ProcessInfo.processInfo.environment["TEST_RUNNER_NATIVE_OVERVIEW_QA_RUN"].map {
    URL(fileURLWithPath: $0).appendingPathComponent("results/.qa-owner-" + owner)
}
switch args[0] {
case "idle":
    idle()
case "launch":
    idle()
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    command.arguments = [app.path] + args.dropFirst(2) + ["--args", "--nestworth-qa-owner=" + owner]
    try command.run()
    command.waitUntilExit()
    guard command.terminationStatus == 0 else { fail("Launch Services returned \(command.terminationStatus)") }
    let deadline = Date().addingTimeInterval(8)
    var launched: NSRunningApplication?
    repeat {
        let candidates = instances()
        guard candidates.count <= 1 else { fail("multiple QA instances appeared during launch") }
        if let candidate = candidates.first, owned(candidate) {
            launched = candidate
            break
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    } while Date() < deadline
    guard let launched else { fail("could not verify the expected QA bundle path and run token after launch") }
    if let receipt {
        try String(launched.processIdentifier).write(to: receipt, atomically: true, encoding: .utf8)
    }
    print("QA launch verified: PID \(launched.processIdentifier), bundle \(app.path)")
case "clean":
    var requested = Set<pid_t>()
    var remaining: [NSRunningApplication] = []
    let start = Date()
    let deadline = start.addingTimeInterval(8)
    var idleSince: Date?
    repeat {
        remaining = instances()
        if remaining.isEmpty {
            // Allow a just-requested Launch Services/XCTest launch to register.
            idleSince = idleSince ?? Date()
            if Date().timeIntervalSince(idleSince!) >= 0.5 { break }
        } else {
            idleSince = nil
        }
        for process in remaining where owned(process) {
            let pid = process.processIdentifier
            if Date().timeIntervalSince(start) >= 4 {
                if process.forceTerminate() { requested.insert(pid) }
            } else if !requested.contains(pid), process.terminate() {
                requested.insert(pid)
            }
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    } while Date() < deadline
    remaining = instances()
    let remainingPIDs = Set(remaining.map(\.processIdentifier))
    var observed = requested
    if let receipt, let text = try? String(contentsOf: receipt, encoding: .utf8), let pid = pid_t(text) {
        observed.insert(pid)
        if !remainingPIDs.contains(pid) { try FileManager.default.removeItem(at: receipt) }
    }
    let closed = observed.subtracting(remainingPIDs).sorted()
    print("QA teardown: closed \(closed.count) PID(s) \(closed), remaining \(remaining.count) \(remainingPIDs.sorted())")
    guard remaining.isEmpty else { fail("QA did not reach idle; unowned processes were preserved") }
default: fail("unknown operation")
}
