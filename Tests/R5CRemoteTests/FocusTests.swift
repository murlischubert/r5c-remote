import AppKit
@testable import CameraCore
import Foundation
import Merging
import SwiftUI
import Testing
@testable import R5CRemote

@Test func focusFramesAreRead() {
    let sensor = CGSize(width: 6000, height: 4000)
    // As an EOS R50 lists them: an eye in focus, a tracked subject after its area, a zone that does nothing.
    let frames = FocusFrame.list("3000,2000,600,400,17,3;0,0,6000,4000,32,1;600,400,300,200,20,1;10,10,10,10,0,1", sensor: sensor)
    #expect(frames.map(\.state) == [.focused, .area, .tracked] && abs(frames[0].rect.midX - 0.55) < 0.0001 && abs(frames[0].rect.height - 0.1) < 0.0001)
    // An EOS R lists all its zones. Only those that found something are worth a frame.
    let zones = (0..<143).map { "\($0 * 40),0,40,40,\($0 == 5 ? 17 : 16),1" }.joined(separator: ";")
    #expect(FocusFrame.list(zones, sensor: sensor).map(\.state) == [.focused])
    // Beyond the edge, without a size, half a line, nothing at all.
    #expect(FocusFrame.list("5900,3900,600,400,1,1", sensor: sensor).first?.rect.maxX == 1)
    for text in ["", "0,0,0,0", "1,2", "x,y,z,1,1", "7000,5000,10,10,1,1", ";;"] { #expect(FocusFrame.list(text, sensor: sensor).isEmpty, "\(text)") }
    #expect(FocusFrame.list("1,1,1,1,1,1", sensor: .zero).isEmpty)
    #expect(EOSModel.sensor("Canon EOS R5 C") == CGSize(width: 8192, height: 5464) && EOSModel.sensor("Canon EOS 5Rm2") == EOSModel.sensor("Canon EOS R5 C") && EOSModel.sensor("Canon EOS 90D") == nil)
}

/// Takes its own focus series, slowly, in RAW and JPEG, and ends early if told so.
private actor StackingCamera: CameraBackend {
    nonisolated let displayName = "Stacking"
    private var table: [CameraSetting]
    private(set) var sent: [String] = []
    private(set) var releases = 0
    private var waiting: [CapturedFile] = []
    private let refuses: Bool, endsAfter: Int
    init(refuses: Bool = false, endsAfter: Int = .max, isOn: Bool = false) {
        (self.refuses, self.endsAfter) = (refuses, endsAfter)
        table = [
            CameraSetting(key: .focusBracketing, label: "", group: "", value: isOn ? "On" : "Off", choices: ["Off", "On"]), CameraSetting(key: .focusBracketingShots, label: "", group: "", value: "5", choices: []),
            CameraSetting(key: .focusBracketingIncrement, label: "", group: "", value: "4", choices: (1...10).map(String.init)), CameraSetting(key: .shutterSpeed, label: "", group: "", value: "1/125", choices: ["1/125"]),
            CameraSetting(key: .exposureMode, label: "", group: "", value: "Manual", choices: ["Manual"]),
        ]
    }
    func value(_ key: SettingKey) -> String { table.first { $0.key == key }?.value ?? "" }
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .focusDrive, .burst]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { table }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        sent.append("\(key.rawValue)=\(value)")
        if !(refuses && key == .focusBracketing && value == "On") { table = table.map { $0.key == key ? $0.with(value: value) : $0 } }
        return table.first { $0.key == key }!
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        releases += 1
        func files(_ number: Int) -> [CapturedFile] { ["CR3", "JPG"].map { CapturedFile(folder: "/", name: "IMG_\(releases)\(100 + number).\($0)") } }
        if value(.focusBracketing) == "On" { waiting = (1..<max(1, min(endsAfter, Int(value(.focusBracketingShots)) ?? 1))).flatMap(files) }
        return CaptureResult(files: files(0), date: Date())
    }
    func newFiles(within limit: Duration) async throws -> [CapturedFile] {
        // One and a half photos at a time, so that RAW and JPEG are torn apart.
        try? await Task.sleep(for: min(limit, .milliseconds(5)))
        defer { waiting.removeFirst(min(3, waiting.count)) }
        return Array(waiting.prefix(3))
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

@Test func theCameraTakesTheStack() async throws {
    let camera = StackingCamera()
    nonisolated(unsafe) var seen: [Int] = []
    let results = try await SequenceRunner.run(CameraStackPlan(frameCount: 12, increment: 3, silence: .milliseconds(200)), on: camera) { seen.append($0.completed) }
    #expect(results.count == 12 && results.allSatisfy { $0.files.count == 2 && $0.files[0].stem == $0.files[1].stem } && Set(results.map(\.files[0].stem)).count == 12)
    #expect(seen.last == 12 && seen == seen.sorted())
    #expect(await camera.releases == 1)
    // Set up, then switched off again, or the next photo would become a series.
    #expect(await camera.sent == ["focusbracketingshots=12", "focusbracketingincrement=3", "focusbracketing=On", "focusbracketing=Off"])
    // The far end of the focus comes before the last photo.
    let short = StackingCamera(endsAfter: 4)
    #expect(try await SequenceRunner.run(CameraStackPlan(frameCount: 50, increment: 10, silence: .milliseconds(100)), on: short).count == 4)
    #expect(await short.value(.focusBracketing) == "Off")
    // A camera that does not take the setting gets no release at all.
    let stubborn = StackingCamera(refuses: true)
    await #expect(throws: CameraError.self) { try await SequenceRunner.run(CameraStackPlan(frameCount: 5, increment: 1), on: stubborn) }
    #expect(await stubborn.releases == 0)
    for plan in [CameraStackPlan(frameCount: 1, increment: 1), CameraStackPlan(frameCount: 1000, increment: 1), CameraStackPlan(frameCount: 5, increment: 0), CameraStackPlan(frameCount: 5, increment: 11)] {
        await #expect(throws: CameraError.self) { try await SequenceRunner.run(plan, on: camera) }
    }
    #expect(await camera.releases == 1)
    // Somebody stops while the camera works: it cannot be stopped, but it is tidied up.
    let stopped = StackingCamera(), task = Task { try await SequenceRunner.run(CameraStackPlan(frameCount: 60, increment: 1, silence: .milliseconds(100)), on: stopped) }
    while await stopped.releases == 0 { try await Task.sleep(for: .milliseconds(2)) }
    task.cancel()
    #expect(try await task.value.count == 60)
    #expect(await stopped.value(.focusBracketing) == "Off")
}

@MainActor
@Suite(.serialized)
struct FocusTests {
    private func simulated(_ workflow: Workflow) async throws -> (AppModel, SimulatedCamera) {
        let camera = SimulatedCamera(mode: .photo, captureDuration: .milliseconds(10)), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(workflow)
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.isLive && !model.focusFrames.isEmpty }
        return (model, camera)
    }

    @Test func aClickMovesTheFocus() async throws {
        let (model, camera) = try await simulated(.studio)
        #expect(model.focusFrames.map(\.state) == [.area] && model.isAvailable(.focus))
        model.markFocus(.near)
        let before = await camera.focusPosition
        // The chart at the back, then the small ball in front.
        model.focus(at: CGPoint(x: 0.72, y: 0.38))
        #expect(model.focusTarget != nil)
        try await eventually("focused") { model.focusTarget == nil }
        let chart = await camera.focusPosition
        #expect(chart > before && model.focusFrames.first?.state == .focused && model.status.hasPrefix("In focus") && model.status.contains("mark it again"), "\(before) \(chart) \(model.status) \(model.focusFrames)")
        #expect(model.focusMarks.near == nil && model.focusMarks.position == 0)
        model.focus(at: CGPoint(x: 0.57, y: 0.78))
        try await eventually("nearer") { model.focusTarget == nil }
        #expect(await camera.focusPosition < chart)
        // Frozen or while something runs, a click does nothing.
        model.toggleFreeze()
        #expect(!model.canFocusByClick)
        await model.shutdown()
    }

    /// One click cannot measure and focus.
    @Test func focusPointAndSpotMeterTakeTurns() async throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.toggleSpot()
        model.focusesByClick = true
        #expect(model.spot == nil)
        model.toggleSpot()
        #expect(!model.focusesByClick && model.spot != nil)
        #expect(!model.isAvailable(.focus) && !Workflow.monitor.aids.contains(.focus) && Workflow.photo.filter { $0 != .night }.allSatisfy { $0.aids.contains(.focus) } && !Workflow.video.contains { $0.aids.contains(.focus) })
    }

    /// After a click, an animation does not focus again, because the focus is where somebody wants it.
    @Test func anAnimationKeepsTheClickedFocus() async throws {
        let (model, _) = try await simulated(.stopMotion)
        #expect(!model.hasFocused)
        model.focus(at: CGPoint(x: 0.35, y: 0.5))
        try await eventually("focused") { model.focusTarget == nil }
        #expect(model.hasFocused && !model.focusesNext && model.photoExposure == .keepingFocus)
        await model.shutdown()
    }

    @Test func theCameraStacksInTheMacroJob() async throws {
        let (model, camera) = try await simulated(.macro)
        #expect(model.canStackInCamera && !model.stacksInCamera)
        model.plan.stacksInCamera = true
        (model.plan.focusFrames, model.plan.focusIncrement, model.plan.mergesFocus) = (6, 2, false)
        // Nothing has to be marked, and focus moves over USB are not needed.
        #expect(model.primary == .stack && model.primaryProblem == nil)
        model.startPrimary()
        try await eventually("stacked") { !model.isSequenceRunning && model.waitingCopies == 0 && model.session.items.count == 6 }
        let series = try #require(model.session.items.first?.series)
        #expect(model.session.series[series]?.kind == .focus && model.session.shots(of: series).count == 6 && model.status.contains("6 frames"))
        #expect(try await camera.settings().first { $0.key == .focusBracketing }?.value == "Off")
        // A number the camera does not have, or BULB, is explained before anything happens.
        model.plan.focusFrames = 1000
        #expect(model.primaryProblem?.contains("999") == true)
        await model.shutdown()
    }

    /// Switched on in the menus of the camera, every release becomes a series, and its photos stay together.
    @Test func aStackSetOnTheCameraStaysTogether() async throws {
        let camera = StackingCamera(isOn: true), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(.everything)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        #expect(model.isStackSetOnCamera)
        model.capture()
        try await eventually("series", within: .seconds(20)) { !model.isSequenceRunning && !model.session.items.isEmpty }
        #expect(model.session.items.count == 10 && Set(model.session.items.map(\.shot)).count == 5 && Set(model.session.items.map(\.series)).count == 1)
        #expect(await camera.value(.focusBracketing) == "On")
        // A series of the app would become a series of series, so it switches the camera's own off.
        (model.plan.focusFrames, model.plan.settleSeconds, model.plan.returnsFocus) = (3, 0, false)
        model.startFocusStack()
        try await eventually("app stack") { !model.isSequenceRunning }
        #expect(await camera.value(.focusBracketing) == "Off")
        #expect(await camera.releases == 4)
        await model.shutdown()
    }

    /// The overlay turns with the picture, and a click lands where the eye sees it.
    @Test(arguments: [(false, false), (true, false), (false, true)]) func clicksLandWhereTheyAreSeen(mirrored: Bool, upsideDown: Bool) async throws {
        _ = NSApplication.shared
        let (model, _) = try await simulated(.studio)
        (model.viewer.mirrored, model.viewer.upsideDown, model.focusesByClick) = (mirrored, upsideDown, true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ViewerPane(model: model))
        window.orderBack(nil)
        defer { window.close(); model.select(connection: .none) }
        try await Task.sleep(for: .milliseconds(400))
        // A quarter from the left, a fifth from the top. AppKit counts from the bottom.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 240, y: 540 - 108), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                             eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
            // Somebody aims for longer than SwiftUI waits for a tap.
            try await Task.sleep(for: .milliseconds(mirrored ? 1300 : 40))
        }
        try await eventually("clicked", within: .seconds(5)) { model.focusFrames.first?.state == .focused }
        let place = try #require(model.focusFrames.first?.rect)
        #expect(abs(place.midX - (mirrored ? 0.75 : 0.25)) < 0.01 && abs(place.midY - (upsideDown ? 0.8 : 0.2)) < 0.01, "\(place)")
        // The spot meter goes to the same place, also after a long press, and follows when it is dragged.
        model.toggleSpot()
        try await Task.sleep(for: .milliseconds(200))
        func send(_ type: NSEvent.EventType, _ x: Double, _ y: Double) throws {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 540 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        try send(.leftMouseDown, 240, 108)
        try await Task.sleep(for: .milliseconds(mirrored ? 1300 : 40))
        try send(.leftMouseUp, 240, 108)
        try await eventually("spot", within: .seconds(5)) { model.spot.map { abs($0.x - (mirrored ? 0.75 : 0.25)) < 0.01 && abs($0.y - (upsideDown ? 0.8 : 0.2)) < 0.01 } == true }
        try send(.leftMouseDown, 240, 108)
        for x in stride(from: 260.0, through: 480, by: 44) { try send(.leftMouseDragged, x, 270); try await Task.sleep(for: .milliseconds(15)) }
        try send(.leftMouseDragged, 480, 270)
        try send(.leftMouseUp, 480, 270)
        try await eventually("dragged", within: .seconds(5)) { model.spot.map { abs($0.x - 0.5) < 0.01 && abs($0.y - 0.5) < 0.01 } == true }
    }
}
