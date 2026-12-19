import AVFoundation
import CameraCore
import Monitoring
import Testing
@testable import R5CRemote

/// Waits for a condition instead of a fixed time.
@MainActor
func eventually(_ what: Comment, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        try #require(ContinuousClock.now < deadline, what)
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
func temporaryDefaults() throws -> UserDefaults {
    // A path keeps the preferences in the temporary folder instead of the user's library.
    let folder = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests/\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let defaults = try #require(UserDefaults(suiteName: folder.appending(path: "preferences").path(percentEncoded: false)))
    // Never save into the real Pictures folder.
    defaults.set(folder.appending(path: "session").path(percentEncoded: false), forKey: "folder")
    return defaults
}

@MainActor
@Suite(.serialized)
struct AppModelTests {
    private let defaults: UserDefaults
    private let model: AppModel

    init() throws {
        defaults = try temporaryDefaults()
        model = try AppModel(defaults: defaults)
    }

    private func connect(_ choice: ConnectionChoice) async throws {
        model.select(connection: choice)
        try await eventually("connected with live view") { model.info != nil && model.hasPicture && model.isLive }
    }

    @Test func connectingShowsSettingsAndPicture() async throws {
        try await connect(.simulatedPhoto)
        #expect(model.info?.mode == .photo)
        #expect(model.video == .backend)
        #expect(model.setting(.aperture)?.displayValue == "f/4")
        #expect(model.imageSize == CGSize(width: 960, height: 540))
        try await eventually("scopes") { model.scopes?.waveform != nil && model.scopes?.vectorscope != nil }
        #expect(defaults.string(forKey: "connection") == "simulatedPhoto")
    }

    @Test func settingShowsValueReportedByCamera() async throws {
        try await connect(.simulatedPhoto)
        model.set(try #require(model.setting(.iso)), to: "1600")
        #expect(model.setting(.iso)?.value == "1600")
        try await eventually("ISO confirmed") { model.status == "ISO: 1600" }
        model.set(try #require(model.setting(.iso)), to: "invalid")
        try await eventually("error reported") { model.errorText != nil }
        #expect(model.setting(.iso)?.value == "1600")
    }

    @Test func rapidSwitchingEndsAtLastChoice() async throws {
        for choice in [ConnectionChoice.simulatedPhoto, .simulatedVideo, .none, .simulatedPhoto, .simulatedVideo] {
            model.select(connection: choice)
        }
        try await eventually("last choice active") { model.info?.mode == .video && model.hasPicture }
        #expect(model.connection == .simulatedVideo)
        #expect(model.errorText == nil)
        model.select(connection: .none)
        try await eventually("disconnected") { model.info == nil && !model.hasPicture }
        #expect(model.video == .none)
        #expect(model.settings.isEmpty)
    }

    @Test func recordingOnlyInVideoMode() async throws {
        try await connect(.simulatedVideo)
        model.toggleRecording()
        try await eventually("recording") { model.isRecording }
        model.toggleRecording()
        try await eventually("stopped") { !model.isRecording }
        #expect(!model.has(.stillCapture))
    }

    @Test func captureWithoutCameraDoesNotBlock() {
        model.capture()
        #expect(model.isIdle)
    }

    @Test func capturesAreListedWithExposure() async throws {
        try await connect(.simulatedPhoto)
        model.capture()
        try await eventually("copied") { model.session.items.first?.url != nil && model.isIdle }
        let item = try #require(model.session.items.first), url = try #require(item.url)
        #expect(item.detail == "ISO 400 · 1/125 · f/4")
        #expect(url.lastPathComponent == "SIM_0001.JPG")
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["SIM_0001.JPG"])
        #expect(await Thumbnails.shared.image(for: item) != nil)
    }

    @Test func photosStayOnTheCardIfWanted() async throws {
        try await connect(.simulatedPhoto)
        model.session.copiesPhotos = false
        model.capture()
        try await eventually("captured") { model.session.items.count == 1 }
        let item = try #require(model.session.items.first)
        #expect(item.state == .onCard)
        model.copyToMac(item)
        try await eventually("copied later") { model.session.items.first?.url != nil }
    }

    @Test func existingFilesAreNeverOverwritten() throws {
        let first = try model.session.destination(for: "A.CR3")
        try Data([1]).write(to: first)
        let second = try model.session.destination(for: "A.CR3")
        #expect(second.lastPathComponent == "A-2.CR3")
        #expect(first.deletingLastPathComponent() == second.deletingLastPathComponent())
    }

    @Test func freezingKeepsThePictureAndAidsStillWork() async throws {
        try await connect(.simulatedPhoto)
        try await eventually("scopes") { model.scopes != nil }
        model.toggleFreeze()
        #expect(model.viewing == .frozen)
        model.options.falseColor = true
        model.set(try #require(model.setting(.iso)), to: "51200")
        try await eventually("ISO applied") { model.setting(.iso)?.value == "51200" }
        #expect((model.scopes?.clippedPercent ?? 100) < 1)
        model.toggleFreeze()
        #expect(model.viewing == .live)
        try await eventually("live picture is overexposed") { (model.scopes?.clippedPercent ?? 0) > 50 }
    }

    @Test func photosOpenInTheViewer() async throws {
        try await connect(.simulatedPhoto)
        model.session.showsNewPhotos = true
        model.capture()
        try await eventually("photo shown") { model.imageSize == CGSize(width: 1440, height: 960) }
        #expect(model.viewing == .item(try #require(model.session.items.first).id))
        model.capture()
        try await eventually("second photo shown") { model.session.items.count == 2 && model.viewing == .item(model.session.items[0].id) }
        model.showNeighbor(1)
        try await eventually("older photo") { model.viewing == .item(model.session.items[1].id) }
        model.showNeighbor(1)
        #expect(model.viewing == .item(model.session.items[1].id))
        model.showLive()
        try await eventually("live again") { model.imageSize == CGSize(width: 960, height: 540) }
    }

    @Test func stillBecomesReference() async throws {
        try await connect(.simulatedPhoto)
        model.grabStill()
        try await eventually("still saved") { model.referenceName != nil }
        let url = try #require(model.session.items.first?.url)
        #expect(model.session.items.first?.kind == .still)
        #expect(PixelFrame.load(url, maxPixelSize: 5000)?.width == 960)
    }

    @Test func incomingPictureIsRecorded() async throws {
        try await connect(.simulatedVideo)
        try await eventually("sound") { model.audioLevels != nil }
        #expect(abs((model.audioLevels?.left ?? 0) + 20) < 0.5)
        model.toggleMacRecording()
        #expect(model.isRecordingOnMac)
        try await Task.sleep(for: .milliseconds(700))
        model.toggleMacRecording()
        try await eventually("movie saved") { model.session.items.first?.kind == .movie }
        let item = try #require(model.session.items.first)
        #expect(!model.isRecordingOnMac)
        #expect(await Thumbnails.shared.image(for: item) != nil)
        #expect(try await AVURLAsset(url: try #require(item.url)).loadTracks(withMediaType: .audio).count == 1)
    }

    @Test func disconnectingSavesTheRecording() async throws {
        try await connect(.simulatedVideo)
        model.toggleMacRecording()
        try await Task.sleep(for: .milliseconds(300))
        await model.shutdown()
        #expect(model.session.items.first?.kind == .movie)
        #expect(!model.isRecordingOnMac && model.errorText == nil)
    }

    @Test func bracketUpdatesProgress() async throws {
        try await connect(.simulatedPhoto)
        model.startBracket()
        try await eventually("finished") { !model.isSequenceRunning }
        #expect(model.status == "Exposure bracket finished: 3 frames")
        #expect(model.session.items.map(\.detail) == ["ISO 400 · 1/15 · f/4", "ISO 400 · 1/125 · f/4", "ISO 400 · 1/1000 · f/4"])
        #expect(model.setting(.shutterSpeed)?.value == "1/125")
    }

    @Test func focusStackReportsProgressAndFinishes() async throws {
        try await connect(.simulatedPhoto)
        model.stackPlan.frameCount = 3
        model.stackSettleSeconds = 0
        model.startFocusStack()
        #expect(!model.isIdle)
        try await eventually("sequence finished") { !model.isSequenceRunning }
        #expect(model.progress?.completed == 3)
        #expect(model.session.items.count == 3)
        #expect(model.status == "Focus stack finished: 3 frames")
    }

    @Test func switchingCameraStopsSequence() async throws {
        try await connect(.simulatedPhoto)
        model.startInterval()
        try await eventually("first frame") { model.progress != nil }
        model.select(connection: .simulatedVideo)
        try await eventually("new camera active") { model.info?.mode == .video }
        #expect(!model.isSequenceRunning)
        #expect(model.errorText == nil)
    }

    @Test func usbNeedsConfirmationAndIsNotRestored() async throws {
        var created = 0
        let model = try AppModel(defaults: defaults) { choice in
            created += 1
            return choice == .usbPhoto ? SimulatedCamera(mode: .photo) : nil
        }
        model.select(connection: .usbPhoto)
        #expect(model.isConfirmingUSB)
        #expect(model.connection == .none && created == 0)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        #expect(created == 1)
        #expect(model.video == .none)
        #expect(defaults.string(forKey: "connection") == "none")
    }

    @Test func lostConnectionDisconnects() async throws {
        try await connect(.simulatedPhoto)
        model.report(CameraError.connectionLost("The camera stopped responding."))
        try await eventually("disconnected") { model.info == nil && model.connection == .none }
        #expect(model.errorText == "The camera stopped responding.")
    }

    @Test func quickStepsAddUp() async throws {
        let camera = SlowCamera()
        let model = try AppModel(defaults: defaults) { _ in camera }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        for _ in 0..<4 {
            let iso = try #require(model.setting(.iso)), index = try #require(iso.choices.firstIndex(of: iso.value))
            model.set(iso, to: iso.choices[index + 1])
        }
        #expect(model.setting(.iso)?.value == "6400")
        try await eventually("confirmed") { model.status == "ISO: 6400" }
        // Values that were replaced before they could be sent are left out.
        #expect(await camera.sent == ["6400"])
        model.toggleRecording()
        model.toggleRecording()
        try await eventually("recording") { model.isRecording }
        #expect(await camera.recordings == [true])
    }

    @Test func hangingCameraDoesNotBlockSwitching() async throws {
        let hanging = SlowCamera(captureHangs: true)
        let model = try AppModel(defaults: defaults) { choice -> (any CameraBackend)? in
            if choice == .simulatedPhoto { return hanging }
            return SimulatedCamera(mode: .video)
        }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        model.capture()
        try await eventually("capturing") { model.isCapturing }
        model.select(connection: .simulatedVideo)
        try await eventually("new camera") { model.info?.mode == .video && model.isLive }
        // The old capture fails when its connection ends. That must not disturb the new camera.
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.connection == .simulatedVideo)
        #expect(model.errorText == nil)
        #expect(!model.isCapturing)
    }

    @Test func oldCopyDoesNotDisturbTheNewCamera() async throws {
        let hanging = SlowCamera(downloadHangs: true)
        let model = try AppModel(defaults: defaults) { choice -> (any CameraBackend)? in
            if choice == .simulatedPhoto { return hanging }
            return SimulatedCamera(mode: .video)
        }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        model.capture()
        try await eventually("copying") { model.waitingCopies == 1 && model.isIdle }
        model.select(connection: .simulatedVideo)
        try await eventually("new camera") { model.info?.mode == .video && model.waitingCopies == 0 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.connection == .simulatedVideo && model.errorText == nil)
    }

    @Test func failedConnectionDoesNotDisturbTheNextChoice() async throws {
        let model = try AppModel(defaults: defaults) { choice -> (any CameraBackend)? in
            if choice == .simulatedPhoto { return SlowCamera(connectFails: true) }
            return SimulatedCamera(mode: .video)
        }
        model.select(connection: .simulatedPhoto)
        try await Task.sleep(for: .milliseconds(20))
        model.select(connection: .simulatedVideo)
        try await eventually("new camera") { model.info?.mode == .video && model.isLive }
        #expect(model.connection == .simulatedVideo && model.errorText == nil)
    }

    @Test func frozenPictureStaysWhileCleanOutputIsLive() async throws {
        try await connect(.simulatedPhoto)
        model.showsCleanOutput = true
        model.toggleFreeze()
        try await Task.sleep(for: .milliseconds(150))
        let frozen = try #require(model.renderer.monitorPicture)
        model.set(try #require(model.setting(.iso)), to: "51200")
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.viewing == .frozen)
        #expect(model.renderer.monitorPicture == frozen)
    }

    @Test func quickStillsGetTheirOwnFiles() async throws {
        try await connect(.simulatedPhoto)
        for _ in 0..<3 { model.grabStill() }
        try await eventually("saved") { model.session.items.count == 3 }
        #expect(Set(model.session.items.compactMap(\.url)).count == 3)
        #expect(model.errorText == nil)
    }

    @Test func stillsUseTheCorrectedRange() async throws {
        try await connect(.simulatedPhoto)
        model.toggleFreeze()
        model.options.expandsRange = true
        try await Task.sleep(for: .milliseconds(200))
        let shown = try #require(model.renderer.monitorPicture)
        model.grabStill()
        try await eventually("saved") { model.session.items.first?.url != nil }
        let url = try #require(model.session.items.first?.url)
        let saved = try #require(PixelFrame.load(url, maxPixelSize: 4096))
        #expect(zip(saved.bgra, shown.bgra).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    @Test func quittingCanFinishCopiesAndMovies() async throws {
        try await connect(.simulatedPhoto)
        model.toggleMacRecording()
        try await Task.sleep(for: .milliseconds(200))
        for expected in 1...3 {
            model.capture()
            try await eventually("captured") { model.session.items.count { $0.kind == .photo } == expected && model.isIdle }
        }
        model.toggleMacRecording()
        await model.shutdown(finishingCopies: true)
        #expect(model.waitingCopies == 0)
        #expect(model.session.items.count == 4 && model.session.items.allSatisfy { $0.url != nil })
    }

    @Test func zoomLoadsPhotosInFullResolution() async throws {
        let url = try model.session.destination(for: "large.jpg")
        try PixelFrame(width: 5000, height: 2500, bgra: [UInt8](repeating: 90, count: 5000 * 2500 * 4)).write(to: url, as: .jpeg)
        model.session.add(.photo, name: "large.jpg", detail: "", state: .onMac(url))
        model.show(try #require(model.session.items.first))
        try await eventually("preview") { model.imageSize == CGSize(width: 4096, height: 2048) }
        model.viewer.zoom = .full
        try await eventually("full size") { model.imageSize == CGSize(width: 5000, height: 2500) }
    }

    @Test func freeSpaceOfOtherVolumes() {
        #expect(SessionStore.usableBytes(important: 0, plain: 500) == 500)
        #expect(SessionStore.usableBytes(important: 900, plain: 500) == 900)
        #expect(SessionStore.usableBytes(important: nil, plain: nil) == nil)
    }

    @Test func monitoringSetupIsRemembered() throws {
        model.options.zebra = true
        model.viewer.guide = .scope
        model.waveformMode = .luma
        model.bottomPanel = .browser
        let next = try AppModel(defaults: defaults)
        #expect(next.options == model.options)
        #expect(next.viewer == model.viewer)
        #expect(next.waveformMode == .luma)
        #expect(next.bottomPanel == .browser)
    }

    @Test func brokenLUTKeepsPreviousOne() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = folder.appending(path: "good look.cube"), bad = folder.appending(path: "bad.cube")
        try ("LUT_3D_SIZE 2\n" + String(repeating: "0 0 0\n", count: 8)).write(to: good, atomically: true, encoding: .utf8)
        try "nonsense".write(to: bad, atomically: true, encoding: .utf8)
        let second = folder.appending(path: "second.cube")
        try FileManager.default.copyItem(at: good, to: second)
        model.importLUTs([good, second, bad])
        try await eventually("bad file reported") { model.errorText != nil }
        #expect(model.luts.map(\.name) == ["good look", "second"])
        #expect(model.activeLUT?.name == "second")
        model.toggleLUT()
        try await eventually("off") { model.activeLUT == nil }
        model.toggleLUT()
        try await eventually("the last one used is back") { model.activeLUT?.name == "second" }
        model.remove(lut: try #require(model.luts.last))
        try await eventually("removed") { model.activeLUT == nil }
        #expect(model.luts.map(\.name) == ["good look"])
    }
}

/// Takes its time for every command, like a real camera.
private actor SlowCamera: CameraBackend {
    nonisolated let displayName = "Slow"
    private let captureHangs: Bool
    private let downloadHangs: Bool
    private let connectFails: Bool
    private var iso = "400"
    private(set) var sent: [String] = []
    private(set) var recordings: [Bool] = []
    private var pending: CheckedContinuation<Void, Never>?

    init(captureHangs: Bool = false, downloadHangs: Bool = false, connectFails: Bool = false) {
        self.captureHangs = captureHangs
        self.downloadHangs = downloadHangs
        self.connectFails = connectFails
    }

    func connect() async throws -> CameraInfo {
        if connectFails {
            try await Task.sleep(for: .milliseconds(100))
            throw CameraError.connectionLost("The camera stopped responding.")
        }
        return CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .movieRecording, .fileTransfer])
    }

    func download(_ file: CapturedFile, to destination: URL) async throws {
        if downloadHangs { await withCheckedContinuation { pending = $0 } }
        throw CameraError.connectionLost("The camera stopped responding.")
    }

    func disconnect() async {
        pending?.resume()
        pending = nil
    }

    func settings() async throws -> [CameraSetting] {
        [CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: iso, choices: ["400", "800", "1600", "3200", "6400", "12800"])]
    }

    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        sent.append(value)
        try await Task.sleep(for: .milliseconds(80))
        iso = value
        return try await settings()[0]
    }

    func capture() async throws -> CaptureResult {
        if captureHangs {
            await withCheckedContinuation { pending = $0 }
            throw CameraError.connectionLost("The camera stopped responding.")
        }
        return CaptureResult(files: [CapturedFile(folder: "/", name: "A.JPG")], date: Date())
    }

    func setRecording(_ recording: Bool) async throws {
        recordings.append(recording)
        try await Task.sleep(for: .milliseconds(80))
    }

    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}
