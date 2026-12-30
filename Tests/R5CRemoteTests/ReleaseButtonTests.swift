import AppKit
import SwiftUI
import Testing
@testable import R5CRemote

extension WindowEvents {
/// Sends real mouse events to the bar with the release, because the difference between clicking and holding decides how many photos are taken.
@MainActor
@Suite(.serialized)
struct ReleaseButtonTests {
    private let model: AppModel
    private let window: NSWindow
    /// Whether the simulated finger is on the button, which is not always what the app has seen yet.
    private final class Pointer { var isDown = false }
    private let pointer = Pointer()

    init() async throws {
        _ = NSApplication.shared
        model = try AppModel(defaults: temporaryDefaults())
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 52), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TransportBar(model: model))
        window.orderBack(nil)
        PointerButton.isDown = { [pointer] in pointer.isDown }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { [model] in model.info != nil && model.isLive }
        // Let the bar show the buttons of the camera. In a busy test run, that takes longer than any fixed time.
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(50))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
    }

    /// SwiftUI keeps what a window has shown for a while. Its camera would go on and slow all later tests down.
    private func close() {
        window.close()
        model.select(connection: .none)
    }

    private func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double = 26) throws {
        pointer.isDown = type != .leftMouseUp
        window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
    }

    /// Where the two buttons are in a bar of 1200 points: in the middle, left of the one for the Mac.
    private func position(burst: Bool) -> Double { burst ? 560 : 515 }

    @Test func clickTakesOnePhoto() async throws {
        defer { close() }
        let pressed = ContinuousClock.now
        try mouse(.leftMouseDown, position(burst: false))
        try await Task.sleep(for: .milliseconds(80))
        // In a busy test run the main thread can wake this test only after the 450 ms that make a press a hold.
        // Then the button rightly shot a burst of one, so only a press that was let go in time must stay a single photo.
        let held = ContinuousClock.now - pressed
        let isClick = held < .milliseconds(400)
        if !isClick { print("clickTakesOnePhoto: held \(held) by a busy main thread") }
        if isClick { #expect(!model.isBursting) }
        try mouse(.leftMouseUp, position(burst: false))
        try await eventually("photo") { model.session.items.count == 1 && model.isIdle }
        try await Task.sleep(for: .milliseconds(600))
        // Never a second photo, however long the press was.
        #expect(model.session.items.count == 1)
        if isClick { #expect(model.session.series.isEmpty) }
    }

    /// Down and up can reach a busy app at the same time. That is a click all the same.
    @Test func aVeryShortClickIsNotLost() async throws {
        defer { close() }
        try mouse(.leftMouseDown, position(burst: false))
        try mouse(.leftMouseUp, position(burst: false))
        try await eventually("photo") { model.session.items.count == 1 && model.isIdle }
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.session.items.count == 1 && model.session.series.isEmpty)
    }

    /// A busy app may see the end of a click only after the 450 ms that make a press a hold.
    /// It stays one photo, because the button itself was up by then.
    @Test func clickLetGoWhileTheAppWasBusyStaysOnePhoto() async throws {
        defer { close() }
        try mouse(.leftMouseDown, position(burst: false))
        try await Task.sleep(for: .milliseconds(30))
        // The finger is up, but the app is busy and has not seen that yet.
        pointer.isDown = false
        usleep(600_000)
        // The timer of the button comes first, then the event.
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.isBursting)
        try mouse(.leftMouseUp, position(burst: false))
        try await eventually("photo") { model.session.items.count == 1 && model.isIdle }
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.session.items.count == 1 && model.session.series.isEmpty)
    }

    @Test func holdingTheReleaseShootsUntilItIsLetGo() async throws {
        defer { close() }
        try mouse(.leftMouseDown, position(burst: false))
        try await eventually("burst") { model.isBursting }
        try await eventually("photos") { model.burstCount >= 2 }
        try mouse(.leftMouseUp, position(burst: false))
        try await eventually("ended") { !model.isBursting && model.status.hasPrefix("Burst finished") }
        #expect(model.session.series.count == 1)
    }

    @Test func burstButtonStartsAtOnceAndEndsOutside() async throws {
        defer { close() }
        try mouse(.leftMouseDown, position(burst: true))
        try await eventually("burst") { model.isBursting }
        // The pointer may leave the button while it is held.
        try mouse(.leftMouseDragged, 700)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.isBursting)
        try mouse(.leftMouseUp, 700)
        try await eventually("ended") { !model.isBursting }
    }
}
}
