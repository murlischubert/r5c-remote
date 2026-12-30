import BrowserRemote
import BrowserRemoteFakes
import CameraCore
import Foundation
import Testing
@testable import R5CRemote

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
