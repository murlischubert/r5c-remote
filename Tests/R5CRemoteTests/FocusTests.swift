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

/// Sharp until somebody clicks.
private actor BlindCamera: CameraBackend {
    nonisolated let displayName = "Blind"
    private var frames = [FocusFrame(rect: CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1), state: .focused)]
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .liveView, .focusFrames, .touchFocus]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported(key.rawValue) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { throw CameraError.unsupported("photos") }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
    func liveViewFrame() async throws -> PixelFrame { PixelFrame(width: 60, height: 40, bgra: [UInt8](repeating: 90, count: 60 * 40 * 4)) }
    func focusFrames() async -> [FocusFrame] { frames }
    func focus(at place: CGPoint) async throws { frames = [FocusFrame(rect: CGRect(x: 0.85, y: 0.85, width: 0.1, height: 0.1), state: .area)] }
}

/// Takes its own focus series, slowly, in RAW and JPEG, and ends early if told so.
private actor StackingCamera: CameraBackend {
    nonisolated let displayName = "Stacking"
    private var table: [CameraSetting]
    private(set) var sent: [String] = []
    private(set) var releases = 0
    private var waiting: [CapturedFile] = []
    /// Does not switch focus bracketing off, for example because it is still writing.
    private var keepsOn = false
    private let refuses: Bool, endsAfter: Int, extra: Int, late: [CapturedFile], pause: Duration
    /// Gone with the connection, but the camera itself keeps its settings.
    private var isConnected = false
    /// `extra` photos more than the app knows of, and files of an earlier photo that come in between.
    init(isConnected: Bool = false, refuses: Bool = false, endsAfter: Int = .max, isOn: Bool = false, extra: Int = 0, late: [String] = [], pause: Duration = .milliseconds(5)) {
        self.isConnected = isConnected
        (self.refuses, self.endsAfter, self.extra, self.late, self.pause) = (refuses, endsAfter, extra, late.map { CapturedFile(folder: "/", name: $0) }, pause)
        table = [
            CameraSetting(key: .focusBracketing, label: "", group: "", value: isOn ? "On" : "Off", choices: ["Off", "On"]), CameraSetting(key: .focusBracketingShots, label: "", group: "", value: "5", choices: []),
            CameraSetting(key: .focusBracketingIncrement, label: "", group: "", value: "4", choices: (1...10).map(String.init)), CameraSetting(key: .shutterSpeed, label: "", group: "", value: "1/125", choices: ["1/125"]),
            CameraSetting(key: .exposureMode, label: "", group: "", value: "Manual", choices: ["Manual"]),
        ]
    }
    func value(_ key: SettingKey) -> String { table.first { $0.key == key }?.value ?? "" }
    func connect() async throws -> CameraInfo {
        isConnected = true
        return CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .focusDrive, .burst])
    }
    func refuseOff(_ refuses: Bool) { keepsOn = refuses }
    func startBurst() async throws { releases += 1 }
    func endBurst() async throws {}
    func turnOn() { table = table.map { $0.key == .focusBracketing ? $0.with(value: "On") : $0 } }
    func disconnect() async { isConnected = false }
    func settings() async throws -> [CameraSetting] { table }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        sent.append("\(key.rawValue)=\(value)")
        guard isConnected else { throw CameraError.notConnected }
        if !(refuses && key == .focusBracketing && value == "On"), !(keepsOn && key == .focusBracketing && value == "Off") { table = table.map { $0.key == key ? $0.with(value: value) : $0 } }
        return table.first { $0.key == key }!
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        releases += 1
        func files(_ number: Int) -> [CapturedFile] { ["CR3", "JPG"].map { CapturedFile(folder: "/", name: "IMG_\(releases)\(100 + number).\($0)") } }
        if value(.focusBracketing) == "On" { waiting = late + (1..<max(1, min(endsAfter, extra + (Int(value(.focusBracketingShots)) ?? 1)))).flatMap(files) }
        return CaptureResult(files: files(0), date: Date())
    }
    func newFiles(within limit: Duration) async throws -> [CapturedFile] {
        // One and a half photos at a time, so that RAW and JPEG are torn apart.
        try? await Task.sleep(for: min(limit, pause))
        defer { waiting.removeFirst(min(3, waiting.count)) }
        return Array(waiting.prefix(3))
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

@Test func theCameraTakesTheStack() async throws {
    let camera = StackingCamera(isConnected: true)
    nonisolated(unsafe) var seen: [Int] = []
    let results = try await SequenceRunner.run(CameraStackPlan(frameCount: 12, increment: 3, silence: .milliseconds(200)), on: camera) { seen.append($0.completed) }
    #expect(results.count == 12 && results.allSatisfy { $0.files.count == 2 && $0.files[0].stem == $0.files[1].stem } && Set(results.map(\.files[0].stem)).count == 12)
    #expect(seen.last == 12 && seen == seen.sorted())
    #expect(await camera.releases == 1)
    // Set up, then switched off again, or the next photo would become a series.
    #expect(await camera.sent == ["focusbracketingshots=12", "focusbracketingincrement=3", "focusbracketing=On", "focusbracketing=Off"])
    // The far end of the focus comes before the last photo.
    let short = StackingCamera(isConnected: true, endsAfter: 4)
    #expect(try await SequenceRunner.run(CameraStackPlan(frameCount: 50, increment: 10, silence: .milliseconds(100)), on: short).count == 4)
    #expect(await short.value(.focusBracketing) == "Off")
    // Somebody has changed the number at the camera a moment ago, and the JPEG of the photo before comes late. Nothing is left out.
    let more = StackingCamera(isConnected: true, extra: 7, late: ["IMG_0099.JPG"])
    nonisolated(unsafe) var files: Set<String> = []
    let all = try await SequenceRunner.run(CameraStackPlan(frameCount: 5, increment: 4, silence: .milliseconds(200)), on: more) { files.formUnion($0.last.files.map(\.name)) }
    #expect(all.count == 13 && files.count == 25 && files.contains("IMG_0099.JPG"))
    // A camera that does not take the setting gets no release at all.
    let stubborn = StackingCamera(isConnected: true, refuses: true)
    await #expect(throws: CameraError.self) { try await SequenceRunner.run(CameraStackPlan(frameCount: 5, increment: 1), on: stubborn) }
    #expect(await stubborn.releases == 0)
    for plan in [CameraStackPlan(frameCount: 1, increment: 1), CameraStackPlan(frameCount: 1000, increment: 1), CameraStackPlan(frameCount: 5, increment: 0), CameraStackPlan(frameCount: 5, increment: 11)] {
        await #expect(throws: CameraError.self) { try await SequenceRunner.run(plan, on: camera) }
    }
    #expect(await camera.releases == 1)
    // Somebody stops while the camera works: it cannot be stopped, but it is tidied up.
    let stopped = StackingCamera(isConnected: true), task = Task { try await SequenceRunner.run(CameraStackPlan(frameCount: 60, increment: 1, silence: .milliseconds(100)), on: stopped) }
    while await stopped.releases == 0 { try await Task.sleep(for: .milliseconds(2)) }
    task.cancel()
    #expect(try await task.value.count == 60)
    #expect(await stopped.value(.focusBracketing) == "Off")
}

extension WindowEvents {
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
        try await eventually("focused") { model.status != "Focusing" }
        let chart = await camera.focusPosition
        #expect(chart > before && model.focusFrames.first?.state == .focused && model.status.hasPrefix("In focus") && model.status.contains("mark it again"), "\(before) \(chart) \(model.status) \(model.focusFrames)")
        #expect(model.focusMarks.near == nil && model.focusMarks.position == 0)
        model.focus(at: CGPoint(x: 0.57, y: 0.78))
        try await eventually("nearer") { model.status != "Focusing" }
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
        try await eventually("focused") { model.status != "Focusing" }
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
        // A series of the app would become a series of series, so it switches the camera's own off for the moment.
        (model.plan.focusFrames, model.plan.settleSeconds, model.plan.returnsFocus) = (3, 0, false)
        model.startFocusStack()
        try await eventually("app stack") { !model.isSequenceRunning }
        #expect(await camera.releases == 4)
        #expect(await camera.sent == ["focusbracketing=Off", "focusbracketing=On"])
        await model.shutdown()
    }

    private func connected(_ camera: StackingCamera, _ workflow: Workflow, _ defaults: UserDefaults? = nil) async throws -> AppModel {
        let model = try AppModel(defaults: defaults ?? temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(workflow)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        return model
    }

    /// Somebody disconnects or quits in the middle of a series that nobody can stop. The camera must not begin another one with the next press on its body.
    @Test(arguments: [true, false]) func aForgottenStackIsSwitchedOff(canSwitchOff: Bool) async throws {
        let camera = StackingCamera(pause: .milliseconds(200)), defaults = try temporaryDefaults(), model = try await connected(camera, .macro, defaults)
        (model.plan.stacksInCamera, model.plan.focusFrames, model.plan.mergesFocus) = (true, 100, false)
        model.startPrimary()
        try await eventually("begun") { model.session.items.count >= 3 }
        // Busy, or the cable is pulled.
        if !canSwitchOff { await camera.refuseOff(true) }
        model.select(connection: .none)
        try await eventually("gone", within: .seconds(20)) { model.info == nil }
        await model.shutdown()
        #expect(await camera.value(.focusBracketing) == (canSwitchOff ? "Off" : "On"))
        guard !canSwitchOff else { return }
        await camera.refuseOff(false)
        // Another camera has nothing to do with it.
        let other = try AppModel(defaults: defaults)
        other.select(connection: .simulatedPhoto)
        try await eventually("other") { other.info != nil }
        await other.shutdown()
        let later = try await connected(camera, .studio, defaults)
        try await eventually("switched off") { later.setting(.focusBracketing)?.value == "Off" }
        #expect(await camera.value(.focusBracketing) == "Off")
        #expect(later.status.contains("still on"))
        // Switched on by somebody else, it is none of the app's business.
        await later.shutdown()
        await camera.turnOn()
        let last = try await connected(camera, .studio, defaults)
        try await Task.sleep(for: .milliseconds(200))
        #expect(last.setting(.focusBracketing)?.value == "On")
        await last.shutdown()
    }

    /// Focus bracketing was on in the menus already when the app takes such a series. Afterwards it is on again, and nothing is left over.
    @Test func aStackOfTheAppLeavesTheCameraAsItWas() async throws {
        let camera = StackingCamera(isOn: true), defaults = try temporaryDefaults(), model = try await connected(camera, .macro, defaults)
        (model.plan.stacksInCamera, model.plan.focusFrames, model.plan.mergesFocus) = (true, 4, false)
        model.startPrimary()
        try await eventually("done") { !model.isSequenceRunning && !model.session.items.isEmpty }
        try await eventually("on again") { model.setting(.focusBracketing)?.value == "On" }
        #expect(await camera.value(.focusBracketing) == "On")
        #expect(defaults.string(forKey: "leftStackOn") == nil)
        // A series that never begins leaves nothing over either.
        model.beginBurst()
        model.startFocusStack()
        model.endBurst()
        try await eventually("idle") { model.isIdle }
        #expect(defaults.string(forKey: "leftStackOn") == nil)
        await model.shutdown()
    }

    /// If the camera does not switch it off, every release would become a whole series. Then nothing is released at all.
    @Test(arguments: [Workflow.stopMotion, .hdr, .action]) func nothingIsReleasedIntoAStack(workflow: Workflow) async throws {
        let camera = StackingCamera(isOn: true), model = try await connected(camera, workflow)
        await camera.refuseOff(true)
        (model.plan.mergesExposures, model.plan.bracketFrames, model.plan.bracketThirds) = (false, 3, 3)
        switch workflow {
        case .hdr: model.startPrimary()
        case .action: model.beginBurst()
        default: model.capture()
        }
        try await eventually("explained") { model.isIdle && model.errorText != nil }
        #expect(model.errorText?.contains("cannot be switched off") == true)
        #expect(await camera.releases == 0)
        await model.shutdown()
    }

    /// Focus bracketing is on at the camera, but an animation needs one photo for each release, and so does every step of an exposure bracket.
    @Test(arguments: [Workflow.stopMotion, .film, .hdr]) func singleFramesStaySingle(workflow: Workflow) async throws {
        let camera = StackingCamera(isOn: true), model = try await connected(camera, workflow)
        (model.plan.mergesExposures, model.plan.bracketFrames, model.plan.bracketThirds) = (false, 3, 3)
        if workflow == .hdr { model.startPrimary() } else { model.capture() }
        try await eventually("done") { model.isIdle && !model.session.items.isEmpty || model.errorText != nil }
        if workflow == .stopMotion { #expect(model.animationFrames == 1) }
        if workflow != .hdr { #expect(Set(model.session.items.map(\.shot)).count == 1) }
        // Afterwards the camera is as it was.
        try await eventually("on again") { model.setting(.focusBracketing)?.value == "On" }
        #expect(await camera.value(.focusBracketing) == "On")
        await model.shutdown()
    }

    /// The camera was sharp before the click and finds nothing after it.
    @Test func anOldFrameIsNoAnswer() async throws {
        let camera = BlindCamera(), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(.stopMotion)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        #expect(!model.canFocusByClick)
        model.select(video: .backend)
        try await eventually("sharp") { model.focusFrames.first?.state == .focused }
        model.focus(at: CGPoint(x: 0.9, y: 0.9))
        try await eventually("answered") { model.status != "Focusing" }
        // Nobody is told a lie, and the next frame focuses as usual.
        #expect(model.status.contains("found nothing") && !model.hasFocused && model.focusesNext && model.photoExposure == .standard, "\(model.status)")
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
}
