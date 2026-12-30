import AppKit
import BrowserRemote
@testable import BrowserRemoteFakes
import CameraCore
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import R5CRemote

/// A camera in VIDEO mode that is also operated by somebody standing next to it.
private actor BodyCamera: CameraBackend {
    nonisolated let displayName = "Body"
    private(set) var isRecording = false
    private(set) var commands: [String] = []
    private var iso = 800
    private var isGone = false

    func press() { isRecording.toggle() }
    func pullCable() { isGone = true }
    func connect() async throws -> CameraInfo { CameraInfo(model: "Body", mode: .video, capabilities: [.settings, .movieRecording]) }
    func disconnect() async { commands.append("disconnect") }
    func settings() async throws -> [CameraSetting] {
        [CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: "\(iso)", choices: [], isStepped: true)]
    }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.readOnly(key) }
    func step(_ key: SettingKey, up: Bool) async throws -> CameraSetting {
        iso = up ? iso * 2 : iso / 2
        return try await settings()[0]
    }
    func status() async throws -> CameraStatus? {
        if isGone { throw CameraError.connectionLost("gone") }
        return CameraStatus(recording: isRecording ? .recording : .standby, recordingText: isRecording ? "REC" : "STBY", timecode: isRecording ? "01:00:00:05" : "01:00:07:00")
    }
    func setRecording(_ recording: Bool) async throws {
        commands.append(recording ? "start" : "stop")
        isRecording = recording
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { throw CameraError.unsupported("still capture") }
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

@MainActor
@Suite(.serialized)
struct CinemaTests {
    private let camera = BodyCamera()
    private let model: AppModel

    init() throws {
        let camera = camera
        model = try AppModel(defaults: temporaryDefaults()) { $0 == .none ? nil : camera }
    }

    private func connect() async throws {
        model.select(connection: .simulatedVideo)
        try await eventually("connected") { model.info?.mode == .video && model.cameraStatus != nil }
    }

    @Test func recordingStartedOnTheBodyIsShownAndLogged() async throws {
        try await connect()
        model.takes.scene = "12A"
        await camera.press()
        try await eventually("recording shown") { model.isRecording }
        #expect(model.takes.takes.first?.scene == "12A" && model.takes.takes.first?.number == 1 && model.takes.takes.first?.end == nil)
        #expect(model.takes.takes.first?.startTimecode == "01:00:00:05" && model.takes.takes.first?.exposure == "ISO 800")
        // The button in the app now has to stop the recording, not start another one.
        model.toggleRecording()
        try await eventually("stopped") { !model.isRecording }
        #expect(await camera.commands == ["stop"])
        #expect(model.takes.takes.first?.endTimecode == "01:00:07:00" && model.takes.next == 2)
    }

    @Test func settingsWithoutListAreStepped() async throws {
        try await connect()
        model.step(try #require(model.setting(.iso)), up: true)
        try await eventually("one step up") { model.setting(.iso)?.value == "1600" }
        #expect(model.status == "ISO: 1600")
    }

    @Test func lostNetworkConnectionEndsTheTake() async throws {
        try await connect()
        await camera.press()
        try await eventually("recording shown") { model.isRecording }
        await camera.pullCable()
        try await eventually("loss reported") { model.errorText == "gone" && model.info == nil && model.cameraStatus == nil }
        // Nobody knows when the recording ended, so the app does not invent a time.
        #expect(!model.isRecording && model.takes.takes.first?.end == nil && model.takes.takes.count == 1)
    }

    @Test func reconnectingDuringATakeDoesNotCountItTwice() async throws {
        try await connect()
        await camera.press()
        try await eventually("recording shown") { model.isRecording }
        model.select(connection: .none)
        try await eventually("disconnected") { model.info == nil && !model.isRecording }
        try await connect()
        try await eventually("recording shown again") { model.isRecording }
        #expect(model.takes.takes.count == 1 && model.takes.next == 2)
        await camera.press()
        try await eventually("end seen") { model.takes.takes.first?.end != nil }
    }

    @Test func networkNeedsAnAddressAndIsNotRestored() {
        model.select(connection: .networkVideo)
        #expect(model.isConnectingNetwork && model.connection == .none)
        #expect(ConnectionChoice.networkVideo.isHardware && ConnectionChoice.networkVideo.mode == .video && ConnectionChoice.usbPhoto.mode == .photo)
    }
}

/// The whole way from the window to the camera's web server.
@MainActor
@Suite(.serialized)
struct NetworkTests {
    private let model: AppModel
    init() throws { model = try AppModel(defaults: temporaryDefaults()) }

    @Test func controlsACameraOverHTTP() async throws {
        let fake = FakeCamera(.flat), server = try await FakeServer(fake, password: "12345678")
        defer { server.stop() }
        model.connectNetwork(try #require(RemoteAccess(address: "127.0.0.1:\(server.port)", user: "Full", password: "12345678")))
        try await eventually("connected") { model.info?.mode == .video && model.timecode != nil }
        // The picture comes from HDMI, the slow live view only on request.
        #expect(model.video == .none && model.mode == .video && model.options.curve == .canonLog3)
        #expect(model.studioChecks.allSatisfy { $0.state == .fits })
        model.set(try #require(model.setting(.iso)), to: "1600")
        try await eventually("ISO confirmed") { model.status == "ISO / Gain: 1600" }
        #expect(model.studioChecks.first { $0.kind == .iso }?.state == .differs)
        model.applyChecks()
        try await eventually("standards") { model.status == "All suggestions set" && model.setting(.iso)?.value == "800" }
        model.toggleRecording()
        try await eventually("recording") { model.isRecording }
        model.select(video: .backend)
        try await eventually("live view") { model.isLive && model.imageSize?.width == 4 }
        await model.shutdown()
        #expect(fake.state.withLock { $0.session } == nil)
        #expect(!model.connectionLog.report().contains("12345678"))
    }

    /// Somebody types a wrong address, corrects it and connects again while the first attempt is still waiting.
    @Test func secondAttemptReplacesTheFirst() async throws {
        let silent = try await FakeServer(FakeCamera(.flat), password: "x", faults: .init(isSilent: true)), good = try await FakeServer(FakeCamera(.flat), password: "12345678")
        defer { silent.stop(); good.stop() }
        model.connectNetwork(try #require(RemoteAccess(address: "127.0.0.1:\(silent.port)", user: "Full", password: "12345678")))
        try await eventually("first attempt waits") { !silent.received.withLock { $0.isEmpty } }
        model.connectNetwork(try #require(RemoteAccess(address: "127.0.0.1:\(good.port)", user: "Full", password: "12345678")))
        try await eventually("second attempt wins") { model.info?.mode == .video && model.cameraStatus != nil }
        // Time for a late error of the first attempt.
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.connection == .networkVideo && model.errorText == nil && model.cameraStatus != nil)
        model.select(connection: .none)
        try await eventually("disconnected") { model.info == nil && model.cameraStatus == nil }
    }

    @Test func wrongLoginIsExplained() async throws {
        let server = try await FakeServer(FakeCamera(.flat), password: "right")
        defer { server.stop() }
        model.connectNetwork(try #require(RemoteAccess(address: "127.0.0.1:\(server.port)", user: "Full", password: "wrong")))
        try await eventually("error") { model.errorText == "The camera did not accept the user name or password." }
        #expect(model.errorTopic == .network && model.connection == .none)
    }

    @Test func canonsPageIsRecordedForTheReport() async throws {
        let fake = FakeCamera(.flat), server = try await FakeServer(fake, password: "12345678")
        defer { server.stop() }
        _ = NSApplication.shared
        model.webAccess = try #require(RemoteAccess(address: "127.0.0.1:\(server.port)", user: "Full", password: "12345678"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WebRemoteView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        try await eventually("request of the page noted") { model.connectionLog.report().contains("setprop?gcv=3200") }
        #expect(fake.state.withLock { $0.values["gcv"] } == "3200")
        let report = model.connectionLog.report()
        #expect(report.contains("Ossv") && report.contains("PAGE GET"))
        for secret in ["12345678", "SECRETNAME", "127.0.0.1"] { #expect(!report.contains(secret), "\(secret)") }
    }
}

@MainActor
@Suite(.serialized)
struct StudioTests {
    private let model: AppModel
    init() throws { model = try AppModel(defaults: temporaryDefaults()) }

    private func check(_ kind: StudioCheck.Kind) -> StudioCheck? { model.studioChecks.first { $0.kind == kind } }

    @Test func simulatorStartsWithStudioStandardsAndLogView() async throws {
        model.select(connection: .simulatedVideo)
        try await eventually("connected") { model.info?.mode == .video && model.isLive && model.activeLUT == .canonLog3 }
        #expect(model.studioChecks.count == 8 && model.studioChecks.allSatisfy { $0.state == .fits })
        #expect(model.options.curve == .canonLog3)
        // A picture of the photo side is not log.
        model.select(connection: .simulatedPhoto)
        try await eventually("photo side") { model.info?.mode == .photo && model.activeLUT == nil }
        #expect(model.options.curve == .rec709)
    }

    @Test func standardsFollowTheProjectAndAreSetInOneGo() async throws {
        model.select(connection: .simulatedVideo)
        try await eventually("connected") { model.info?.mode == .video }
        model.set(try #require(model.setting(.shutterMode)), to: "speed")
        model.set(try #require(model.setting(.whiteBalance)), to: "awb")
        try await eventually("speed mode") { model.setting(.shutterMode)?.value == "speed" && model.setting(.whiteBalance)?.value == "awb" && model.setting(.shutterSpeed)?.value == "1/50" }
        #expect(check(.shutterMode)?.state == .differs && check(.whiteBalance)?.state == .differs)
        model.project.frameRate = "24.00"
        model.project.light = .mains50
        model.project.usesHighBase = true
        model.project.kelvin = 3200
        try await eventually("project applied") { check(.baseISO)?.state == .differs && check(.iso)?.target == "3200" }
        model.applyChecks()
        try await eventually("all set") { model.status == "All suggestions set" }
        #expect(model.setting(.shutterSpeed)?.value == "172.80" && model.setting(.iso)?.value == "3200" && model.setting(.baseISO)?.value == "3200" && model.setting(.colorTemperature)?.value == "3200")
    }

    @Test func anglesAvoidFlicker() {
        func angle(_ rate: String, _ light: ShootProject.Light) -> Double { (ShootProject(frameRate: rate, light: light).shutterAngle * 10).rounded() / 10 }
        #expect(angle("24.00", .steady) == 180 && angle("25.00", .mains50) == 180 && angle("24.00", .mains50) == 172.8)
        #expect(angle("23.98", .mains60) == 143.9 && angle("29.97", .mains60) == 179.8 && angle("50.00", .mains50) == 180 && angle("59.94", .mains50) == 215.8)
    }

    @Test func unavailableAnglesDoNotBlockTheOtherValues() {
        func checks(_ angle: String) -> [StudioCheck] {
            StudioCheck.all(for: ShootProject(frameRate: "25.00", light: .mains60), settings: [
                CameraSetting(key: .shutterMode, label: "", group: "", value: "angle", choices: ["angle"]),
                CameraSetting(key: .shutterSpeed, label: "", group: "", value: angle, choices: ["180.00", "144.00", "90.00"], format: .angle),
            ])
        }
        #expect(checks("180.00").last?.changes == [.init(key: .shutterSpeed, value: "144.00")] && checks("180.00").last?.target == "150°")
        #expect(checks("144.00").last?.state == .differs && checks("144.00").last?.changes == [])
        #expect(CinemaValues.angles(frameRate: 25).contains("150.00") && CinemaValues.angles(frameRate: 24).contains("172.80"))
    }

    @Test func takesAreRecognisedAfterAnInterruption() {
        let start = Date(timeIntervalSince1970: 1_766_000_000)
        let take = Take(scene: "1", number: 1, start: start, startTimecode: "23:59:50:00", exposure: "")
        #expect(take.continues(at: start.addingTimeInterval(40), timecode: "00:00:30:12"))
        #expect(!take.continues(at: start.addingTimeInterval(40), timecode: "00:00:05:00"))
        #expect(take.continues(at: start.addingTimeInterval(40), timecode: nil) && !take.continues(at: start.addingTimeInterval(7 * 3600), timecode: nil))
    }

    @Test func rawUsesTheBaseValuesOfLog() {
        var project = ShootProject(curve: .wideDR)
        #expect(project.baseISO == 400 && ShootProject(curve: .rec709, space: .bt709).baseISO == 160)
        project.format = "RAW LT"
        #expect(project.baseISO == 800)
        project.usesHighBase = true
        #expect(project.baseISO == 3200)
    }

    @Test func cameraReportIsAProperTable() throws {
        let log = model.takes, start = Date(timeIntervalSince1970: 1_766_000_000)
        log.scene = "=1+1"
        log.begin(ShootProject(production: "Test", frameRate: "25.00"), timecode: "01:00:00:00", exposure: "ISO 800 · 180°", at: start)
        log.end(timecode: "01:00:12:05", at: start.addingTimeInterval(12.2))
        var take = try #require(log.takes.first)
        take.note = "Boom \"in frame\", again"
        take.isGood = true
        log.update(take)
        log.scene = "2"
        log.begin(ShootProject(production: "Test", frameRate: "50.00"), timecode: nil, exposure: "", at: start.addingTimeInterval(60))
        #expect(log.takes.map(\.number) == [1, 1])
        let lines = log.report().components(separatedBy: "\r\n")
        // Every take keeps the project it was recorded with.
        #expect(lines[1].contains("\"25.00\"") && lines[2].contains("\"50.00\""))
        #expect(lines.count == 4 && lines[0].hasPrefix("\"Production\",\"Camera\",\"Date\""))
        #expect(lines[1].contains("\"'=1+1\",\"1\",\"yes\",\"01:00:00:00\",\"01:00:12:05\",\"12\"") && lines[1].contains("\"Boom \"\"in frame\"\", again\""))
        // Correcting a scene does not start the count again.
        log.scene = "2A"
        #expect(log.next == 1)
        log.scene = "2"
        #expect(log.next == 2)
        log.removeAll()
        #expect(log.takes.isEmpty && log.next == 1)
    }
}
