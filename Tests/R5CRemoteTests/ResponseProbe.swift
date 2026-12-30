import AppKit
import CameraCore
import Darwin
import Monitoring
import SwiftUI
import Testing
@testable import R5CRemote

/// How quickly the window answers, and how busy it is by itself. With nothing else running:
/// R5C_RESPONSE=1 swift test -c release -Xswiftc -enable-testing --filter responseProbe
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_RESPONSE"] != nil))
func responseProbe() async throws {
    _ = NSApplication.shared
    /// Seconds that the main thread has worked so far.
    func work() -> Double {
        var info = thread_basic_info(), count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let thread = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, thread) }
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) } }
        return Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1e6
    }
    let model = try AppModel(defaults: temporaryDefaults())
    model.begin(.interview)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: ContentView(model: model))
    window.orderBack(nil)
    try await Task.sleep(for: .seconds(1))

    /// The middle of nine clicks, until the window is laid out again.
    func click(_ name: String, _ change: () -> Void) async throws {
        var all: [Double] = []
        for _ in 0..<9 {
            let start = CFAbsoluteTimeGetCurrent()
            change()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            all.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            try await Task.sleep(for: .milliseconds(80))
        }
        print(String(format: "CLICK %@: %.1f ms", name, all.sorted()[4]))
    }
    model.openStep = .measure
    try await click("vectorscope zoom") { model.measuring.enlarge() }
    try await click("skin line") { model.scopeSettings.showsSkinLine.toggle() }
    try await click("zebra") { model.options.zebra.toggle() }
    try await click("next step") { model.moveStep(model.openStep == .measure ? 1 : -1) }

    model.select(connection: .simulatedVideo)
    try await eventually("connected") { model.info != nil && model.isLive && model.scopes != nil }
    let phases: [(String, () -> Void)] = [
        ("live picture and scopes", { model.spot = nil }), ("spot meter in the guide", { model.openStep = .measure; model.spot = CGPoint(x: 0.4, y: 0.4) }),
        ("clip running", { model.spot = nil; model.openStep = .shoot; model.toggleRecording() }), ("clip running, without scopes", { model.showsScopes = false }),
    ]
    for (name, change) in phases {
        change()
        try await Task.sleep(for: .seconds(1))
        let before = work(), start = CFAbsoluteTimeGetCurrent()
        try await Task.sleep(for: .seconds(5))
        print(String(format: "LOAD %@: %.0f%% of the main thread", name, (work() - before) / (CFAbsoluteTimeGetCurrent() - start) * 100))
    }
    window.close()
    await model.shutdown()
}
