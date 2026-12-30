import Foundation
import os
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
    let settings = try await camera.settings()
    #expect(try BracketPlan(frameCount: 5, thirds: 3).frames(for: settings).map(\.value) == ["1/500", "1/250", "1/125", "1/60", "1/30"])
    #expect(try BracketPlan(frameCount: 3, thirds: 1).frames(for: settings).map(\.value) == ["1/160", "1/125", "1/100"])
    #expect(try BracketPlan(frameCount: 3, thirds: 7).frames(for: settings).map(\.stops) == [-7.0 / 3, 0, 7.0 / 3])
    #expect(try await SequenceRunner.run(BracketPlan(frameCount: 3, thirds: 6), on: camera).count == 3)
    #expect(try await camera.settings().first { $0.key == .shutterSpeed }?.value == "1/125")
}

/// All full-stop steps of a real camera's list, whose values are rounded in both directions.
@Test func everyShutterSpeedFindsItsNeighbours() async throws {
    let shutter = try #require(try await connected().settings().first { $0.key == .shutterSpeed })
    for value in shutter.choices.dropFirst(3).dropLast(3) {
        let frames = try BracketPlan(frameCount: 3, thirds: 3).frames(for: [shutter.with(value: value)]), index = try #require(shutter.choices.firstIndex(of: value))
        #expect(frames.map(\.value) == [shutter.choices[index + 3], value, shutter.choices[index - 3]], "\(value)")
    }
}

@Test func cancelledBracketRestoresShutter() async throws {
    let camera = try await connected()
    let task = Task {
        try await SequenceRunner.run(BracketPlan(frameCount: 5, thirds: 3), on: camera) { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try await camera.settings().first { $0.key == .shutterSpeed }?.value == "1/125")
}

@Test func impossibleBracketsAreRejected() async throws {
    let settings = try await connected().settings()
    #expect(throws: CameraError.self) { try BracketPlan(frameCount: 9, thirds: 9).frames(for: settings) }
    #expect(throws: CameraError.self) { try BracketPlan(frameCount: 4).validate() }
    let auto = CameraSetting(key: .shutterSpeed, label: "", group: "", value: "Auto", choices: ["Auto", "1/125"])
    #expect(throws: CameraError.self) { try BracketPlan().frames(for: [auto]) }
    // Auto ISO would even out the differences.
    #expect(throws: CameraError.self) { try BracketPlan().frames(for: settings.map { $0.key == .iso ? $0.with(value: "Auto") : $0 }) }
    #expect(throws: CameraError.self) { try BracketPlan().frames(for: settings.map { $0.key == .exposureMode ? $0.with(value: "Bulb") : $0 }) }
}

/// In Av, Tv and P the camera would make up for another shutter speed.
@Test func automaticModesBracketWithCompensation() throws {
    let compensation = CameraSetting(key: .exposureCompensation, label: "", group: "", value: "0.3", choices: ["-3", "-2.6", "-2.3", "-2", "-1.6", "-1.3", "-1", "-0.6", "-0.3", "0", "0.3", "0.6", "1", "1.3", "1.6", "2", "2.3", "2.6", "3"])
    let mode = CameraSetting(key: .exposureMode, label: "", group: "", value: "AV", choices: ["AV", "Manual"])
    let frames = try BracketPlan(frameCount: 5, thirds: 3).frames(for: [mode, compensation])
    #expect(frames.map(\.value) == ["-1.6", "-0.6", "0.3", "1.3", "2.3"])
    #expect(frames.allSatisfy { $0.key == .exposureCompensation })
    #expect(throws: CameraError.self) { try BracketPlan(frameCount: 5, thirds: 6).frames(for: [mode, compensation]) }
    #expect(throws: CameraError.self) { try BracketPlan().frames(for: [mode]) }
}

@Test func focusRangeIsSpreadOverAllFrames() async throws {
    let plan = FocusStackPlan(frameCount: 5, range: 10, approach: 3, settle: .zero)
    #expect((0..<5).map(plan.position(of:)) == [0, 3, 5, 8, 10])
    let camera = try await connected(), positions = OSAllocatedUnfairLock(initialState: [Int]())
    for _ in 0..<3 { try await camera.driveFocus(.far, .small) }
    _ = try await SequenceRunner.run(plan, on: camera) { _ in
        let position = await camera.focusPosition
        positions.withLock { $0.append(position) }
    }
    // Starts at the near end and comes back to where the focus was.
    #expect(positions.withLock { $0 } == [0, 3, 5, 8, 10])
    #expect(await camera.focusPosition == 3)
    #expect(throws: CameraError.self) { try FocusStackPlan(frameCount: 12, range: 10).validate() }
    #expect(throws: CameraError.self) { try FocusStackPlan(frameCount: 2, range: 0).validate() }
}

@Test func focusSeriesNeverRefocus() async throws {
    let camera = ScriptedCamera { _ in }
    _ = try await SequenceRunner.run(FocusStackPlan(frameCount: 3, settle: .zero), on: camera)
    #expect(await camera.exposures == [.lockedFocus, .lockedFocus, .lockedFocus])
}

/// Accepts a new shutter speed too late to confirm it.
private actor SluggishCamera: CameraBackend {
    nonisolated let displayName = "Sluggish"
    private(set) var speed = "1/125"
    private func setting(_ value: String) -> CameraSetting { CameraSetting(key: .shutterSpeed, label: "", group: "", value: value, choices: ["20", "1/125"]) }
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.stillCapture]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [setting(speed)] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        defer { speed = value }
        return setting(speed)
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { CaptureResult(files: [], date: Date()) }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

@Test func unconfirmedSpeedIsPutBackToo() async throws {
    let camera = SluggishCamera()
    await #expect(throws: CameraError.self) { try await SequenceRunner.run(IntervalPlan(frameCount: 2, interval: .milliseconds(5), shutterSpeed: "20"), on: camera) }
    #expect(await camera.speed == "1/125")
}

@Test func longExposuresNeedBulb() async throws {
    let camera = try await connected()
    await #expect(throws: CameraError.self) { try await camera.capture(.bulb(.milliseconds(20))) }
    _ = try await camera.set(.exposureMode, to: "Bulb")
    #expect(try await camera.settings().isBulb)
    let phases = OSAllocatedUnfairLock(initialState: [SequencePhase]()), clock = ContinuousClock(), start = clock.now
    let shots = try await SequenceRunner.run(IntervalPlan(frameCount: 2, interval: .milliseconds(40), isPause: true, exposure: .bulb(.milliseconds(500))), on: camera) { _ in } phase: { phase in phases.withLock { $0.append(phase) } }
    #expect(shots.count == 2)
    #expect(clock.now - start >= .milliseconds(1040))
    #expect(phases.withLock { $0.count { if case .exposing = $0 { true } else { false } } } == 2)
    #expect(throws: CameraError.self) { try IntervalPlan(exposure: .bulb(.zero)).validate() }
}

@Test func timedExposuresPutTheSpeedBack() async throws {
    let camera = try await connected(), speeds = OSAllocatedUnfairLock(initialState: [String]())
    _ = try await SequenceRunner.run(IntervalPlan(frameCount: 2, interval: .milliseconds(5), shutterSpeed: "20"), on: camera) { _ in
        let value = try? await camera.settings().first { $0.key == .shutterSpeed }?.value
        speeds.withLock { $0.append(value ?? "") }
    }
    #expect(speeds.withLock { $0 } == ["20", "20"])
    #expect(try await camera.settings().first { $0.key == .shutterSpeed }?.value == "1/125")
    #expect(ShutterSpeed.closest(to: 20, in: ["30", "20", "1/125"]) == "20")
    #expect(ShutterSpeed.closest(to: 60, in: ["30", "20", "1/125"]) == nil)
}

@Test func startDelayIsKept() async throws {
    let camera = ScriptedCamera { _ in }, start = ContinuousClock.now
    _ = try await SequenceRunner.run(IntervalPlan(frameCount: 2, interval: .milliseconds(10), delay: .milliseconds(120)), on: camera)
    #expect(try #require(await camera.starts.first) - start >= .milliseconds(120))
}

@Test func burstsShootAtTheSpeedOfTheDriveMode() async throws {
    let camera = try await connected()
    _ = try await camera.set(.driveMode, to: "Super high speed continuous shooting")
    try await camera.startBurst()
    var files = try await camera.newFiles(within: .milliseconds(10))
    #expect(files.count == 1)
    try await Task.sleep(for: .milliseconds(400))
    try await camera.endBurst()
    files += try await camera.newFiles(within: .zero)
    #expect(files.count >= 5 && Set(files).count == files.count)
    #expect(try await camera.newFiles(within: .zero).isEmpty)
}

@Test func burstModesAreSorted() {
    let choices = ["Single", "Continuous low speed", "Timer 10 sec", "Continuous high speed", "Continuous timer", "Super high speed continuous shooting", "Continuous"]
    #expect(DriveMode.burstModes(choices) == ["Super high speed continuous shooting", "Continuous high speed", "Continuous", "Continuous low speed"])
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
    private(set) var exposures: [Exposure] = []
    init(_ onCapture: @escaping @Sendable (Int) async throws -> Void) { self.onCapture = onCapture }

    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.stillCapture, .focusDrive]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.notConnected }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws { moves += 1 }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        starts.append(.now)
        exposures.append(exposure)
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

// MARK: - What the camera decides itself

private func exposureSettings(mode: String, iso: String = "400", extra: [CameraSetting] = []) -> [CameraSetting] {
    [
        CameraSetting(key: .exposureMode, label: "Mode", group: "Exposure", value: mode, choices: ["P", "TV", "AV", "Manual", "Bulb", "Fv"]),
        CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: iso, choices: ["Auto", "100", "400"]),
        CameraSetting(key: .shutterSpeed, label: "Shutter", group: "Exposure", value: "1/125", choices: ["1/60", "1/125"]),
        CameraSetting(key: .aperture, label: "Aperture", group: "Exposure", value: "4", choices: ["2.8", "4"]),
        CameraSetting(key: .exposureCompensation, label: "Compensation", group: "Exposure", value: "0", choices: ["-1", "0", "1"]),
        CameraSetting(key: .whiteBalance, label: "White balance", group: "Color", value: "Auto", choices: ["Auto", "Daylight"]),
    ] + extra
}

@Test(arguments: [
    ("Manual", "400", [SettingKey.exposureCompensation]), ("Manual", "Auto", []), ("AV", "400", [.shutterSpeed]), ("TV", "400", [.aperture]),
    ("P", "400", [.shutterSpeed, .aperture]), ("Bulb", "400", [.shutterSpeed, .exposureCompensation]), ("Fv", "400", []),
    ("Auto", "400", [.iso, .shutterSpeed, .aperture, .exposureCompensation, .whiteBalance]),
    ("Unknown value 0042", "400", []), ("A_DEP", "400", []), ("Custom", "400", []),
])
func eachModeLocksWhatTheCameraDecides(mode: String, iso: String, locked: [SettingKey]) {
    let result = SettingRules.apply(exposureSettings(mode: mode, iso: iso))
    #expect(Set(result.filter(\.isReadOnly).map(\.key)) == Set(locked), "\(mode)")
    #expect(result.filter(\.isReadOnly).allSatisfy { ($0.reason?.count ?? 0) > 20 })
    // Locked values are still shown with their value.
    #expect(result.map(\.value) == exposureSettings(mode: mode, iso: iso).map(\.value))
}

@Test func listsWithASingleValueCannotBeChanged() {
    let aeb = CameraSetting(key: SettingKey(rawValue: "aeb"), label: "Auto bracketing", group: "Exposure", value: "off", choices: ["off"])
    let text = CameraSetting(key: SettingKey(rawValue: "artist"), label: "Artist", group: "Camera", value: "", choices: [])
    let result = SettingRules.apply(exposureSettings(mode: "Fv", extra: [aeb, text]))
    #expect(result.first { $0.key == aeb.key }?.reason != nil && result.first { $0.key == text.key }?.isReadOnly == false)
    // A new value keeps the reason.
    #expect(result.first { $0.key == aeb.key }?.with(value: "on").reason != nil)
}

@Test func modesAreReadInTheNamesOfBothSides() {
    #expect(["Manual", "M"].map(ExposureMode.init) == [.manual, .manual] && ExposureMode("AV") == .aperturePriority && ExposureMode("Tv") == .shutterPriority)
    #expect(ExposureMode("Bulb") == .bulb && ExposureMode("Green") == .automatic && ExposureMode("Portrait") == .other && ExposureMode(nil) == .other)
    let mode = CameraSetting(key: .exposureMode, label: "Mode", group: "Exposure", value: "AV", choices: ["AV", "Manual", "Bulb", "Auto"])
    #expect(mode.choices.map(mode.format.text) == ["Av", "M", "BULB", "A+"])
}

/// Real cameras show the exposure in the live view only with exposure simulation, and so does the simulator.
@Test func simulatorCanLeaveExposureOutOfTheLiveView() async throws {
    for simulates in [true, false] {
        let camera = SimulatedCamera(mode: .photo, simulatesExposure: simulates)
        _ = try await camera.connect()
        let before = try await camera.liveViewFrame()
        _ = try await camera.set(.shutterSpeed, to: "1/1000")
        let after = try await camera.liveViewFrame()
        #expect((after.bgra[0] < before.bgra[0]) == simulates)
    }
}

/// In the automatic modes, the camera measures, and the files tell the exposure it chose.
@Test func automaticModesExposeByThemselves() async throws {
    let camera = SimulatedCamera(mode: .photo)
    _ = try await camera.connect()
    _ = try await camera.set(.exposureMode, to: "AV")
    let first = try await camera.liveViewFrame()
    _ = try await camera.set(.aperture, to: "11")
    let second = try await camera.liveViewFrame()
    #expect(abs(Int(first.bgra[0]) - Int(second.bgra[0])) <= 6)
    _ = try await camera.set(.exposureCompensation, to: "-2")
    let darker = try await camera.liveViewFrame()
    #expect(Int(darker.bgra[0]) < Int(second.bgra[0]) - 10)
}

// MARK: - A camera that keeps writing

/// Like an EOS that writes its buffer to the card after each photo and refuses commands until it is done.
private actor WritingCamera: CameraBackend {
    nonisolated let displayName = "Writing"
    private var speed = "1/125", busyUntil = ContinuousClock.now
    private let writing: Duration
    private(set) var photos = 0, moves = 0, refusals = 0
    init(writing: Duration) { self.writing = writing }
    private func check() throws {
        guard ContinuousClock.now >= busyUntil else {
            refusals += 1
            throw CameraError.busy
        }
    }
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.stillCapture, .focusDrive]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] {
        [CameraSetting(key: .exposureMode, label: "", group: "", value: "Manual", choices: ["Manual"]), CameraSetting(key: .iso, label: "", group: "", value: "100", choices: ["100"]),
         CameraSetting(key: .shutterSpeed, label: "", group: "", value: speed, choices: ["1/4", "1/8", "1/15", "1/30", "1/60", "1/125", "1/250", "1/500", "1/1000", "1/2000", "1/4000"])]
    }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        try check()
        speed = value
        return try await settings()[2]
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        try check()
        photos += 1
        // Each photo adds to what is still to be written.
        busyUntil = .now + writing * photos
        return CaptureResult(files: [CapturedFile(folder: "/", name: "IMG_\(photos).CR3")], date: Date())
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {
        try check()
        moves += 1
    }
}

/// The error after 15 bracket frames and 10 focus frames: the camera was busy when the app put things back.
@Test func busyCamerasGetTimeAfterASeries() async throws {
    let bracket = WritingCamera(writing: .milliseconds(10))
    let shots = try await SequenceRunner.run(BracketPlan(frameCount: 9, thirds: 3), on: bracket)
    let speed = try await bracket.settings()[2].value, refused = await bracket.refusals
    #expect(shots.count == 9 && speed == "1/125" && refused > 0)
    let focus = WritingCamera(writing: .milliseconds(10))
    _ = try await SequenceRunner.run(FocusStackPlan(frameCount: 10, settle: .zero), on: focus)
    let moves = await focus.moves, waits = await focus.refusals
    #expect(moves == 18 && waits > 0)
}

/// If the camera stays busy for too long, the photos still count, and only putting back is missing.
@Test func completeSeriesWithoutCleanUpAreNoFailure() async throws {
    try await SequenceRunner.$patience.withValue(.milliseconds(300)) {
        let camera = WritingCamera(writing: .milliseconds(200))
        do {
            _ = try await SequenceRunner.run(BracketPlan(frameCount: 3, thirds: 3), on: camera)
            Issue.record("The camera should still have been busy")
        } catch let error as UnfinishedCleanUp {
            #expect(error.results.count == 3 && error.task.contains("1/125") && error.reason.contains("busy"))
        }
    }
}

// MARK: - What each series needs

private func modeSettings(_ mode: String, iso: String = "100", compensation: [String] = ["-3", "-2", "-1", "0", "1", "2", "3"]) -> [CameraSetting] {
    [CameraSetting(key: .exposureMode, label: "", group: "", value: mode, choices: ["P", "TV", "AV", "Manual", "Bulb", "Fv"]),
     CameraSetting(key: .iso, label: "", group: "", value: iso, choices: ["Auto", "100"]),
     CameraSetting(key: .shutterSpeed, label: "", group: "", value: mode == "Bulb" ? "Bulb" : "1/125", choices: ["1/2000", "1/1000", "1/500", "1/250", "1/125", "1/60", "1/30", "1/15", "1/8", "1/4"]),
     CameraSetting(key: .exposureCompensation, label: "", group: "", value: "0", choices: compensation),
     CameraSetting(key: .whiteBalance, label: "", group: "", value: "Daylight", choices: ["Auto", "Daylight"])]
}

@Test(arguments: [("Manual", true, 0), ("AV", true, 0), ("Fv", true, 0), ("TV", true, 1), ("P", true, 1), ("Bulb", false, 0), ("Green", false, 0)])
func bracketsWorkInTheseModes(mode: String, works: Bool, tips: Int) {
    let settings = modeSettings(mode), bracket = Result { try BracketPlan(frameCount: 5, thirds: 3).frames(for: settings) }
    let advice = SeriesAdvice.check(.exposureBracket, settings: settings, capabilities: [.stillCapture], bracket: bracket)
    #expect(advice.isPossible == works && advice.tips.count == tips, "\(mode): \(advice)")
}

/// The reason why a long bracket does not work in P: exposure compensation reaches ±3 EV.
@Test func bracketsInPSayHowFarTheyReach() {
    #expect(throws: CameraError.self) { try BracketPlan(frameCount: 15, thirds: 3).frames(for: modeSettings("P")) }
    do { _ = try BracketPlan(frameCount: 15, thirds: 3).frames(for: modeSettings("P")) } catch {
        #expect(error.localizedDescription.contains("±3 EV") && error.localizedDescription.contains("7 photos") && error.localizedDescription.contains("M"), "\(error.localizedDescription)")
    }
    #expect((try? BracketPlan(frameCount: 15, thirds: 1).frames(for: modeSettings("P", compensation: ["-3", "-2.6", "-2.3", "-2", "-1.6", "-1.3", "-1", "-0.6", "-0.3", "0", "0.3", "0.6", "1", "1.3", "1.6", "2", "2.3", "2.6", "3"])))?.count == 15)
    // In M the shutter speeds reach further.
    #expect((try? BracketPlan(frameCount: 9, thirds: 3).frames(for: modeSettings("Manual")))?.count == 9)
}

@Test func otherSeriesGiveTipsButStart() {
    let focusInAv = SeriesAdvice.check(.focusBracket, settings: modeSettings("AV"), capabilities: [.focusDrive])
    #expect(focusInAv.isPossible && focusInAv.tips.count == 1)
    #expect(!SeriesAdvice.check(.focusBracket, settings: modeSettings("Manual"), capabilities: []).isPossible)
    #expect(SeriesAdvice.check(.focusBracket, settings: modeSettings("Manual"), capabilities: [.focusDrive]).tips.isEmpty)
    #expect(SeriesAdvice.check(.burst, settings: modeSettings("Bulb"), capabilities: [.burst]).tips.count == 1)
    #expect(SeriesAdvice.check(.interval, settings: modeSettings("AV"), capabilities: []).tips.count == 1)
    #expect(SeriesAdvice.check(.interval, settings: modeSettings("Manual"), capabilities: []).tips.isEmpty)
    let long = SeriesAdvice.check(.longExposure, settings: modeSettings("AV"), capabilities: [], longExposure: false)
    #expect(!long.isPossible && long.blocker?.contains("Av") == true)
    // Unknown modes block nothing.
    #expect(SeriesAdvice.check(.focusBracket, settings: modeSettings("Unknown value 0042"), capabilities: [.focusDrive]).isPossible)
}

@Test func valuesGetTheirUnits() {
    #expect(["0.3", "-1.6", "0", "2"].map(ValueFormat.stops.text) == ["+⅓ EV", "−1⅔ EV", "0 EV", "+2 EV"])
    #expect(["1/125", "0.5", "30", "Bulb"].map(ValueFormat.shutter.text) == ["1/125", "0.5 s", "30 s", "Bulb"])
    #expect(["30", "60", "600", "1800", "3600", "0", "4294967295"].map(ValueFormat.duration.text) == ["30 s", "1 min", "10 min", "30 min", "1 h", "0", "4294967295"])
}

/// A busy reply can come after the shutter has fired, so a capture is never sent twice.
@Test func capturesAreNeverRepeated() async throws {
    let camera = ScriptedCamera { if $0 == 1 { throw CameraError.busy } }
    await #expect(throws: CameraError.busy) { try await SequenceRunner.run(FocusStackPlan(frameCount: 3, settle: .zero), on: camera) }
    #expect(await camera.starts.count == 1)
}

@Test func busyFramesDoNotEndATimeLapse() async throws {
    let camera = ScriptedCamera { if $0 == 2 { throw CameraError.busy } }
    let shots = try await SequenceRunner.run(IntervalPlan(frameCount: 4, interval: .milliseconds(5)), on: camera)
    #expect(shots.count == 3)
}

/// A camera that is gone is reported as gone, not as busy.
@Test func lostCamerasAfterASeriesAreReported() async throws {
    let camera = LostAfterSeriesCamera()
    await #expect(throws: CameraError.self) { try await SequenceRunner.run(BracketPlan(frameCount: 3, thirds: 3), on: camera) }
    do { _ = try await SequenceRunner.run(BracketPlan(frameCount: 3, thirds: 3), on: LostAfterSeriesCamera()) } catch {
        #expect((error as? CameraError)?.isConnectionLost == true)
    }
}

private actor LostAfterSeriesCamera: CameraBackend {
    nonisolated let displayName = "Lost"
    private var speed = "1/125", photos = 0
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.stillCapture]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] {
        [CameraSetting(key: .exposureMode, label: "", group: "", value: "Manual", choices: ["Manual"]), CameraSetting(key: .iso, label: "", group: "", value: "100", choices: ["100"]),
         CameraSetting(key: .shutterSpeed, label: "", group: "", value: speed, choices: ["1/60", "1/125", "1/250"])]
    }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        if photos >= 3 { throw CameraError.connectionLost("cable") }
        speed = value
        return try await settings()[2]
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        photos += 1
        return CaptureResult(files: [], date: Date())
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

@Test func halfStopsAreShownAsHalves() {
    #expect(["0.5", "-1.5", "0.3", "0.6", "1.3", "-0"].map(ValueFormat.stops.text) == ["+½ EV", "−1½ EV", "+⅓ EV", "+⅔ EV", "+1⅓ EV", "0 EV"])
}

/// Takes three photos by itself. The first question for them is answered late and with nothing, as when the Mac was busy for a moment.
private actor StallingCamera: CameraBackend {
    nonisolated let displayName = "Stalling"
    private var questions = 0
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.stillCapture]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { CameraSetting(key: key, label: "", group: "", value: value, choices: []) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { CaptureResult(files: [CapturedFile(folder: "/", name: "IMG_1.CR3")], date: Date()) }
    func newFiles(within limit: Duration) async throws -> [CapturedFile] {
        questions += 1
        if questions == 1 { try await Task.sleep(for: .milliseconds(400)) }
        return questions == 2 ? [CapturedFile(folder: "/", name: "IMG_2.CR3"), CapturedFile(folder: "/", name: "IMG_3.CR3")] : []
    }
    func download(_ file: CapturedFile, to destination: URL) async throws {}
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

@Test func aStalledMacDoesNotEndTheStackOfTheCamera() async throws {
    let photos = try await SequenceRunner.run(CameraStackPlan(frameCount: 3, increment: 4, silence: .milliseconds(200)), on: StallingCamera())
    #expect(photos.flatMap(\.files).map(\.name) == ["IMG_1.CR3", "IMG_2.CR3", "IMG_3.CR3"])
}
