import Foundation
import Testing
@testable import CameraCore

private func connected(_ mode: CameraMode = .photo) async throws -> SimulatedCamera {
    let camera = SimulatedCamera(mode: mode, captureDuration: .zero)
    _ = try await camera.connect()
    return camera
}

@Test func rejectsCommandsWithoutConnection() async {
    let camera = SimulatedCamera(mode: .photo)
    await #expect(throws: CameraError.notConnected) { try await camera.capture() }
    await #expect(throws: CameraError.notConnected) { try await camera.settings() }
}

@Test func settingIsReadBack() async throws {
    let camera = try await connected()
    #expect(try await camera.set(.iso, to: "1600").value == "1600")
    #expect(try await camera.settings().first { $0.key == .iso }?.value == "1600")
}

@Test func rejectsInvalidAndReadOnlyValues() async throws {
    let camera = try await connected()
    await #expect(throws: CameraError.invalidValue(.iso, "123")) { try await camera.set(.iso, to: "123") }
    await #expect(throws: CameraError.readOnly(.battery)) { try await camera.set(.battery, to: "50%") }
}

@Test func modesExposeDifferentFunctions() async throws {
    let photo = try await connected(.photo), video = try await connected(.video)
    await #expect(throws: CameraError.unsupported("movie recording")) { try await photo.setRecording(true) }
    await #expect(throws: CameraError.unsupported("still capture")) { try await video.capture() }
    try await video.setRecording(true)
    #expect(await video.isRecording)
}

@Test func exposureChangesLiveView() async throws {
    let camera = try await connected()
    let before = try await camera.liveViewFrame()
    _ = try await camera.set(.iso, to: "100")
    let after = try await camera.liveViewFrame()
    #expect(after.bgra[0] < before.bgra[0])
}

@Test func focusStackShootsAllFramesAndReturns() async throws {
    let camera = try await connected()
    let plan = FocusStackPlan(frameCount: 5, stepSize: .medium, drivesPerFrame: 2, settle: .zero)
    #expect(try await SequenceRunner.run(plan, on: camera).count == 5)
    #expect(await camera.focusPosition == 0)
}

@Test func focusStackCanStayAtEndPosition() async throws {
    let camera = try await connected()
    let plan = FocusStackPlan(frameCount: 5, stepSize: .medium, drivesPerFrame: 2, settle: .zero, returnToStart: false)
    _ = try await SequenceRunner.run(plan, on: camera)
    #expect(await camera.focusPosition == 4 * 2 * 4)
}

@Test func cancelledFocusStackStillReturns() async throws {
    let camera = try await connected()
    let plan = FocusStackPlan(frameCount: 50, settle: .milliseconds(1))
    let task = Task {
        try await SequenceRunner.run(plan, on: camera) { progress in
            if progress.completed == 4 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await camera.focusPosition == 0)
}

@Test func intervalKeepsItsGrid() async throws {
    let camera = try await connected()
    let clock = ContinuousClock()
    let start = clock.now
    let shots = try await SequenceRunner.run(IntervalPlan(frameCount: 4, interval: .milliseconds(30)), on: camera)
    #expect(shots.count == 4)
    #expect(clock.now - start >= .milliseconds(90))
}

@Test func invalidPlansAreRejected() {
    #expect(throws: CameraError.self) { try FocusStackPlan(frameCount: 1).validate() }
    #expect(throws: CameraError.self) { try FocusStackPlan(drivesPerFrame: 0).validate() }
    #expect(throws: CameraError.self) { try IntervalPlan(interval: .zero).validate() }
}

@Test func shutterSpeedsAreParsed() {
    #expect(ShutterSpeed.seconds("1/125") == 1.0 / 125)
    #expect(ShutterSpeed.seconds("30") == 30)
    #expect(ShutterSpeed.seconds("0.5") == 0.5)
    for text in ["Auto", "Bulb", "", "1/", "1/0", "-1"] { #expect(ShutterSpeed.seconds(text) == nil) }
}

@Test func bracketShootsAroundCurrentSpeedAndRestoresIt() async throws {
    let camera = try await connected()
    let shutter = try #require(try await camera.settings().first { $0.key == .shutterSpeed })
    #expect(try BracketPlan(frameCount: 5, step: 1).values(for: shutter) == ["1/500", "1/250", "1/125", "1/60", "1/30"])
    #expect(try await SequenceRunner.run(BracketPlan(frameCount: 3, step: 2), on: camera).count == 3)
    #expect(try await camera.settings().first { $0.key == .shutterSpeed }?.value == "1/125")
}

@Test func cancelledBracketRestoresShutter() async throws {
    let camera = try await connected()
    let task = Task {
        try await SequenceRunner.run(BracketPlan(frameCount: 5, step: 1), on: camera) { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try await camera.settings().first { $0.key == .shutterSpeed }?.value == "1/125")
}

@Test func impossibleBracketsAreRejected() async throws {
    let camera = try await connected()
    let shutter = try #require(try await camera.settings().first { $0.key == .shutterSpeed })
    #expect(throws: CameraError.self) { try BracketPlan(frameCount: 9, step: 9).values(for: shutter) }
    #expect(throws: CameraError.self) { try BracketPlan(frameCount: 4).validate() }
    let auto = CameraSetting(key: .shutterSpeed, label: "", group: "", value: "Auto", choices: ["Auto", "1/125"])
    #expect(throws: CameraError.self) { try BracketPlan().values(for: auto) }
}

@Test func photosCanBeCopied() async throws {
    let camera = try await connected()
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try #require(try await camera.capture().files.first)
    try await camera.download(file, to: url)
    let picture = try #require(PixelFrame.load(url, maxPixelSize: 600))
    #expect(picture.width == 600 && picture.height == 400)
    #expect((picture.bgra.count { $0 == 0 }) < picture.bgra.count / 4)
    await #expect(throws: CameraError.self) { try await camera.download(CapturedFile(folder: "/", name: "missing.jpg"), to: url) }
}

private func brightness(_ frame: PixelFrame) -> Double { Double(frame.bgra.reduce(0) { $0 + Int($1) }) / Double(frame.bgra.count) }

/// Average difference between neighbouring pixels inside a region, as a measure of sharpness.
private func detail(_ frame: PixelFrame, x: Range<Double>, y: Range<Double>) -> Double {
    var sum = 0, count = 0
    for row in Int(Double(frame.height) * y.lowerBound)..<Int(Double(frame.height) * y.upperBound) {
        for column in Int(Double(frame.width) * x.lowerBound)..<Int(Double(frame.width) * x.upperBound) {
            let i = (row * frame.width + column) * 4 + 1
            sum += abs(Int(frame.bgra[i + 4]) - Int(frame.bgra[i]))
            count += 1
        }
    }
    return Double(sum) / Double(count)
}

@Test func studioSceneReactsLikeACamera() throws {
    let scene = StudioScene(width: 480, height: 270), normal = StudioScene.Look(focus: 13.5, iso: 100)
    var brighter = normal, far = normal, stopped = normal, noisy = normal
    brighter.gain *= 2
    far.focus = 22
    stopped.aperture = 22
    noisy.iso = 12800
    #expect(brightness(scene.frame(brighter)) > brightness(scene.frame(normal)) * 1.2)
    // The chart stands behind the sphere: sharp when focused far, or with a small aperture.
    let chart = (x: 0.53..<0.66, y: 0.34..<0.54)
    let soft = detail(scene.frame(normal), x: chart.x, y: chart.y)
    #expect(detail(scene.frame(far), x: chart.x, y: chart.y) > soft * 1.15)
    #expect(detail(scene.frame(stopped), x: chart.x, y: chart.y) > soft * 1.15)
    #expect(detail(scene.frame(noisy), x: 0.05..<0.2, y: 0.05..<0.2) > detail(scene.frame(normal), x: 0.05..<0.2, y: 0.05..<0.2) * 2)
}

// MARK: - Cameras that misbehave

/// Runs `onCapture` with the number of the photo and remembers when each one started.
private actor ScriptedCamera: CameraBackend {
    nonisolated let displayName = "Scripted"
    private let onCapture: @Sendable (Int) async throws -> Void
    private(set) var starts: [ContinuousClock.Instant] = []
    private(set) var moves = 0
    init(_ onCapture: @escaping @Sendable (Int) async throws -> Void) { self.onCapture = onCapture }

    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.stillCapture, .focusDrive]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.notConnected }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws { moves += 1 }
    func capture() async throws -> CaptureResult {
        starts.append(.now)
        try await onCapture(starts.count)
        return CaptureResult(files: [CapturedFile(folder: "/", name: "\(starts.count)")], date: Date())
    }
}

@Test func missedIntervalsAreSkippedNotMadeUpFor() async throws {
    let camera = ScriptedCamera { if $0 == 2 { try await Task.sleep(for: .milliseconds(330)) } }
    #expect(try await SequenceRunner.run(IntervalPlan(frameCount: 6, interval: .milliseconds(100)), on: camera).count == 6)
    let starts = await camera.starts
    for (a, b) in zip(starts.dropFirst(2), starts.dropFirst(3)) { #expect(b - a > .milliseconds(60)) }
}

@Test func singleFailuresDoNotEndAnInterval() async throws {
    let flaky = ScriptedCamera { if $0 == 2 { throw CameraError.deviceFailure("busy") } }
    #expect(try await SequenceRunner.run(IntervalPlan(frameCount: 5, interval: .milliseconds(5)), on: flaky).count == 4)
    let broken = ScriptedCamera { _ in throw CameraError.deviceFailure("busy") }
    await #expect(throws: CameraError.deviceFailure("busy")) { try await SequenceRunner.run(IntervalPlan(frameCount: 50, interval: .milliseconds(5)), on: broken) }
    #expect(await broken.starts.count == 3)
    let gone = ScriptedCamera { _ in throw CameraError.connectionLost("gone") }
    await #expect(throws: CameraError.connectionLost("gone")) { try await SequenceRunner.run(IntervalPlan(frameCount: 50, interval: .milliseconds(5)), on: gone) }
    #expect(await gone.starts.count == 1)
}

@Test func focusReturnCanBeSkipped() async throws {
    let camera = ScriptedCamera { _ in }, control = SequenceControl()
    control.skipReturn()
    _ = try await SequenceRunner.run(FocusStackPlan(frameCount: 4, settle: .zero), on: camera, control: control)
    #expect(await camera.moves == 3)
    #expect(throws: CameraError.self) { try FocusStackPlan(frameCount: 999, drivesPerFrame: 50).validate() }
}
