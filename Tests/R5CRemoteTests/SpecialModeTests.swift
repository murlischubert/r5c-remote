import BrowserRemote
import BrowserRemoteFakes
import CameraCore
import Foundation
import Testing
@testable import R5CRemote

/// Takes its frames at once, and says so half a second before it answers the command.
private actor SlowFrameCamera: CameraBackend {
    nonisolated let displayName = "Slow"
    private var isTaking = false
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .video, capabilities: [.settings, .movieRecording]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported("settings") }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { throw CameraError.unsupported("photos") }
    func download(_ file: CapturedFile, to destination: URL) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
    func status() async throws -> CameraStatus? { CameraStatus(recording: isTaking ? .recording : .standby, recordingText: isTaking ? "FRM REC" : "FRM STBY") }
    func pressOnBody() {
        isTaking = true
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            isTaking = false
        }
    }
    func setRecording(_ recording: Bool) async throws {
        isTaking = true
        try await Task.sleep(for: .milliseconds(600))
        isTaking = false
    }
}

/// The special recording modes of the R5 C: slow and fast motion, interval, frame by frame, pre-recording and continuous recording.
@MainActor
@Suite(.serialized)
struct SpecialModeTests {
    private func simulated(_ workflow: Workflow) async throws -> AppModel {
        let model = try AppModel(defaults: temporaryDefaults())
        model.begin(workflow)
        model.select(connection: .simulatedVideo)
        try await eventually("connected") { model.info?.mode == .video && model.cameraStatus != nil }
        return model
    }

    // MARK: - Planning

    @Test func paceAndModeBelongTogether() {
        var project = ShootProject(frameRate: "25.00")
        #expect(project.pace == nil && project.recordingMode == .normal && project.modeLabel == nil && project.clipPace == 1)
        for (pace, mode) in [(ShootProject.Pace.slow, RecordingMode.slowFast), (.fast, .slowFast), (.interval, .interval), (.frame, .frame), (.pre, .preRecording), (.continuous, .continuous)] {
            project.choose(pace)
            #expect(project.pace == pace && project.recordingMode == mode && project.modeLabel != nil && (project.captureRate != nil) == (mode == .slowFast), "\(pace)")
            // The other direction, from what the camera reports.
            var other = ShootProject(frameRate: "25.00")
            other.choose(mode)
            #expect(other.recordingMode == mode)
        }
        project.choose(Pace?.none)
        #expect(project.recordingMode == .normal && project.captureRate == nil && project.special == nil)
    }

    private typealias Pace = ShootProject.Pace

    @Test func theLengthOfTheClipDecides() {
        var project = ShootProject(frameRate: "25.00")
        (project.fastMinutes, project.clipSeconds) = (1, 12)
        project.choose(.fast)
        // 300 pictures from 60 seconds: five per second.
        #expect(project.captureRate == 5 && project.slowdown == 0.2 && !project.lapse(for: .fast).needsInterval && project.clipPace == 0.2)
        project.fastMinutes = 60
        project.followLapse()
        #expect(project.captureRate == 1 && project.lapse(for: .fast).needsInterval)
        (project.eventMinutes, project.clipSeconds) = (50, 12)
        project.choose(.interval)
        // 300 pictures from 3000 seconds.
        #expect(project.interval == 10 && project.clipPace.map { abs($0 * 3000 - 12) < 0.001 } == true)
        project.frameCount = 3
        project.followLapse()
        #expect(project.interval == 30)
        (project.frameCount, project.clipSeconds) = (3, 10)
        project.choose(.frame)
        #expect(project.presses == 84 && project.clipPace == nil)
        // The longest and the shortest that somebody can type.
        for minutes in [0, -5, 0.001, 1e6, .nan, .infinity] {
            (project.eventMinutes, project.fastMinutes, project.clipSeconds) = (minutes, minutes, minutes)
            for pace in Pace.allCases {
                project.choose(Pace?.none)
                project.choose(pace)
                project.followLapse()
                #expect(ClipLapse.intervals.contains(project.interval) && project.presses >= 0 && project.captureRate ?? 1 >= 1, "\(minutes) \(pace)")
            }
        }
    }

    @Test func aSpeedStaysOnItsSide() throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.begin(.slowMotion)
        #expect(model.project.pace == .slow && model.project.captureRate == 100)
        model.project.frameRate = "29.97"
        #expect(model.project.pace == .slow && model.project.captureRate == 90)
        model.project.choose(.fast)
        let rate = model.project.captureRate
        #expect(model.project.pace == .fast && rate != nil)
        for frameRate in ShootProject.frameRates {
            model.project.frameRate = frameRate
            #expect(model.project.pace == .fast && model.project.fastRates.contains(model.project.captureRate ?? 0), "\(frameRate)")
        }
        // 30 is slow at 23.98 and normal at 29.97, but it never becomes fast motion by itself.
        model.project.frameRate = "23.98"
        model.project.captureRate = 30
        model.project.frameRate = "29.97"
        #expect(model.project.pace == .slow && model.project.captureRate == 32)
    }

    /// Some formats have no slow motion at all. The choice stays, with the reason and the pickers that lead out of it.
    @Test func aFormatWithoutThatSpeedIsNoDeadEnd() throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.begin(.slowMotion)
        var without: [(format: String, rate: String, frame: SensorFrame)] = []
        for format in ShootProject.formats {
            for rate in ShootProject.frameRates {
                for frame in SlowMotion.frames(for: format).map(\.frame) + [.full4K] where SlowMotion.rates(for: rate, format: format, frame: frame).allSatisfy({ Double($0) <= ShootProject(frameRate: rate).framesPerSecond }) { without.append((format, rate, frame)) }
            }
        }
        #expect(without.count > 5)
        for (format, rate, frame) in without {
            var project = ShootProject(frameRate: rate, format: format)
            project.frame = frame
            for pace in [Pace.fast, .interval, nil, .slow] { project.choose(pace) }
            #expect(project.pace == .slow && project.recordingMode == .slowFast && project.modeLabel == "S&F" && project.captureRate == nil, "\(format) \(rate) \(frame)")
            #expect(!BodyStep.speed.text(project).contains(": 0"))
            // What the camera reports is taken over as well.
            var other = ShootProject(frameRate: rate, format: format)
            other.frame = frame
            other.choose(RecordingMode.slowFast)
            #expect(other.pace == .slow)
        }
        // With another format the speed is there again, on the side that was meant.
        for (format, rate, frame) in without where SlowMotion.frames(for: format).contains(where: { $0.frame == frame }) {
            (model.project.format, model.project.frame, model.project.frameRate) = (format, frame, rate)
            #expect(model.project.pace == .slow && model.project.captureRate == nil, "\(format) \(rate) \(frame): \(model.project.captureRate ?? 0)")
            (model.project.format, model.project.frame, model.project.frameRate) = ("XF-AVC YCC422 10 bit", .full4K, "25.00")
            #expect(model.project.pace == .slow && model.project.slowRates.contains(model.project.captureRate ?? 0) && model.project.blocked == nil, "\(format) \(rate): \(model.project.captureRate ?? 0)")
        }
        // It is still there after a restart, and another job does not get it.
        var blocked = model.project
        (blocked.captureRate, blocked.blocked) = (nil, .fast)
        #expect(try JSONDecoder().decode(ShootProject.self, from: JSONEncoder().encode(blocked)).pace == .fast)
        model.project = blocked
        model.begin(.scene)
        #expect(model.project.pace == nil)
    }

    @Test func slowRatesGetASensibleShutter() {
        var project = ShootProject(frameRate: "25.00", light: .mains50)
        for rate in [1, 5, 15, 25, 50, 100] {
            project.captureRate = rate
            #expect(!project.flickersAtAnyAngle && project.shutterAngle >= 144 && project.shutterAngle <= 360, "\(rate): \(project.shutterAngle)")
        }
        project.captureRate = 1
        #expect(project.shutterAngle == 180)
    }

    @Test func whatDoesNotGoTogetherIsSaid() {
        var project = ShootProject(frameRate: "25.00", format: "RAW LT")
        project.choose(.pre)
        #expect(project.modeProblem?.contains("RAW") == true)
        project.format = "XF-AVC YCC422 10 bit"
        #expect(project.modeProblem == nil)
        project.choose(.continuous)
        #expect(project.modeProblem?.contains("MP4") == true)
        project.format = "MP4(HEVC) YCC422 10 bit"
        #expect(project.modeProblem == nil && BodyStep.relay.text(project).contains("Off"))
    }

    /// The names are those in the English menus of the camera.
    @Test func theMenusAreNamedAsOnTheCamera() {
        var project = ShootProject(frameRate: "25.00")
        project.choose(.slow)
        #expect(BodyStep.speed.text(project).contains("Slow & Fast Frame Rate: 100") && BodyStep.speed.text(project).contains("S&F Clip/Audio (WAV)"))
        project.interval = 120
        project.choose(.interval)
        project.interval = 120
        #expect(BodyStep.speed.text(project).contains("Interval Rec: Time Interval: 2 min") && BodyStep.timecode.text(project).contains("Rec Run"))
        project.choose(.pre)
        #expect(BodyStep.timecode.text(project).contains("Free Run"))
        project.choose(.continuous)
        #expect(BodyStep.speed.text(project).contains("Main / Continuous Rec"))
    }

    @Test func everyJobKeepsItsMode() throws {
        let defaults = try temporaryDefaults(), model = try AppModel(defaults: defaults)
        model.begin(.slowMotion)
        model.project.choose(.interval)
        model.project.interval = 30
        model.begin(.scene)
        #expect(model.project.recordingMode == .normal && !model.bodySteps.contains(.speed))
        model.begin(.event)
        model.project.choose(.pre)
        #expect(model.bodySteps.contains(.speed))
        model.begin(.scene)
        #expect(model.project.recordingMode == .normal)
        model.begin(.slowMotion)
        #expect(model.project.pace == .interval && model.project.interval == 30)
        model.begin(.event)
        #expect(model.project.pace == .pre)
        // After a restart too.
        let later = try AppModel(defaults: defaults)
        #expect(later.project.pace == .pre)
        later.begin(.slowMotion)
        #expect(later.project.pace == .interval)
    }

    @Test func aTickBelongsToItsMode() throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.begin(.slowMotion)
        model.project.done = [.speed, .format]
        #expect(model.project.done == [.speed, .format])
        model.project.captureRate = 50
        #expect(model.project.done == [.format])
        model.project.done.insert(.speed)
        model.project.kelvin = 3200
        #expect(model.project.done.contains(.speed))
        model.project.choose(.pre)
        #expect(!model.project.done.contains(.speed))
        // A second card works for normal clips, and has to be off for slow motion.
        model.project.choose(Pace?.none)
        model.project.done = [.relay, .format]
        model.project.choose(.slow)
        #expect(model.project.done == [.format])
    }

    // MARK: - With the camera

    @Test func theCameraSaysWhichModeItIsIn() {
        for (text, mode) in ["S&F STBY": .slowFast, "S&F REC": .slowFast, "PRE STBY": .preRecording, "FRM REC": .frame, "INT STBY": .interval, "STBY": .normal, "REC": .normal] as [String: RecordingMode] { #expect(RecordingMode.reported(text) == mode, "\(text)") }
        #expect(RecordingMode.reported("MEDIA") == nil && RecordingMode.reported("") == nil && RecordingMode.continuous.fits(.normal) && !RecordingMode.interval.fits(.normal) && !RecordingMode.normal.fits(.slowFast))
    }

    @Test func aWrongModeIsSaidBeforeTheClip() async throws {
        let model = try await simulated(.slowMotion)
        try await eventually("in the mode") { model.modeOnCamera == .slowFast }
        #expect(model.modeMismatch == nil)
        // Somebody turns it off on the body.
        let camera = try #require(model.camera as? SimulatedCamera)
        await camera.setOnBody(frameRate: 25, curve: .canonLog3, space: .cinemaGamut)
        try await eventually("said") { model.modeMismatch?.contains("Normal Recording") == true }
        await camera.setOnBody(frameRate: 25, curve: .canonLog3, space: .cinemaGamut, recordingMode: .interval)
        try await eventually("said") { model.modeMismatch?.contains("Interval Recording") == true }
        model.useModeOfCamera()
        try await eventually("taken over") { model.project.pace == .interval && model.modeMismatch == nil }
        await model.shutdown()
    }

    @Test func framesBecomeOneTake() async throws {
        let model = try await simulated(.slowMotion)
        model.project.frameCount = 3
        model.project.choose(.frame)
        try await eventually("in the mode") { model.modeOnCamera == .frame }
        #expect(model.primaryCaption?.title == "Take 3 frames")
        for press in 1...4 {
            try await eventually("ready") { model.canToggleClip && !model.isRecording }
            model.toggleRecording()
            try await eventually("press \(press)") { model.takes.animation?.presses == press && !model.isRecording && model.canToggleClip }
        }
        // Long enough for the camera to be seen while it takes the frames, which must not count twice.
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.takes.takes.count == 1 && model.takes.takes.first?.presses == 4 && model.takes.takes.first?.mode == "FRM 3")
        // The camera joins them when the mode is left.
        model.project.choose(Pace?.none)
        try await eventually("joined") { model.takes.takes.first?.end != nil }
        #expect(model.takes.animation == nil && model.takes.takes.count == 1 && model.takes.report().contains("\"FRM 3\""))
        model.toggleRecording()
        try await eventually("a normal clip") { model.isRecording }
        #expect(model.takes.takes.count == 2 && model.takes.takes.first?.presses == nil)
        await model.shutdown()
    }

    /// A real camera shows its new state before it has answered the command.
    @Test func aSlowAnswerCountsAPressOnce() async throws {
        let camera = SlowFrameCamera(), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(.slowMotion)
        model.project.choose(.frame)
        model.select(connection: .simulatedVideo)
        try await eventually("connected") { model.modeOnCamera == .frame }
        for press in 1...3 {
            try await eventually("ready") { model.canToggleClip && !model.isRecording }
            model.toggleRecording()
            try await eventually("press \(press)") { model.canToggleClip && !model.isRecording }
            #expect(model.takes.animation?.presses == press)
        }
        #expect(model.takes.takes.count == 1)
        // The button on the camera counts as before.
        try await Task.sleep(for: .seconds(2.1))
        await camera.pressOnBody()
        try await eventually("on the body") { model.takes.animation?.presses == 4 }
        await model.shutdown()
    }

    @Test func anIntervalIsOneTake() async throws {
        let model = try await simulated(.slowMotion)
        model.project.choose(.interval)
        try await eventually("in the mode") { model.modeOnCamera == .interval }
        model.toggleRecording()
        try await eventually("recording") { model.isRecording && model.cameraStatus?.recordingText == "INT REC" }
        model.toggleRecording()
        try await eventually("over") { !model.isRecording }
        #expect(model.takes.takes.count == 1 && model.takes.takes.first?.end != nil && model.takes.takes.first?.mode?.hasPrefix("INT") == true)
        await model.shutdown()
    }

    /// Takes from before there was a mode are read as they are.
    @Test func oldTakesAreKept() throws {
        let defaults = try temporaryDefaults()
        let old = #"[{"id":"7E1B0F6E-1B7B-4E0B-8C39-0C3E0E1F2A3B","scene":"4","number":2,"start":700000000,"end":700000010,"exposure":"ISO 800","production":"Alps","camera":"A","frameRate":"25.00","format":"RAW LT","gamma":"Canon Log 3","isClosed":false,"isGood":true,"note":"wind"}]"#
        defaults.set(Data(old.utf8), forKey: "takes")
        let log = TakeLog(defaults: defaults)
        #expect(log.takes.count == 1 && log.takes.first?.note == "wind" && log.takes.first?.mode == nil && log.report().hasSuffix("\"wind\",\"\"\r\n"))
    }

    @Test func theSearchFindsTheModes() throws {
        let model = try AppModel(defaults: temporaryDefaults()), items = model.paletteItems(openWindow: { _ in })
        for word in ["s&f", "slow motion", "fast motion", "120 fps", "interval recording", "pre-recording", "frame recording", "overcrank"] { #expect(PaletteItem.matches(word, in: items).contains { $0.title == "Slow & Fast Motion" }, "\(word)") }
    }
}
