import AppKit
import SwiftUI
import Testing
@testable import R5CRemote

/// Sends real mouse events to the bar with the release, because the difference between clicking and holding decides how many photos are taken.
@MainActor
@Suite(.serialized)
struct ReleaseButtonTests {
    private let model: AppModel
    private let window: NSWindow

    init() async throws {
        _ = NSApplication.shared
        model = try AppModel(defaults: temporaryDefaults())
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 52), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TransportBar(model: model))
        window.orderBack(nil)
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { [model] in model.info != nil && model.isLive }
        // Let the bar show the buttons of the camera.
        try await Task.sleep(for: .milliseconds(200))
    }

    private func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double = 26) throws {
        window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
    }

    /// Where the two buttons are in a bar of 1000 points: in the middle, left of the one for the Mac.
    private func position(burst: Bool) -> Double { burst ? 490 : 448 }

    @Test func clickTakesOnePhoto() async throws {
        defer { window.close() }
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

    @Test func holdingTheReleaseShootsUntilItIsLetGo() async throws {
        defer { window.close() }
        try mouse(.leftMouseDown, position(burst: false))
        try await eventually("burst") { model.isBursting }
        try await eventually("photos") { model.burstCount >= 2 }
        try mouse(.leftMouseUp, position(burst: false))
        try await eventually("ended") { !model.isBursting && model.status.hasPrefix("Burst finished") }
        #expect(model.session.series.count == 1)
    }

    @Test func burstButtonStartsAtOnceAndEndsOutside() async throws {
        defer { window.close() }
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
