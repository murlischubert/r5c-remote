@testable import CameraCore
import FilmScan
import Foundation
import Merging
import Monitoring
import Testing
@testable import R5CRemote

/// Two cards, RAW on both: same name, two folders.
private actor TwoCardCamera: CameraBackend {
    nonisolated let displayName = "TwoCards"
    private var count = 0
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported(key.rawValue) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        count += 1
        return CaptureResult(files: [CapturedFile(folder: "/store_00010001/DCIM/100", name: "IMG_\(count).CR3"), CapturedFile(folder: "/store_00020001/DCIM/100", name: "IMG_\(count).CR3")], date: Date())
    }
    func download(_ file: CapturedFile, to destination: URL) async throws { try Data((file.folder + file.name).utf8).write(to: destination) }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// USB camera with a battery that goes down, and a body release.
private actor TableCamera: CameraBackend {
    nonisolated let displayName = "Table"
    var table: [CameraSetting]
    private(set) var exposures: [Exposure] = []
    private(set) var sent: [String] = []
    private var count = 0
    private var onBody: [CapturedFile] = []
    private let pause: Duration
    init(_ extra: [CameraSetting] = [], pause: Duration = .zero) {
        self.pause = pause
        table = [
            CameraSetting(key: .exposureMode, label: "Mode", group: "E", value: "Manual", choices: ["AV", "Manual", "TV", "Bulb"]),
            CameraSetting(key: .iso, label: "ISO", group: "E", value: "400", choices: ["100", "200", "400", "800", "1600", "3200"]),
            CameraSetting(key: .shutterSpeed, label: "Shutter", group: "E", value: "1/125", choices: ["30", "25", "20", "15", "13", "10", "8", "6", "5", "4", "3.2", "2.5", "2", "1.6", "1.3", "1", "0.8", "0.6", "0.5", "1/4", "1/8", "1/15", "1/30", "1/60", "1/125", "1/250"]),
            CameraSetting(key: .aperture, label: "Aperture", group: "E", value: "2.8", choices: ["2.8", "4", "5.6", "8"]),
            CameraSetting(key: .battery, label: "Battery", group: "S", value: "100%", choices: [], isReadOnly: true),
        ] + extra
    }
    func change(_ key: SettingKey, _ value: String) { table = table.map { $0.key == key ? $0.with(value: value) : $0 } }
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer, .focusDrive, .bulb]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { table }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        sent.append("\(key.rawValue)=\(value)")
        change(key, value)
        return table.first { $0.key == key }!
    }
    func pressOnBody() { count += 1; onBody.append(CapturedFile(folder: "/", name: "IMG_\(count).JPG")) }
    func newFiles(within limit: Duration) async throws -> [CapturedFile] { defer { onBody = [] }; return onBody }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        exposures.append(exposure)
        if pause > .zero { try? await Task.sleep(for: pause) }
        count += 1
        return CaptureResult(files: [CapturedFile(folder: "/", name: "IMG_\(count).JPG")], date: Date())
    }
    func download(_ file: CapturedFile, to destination: URL) async throws {
        try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: destination, as: .jpeg)
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// Every command takes a moment, as over USB. Notes the order of commands and photos.
private actor StepCamera: CameraBackend {
    nonisolated let displayName = "Step"
    private(set) var log: [String] = []
    private var values: [String: String] = ["autoexposuremode": "AV", "iso": "800", "shutterspeed": "1/125", "aperture": "4", "whitebalance": "Auto", "drivemode": "Continuous high speed"]
    private var count = 0
    private let junk: Bool
    private(set) var exposures: [Exposure] = []
    init(junk: Bool = false) { self.junk = junk }
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] {
        try await Task.sleep(for: .milliseconds(100))
        return [
            CameraSetting(key: .exposureMode, label: "Mode", group: "E", value: values["autoexposuremode"]!, choices: ["AV", "Manual", "TV"]),
            CameraSetting(key: .iso, label: "ISO", group: "E", value: values["iso"]!, choices: ["100", "200", "400", "800"]),
            CameraSetting(key: .shutterSpeed, label: "Shutter", group: "E", value: values["shutterspeed"]!, choices: ["1", "1/2", "1/4", "1/8", "1/15", "1/30", "1/60", "1/125", "1/250", "1/500", "1/1000", "1/2000"]),
            CameraSetting(key: .aperture, label: "Aperture", group: "E", value: values["aperture"]!, choices: ["2.8", "4", "5.6", "8"]),
            CameraSetting(key: .whiteBalance, label: "WB", group: "C", value: values["whitebalance"]!, choices: ["Auto", "Daylight", "Tungsten"]),
            CameraSetting(key: .driveMode, label: "Drive", group: "D", value: values["drivemode"]!, choices: ["Single", "Continuous high speed"]),
            CameraSetting(key: .exposureCompensation, label: "Comp", group: "E", value: "0", choices: ["-3", "-2", "-1", "0", "1", "2", "3"], format: .stops),
        ]
    }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        try await Task.sleep(for: .milliseconds(150))
        log.append("\(key.rawValue)=\(value)")
        values[key.rawValue] = value
        return CameraSetting(key: key, label: "", group: "", value: value, choices: [value])
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        exposures.append(exposure)
        try await Task.sleep(for: .milliseconds(100))
        count += 1
        log.append("PHOTO at f/\(values["aperture"]!) ISO \(values["iso"]!) \(values["whitebalance"]!)")
        return CaptureResult(files: [CapturedFile(folder: "/", name: "IMG_\(count).JPG")], date: Date())
    }
    func download(_ file: CapturedFile, to destination: URL) async throws {
        if junk { try Data("no picture".utf8).write(to: destination) } else { try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: destination, as: .jpeg) }
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// What happens between the clicks: slow cameras, changing jobs, two cards, full lists. Every test here was a real bug of version 0.8.0.
@MainActor
@Suite(.serialized)
struct FieldTests {
    private func connected(_ workflow: Workflow, _ camera: any CameraBackend, _ defaults: UserDefaults? = nil) async throws -> AppModel {
        let model = try AppModel(defaults: defaults ?? temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(workflow)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        return model
    }

    private func simulated(_ workflow: Workflow, _ choice: ConnectionChoice) async throws -> (AppModel, SimulatedCamera) {
        let camera = SimulatedCamera(mode: choice == .simulatedVideo ? .video : .photo, captureDuration: .milliseconds(10)), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(workflow)
        model.select(connection: choice)
        try await eventually("connected") { model.info != nil && model.isLive }
        return (model, camera)
    }

    private func shoot(_ model: AppModel) async throws {
        model.capture()
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 }
    }

    // MARK: - Settings and photos do not mix

    @Test(arguments: ["preset", "apply all"]) func aSeriesWaitsForTheSettings(way: String) async throws {
        let camera = StepCamera(), model = try await connected(.hdr, camera)
        (model.plan.mergesExposures, model.plan.bracketFrames, model.plan.bracketThirds) = (false, 3, 3)
        if way == "preset" { model.apply(CameraPreset(name: "Room", values: ["autoexposuremode": "Manual", "iso": "100", "shutterspeed": "1/30", "aperture": "8", "whitebalance": "Daylight"], isPhoto: true)) } else { model.applyChecks() }
        #expect(model.isApplying && !model.isIdle)
        // None of these may start now, and none is remembered for later.
        model.startPrimary()
        model.capture()
        model.beginBurst()
        #expect(!model.isSequenceRunning && !model.isCapturing && !model.isBursting)
        try await eventually("settings") { !model.isApplying }
        #expect(await !camera.log.contains { $0.hasPrefix("PHOTO") })
        model.startPrimary()
        try await eventually("series") { !model.isSequenceRunning && model.waitingCopies == 0 }
        try await Task.sleep(for: .milliseconds(600))
        let photos = await camera.log.filter { $0.hasPrefix("PHOTO") }
        #expect(photos.count == 3 && Set(photos).count == 1, "\(photos)")
        await model.shutdown()
    }

    @Test func aClipWaitsForThePreset() async throws {
        let (model, _) = try await simulated(.scene, .simulatedVideo)
        model.apply(CameraPreset(name: "Night", values: ["iso": "3200", "aperture": "8.0"], isPhoto: false))
        model.toggleRecording()
        #expect(!model.isSwitchingRecording)
        try await eventually("preset") { !model.isApplying && model.status.hasPrefix("Preset") }
        model.toggleRecording()
        try await eventually("recording") { model.isRecording }
        #expect(model.takes.takes.first?.exposure.contains("3200") == true)
        // And the other way round: nothing is changed during a clip.
        model.apply(CameraPreset(name: "Day", values: ["iso": "800"], isPhoto: false))
        #expect(!model.isApplying)
        model.toggleRecording()
        try await eventually("stopped") { !model.isRecording }
        await model.shutdown()
    }

    /// The release for a clip is only locked while it would do nothing. Stopping never is.
    @Test func aClipCanAlwaysBeStopped() async throws {
        let (model, camera) = try await simulated(.scene, .simulatedVideo)
        model.apply(CameraPreset(name: "Night", values: ["iso": "3200", "aperture": "8.0"], isPhoto: false))
        #expect(model.isApplying && !model.canToggleClip)
        // Somebody presses the button on the camera at the same moment.
        try await camera.setRecording(true)
        try await eventually("recording") { model.isRecording }
        #expect(model.canToggleClip)
        try await eventually("preset") { !model.isApplying }
        model.toggleRecording()
        try await eventually("stopped") { !model.isRecording && model.canToggleClip }
        await model.shutdown()
    }

    @Test func theDriveModeComesBackAfterSettingsToo() async throws {
        let (model, _) = try await simulated(.action, .simulatedPhoto)
        #expect(model.setting(.driveMode)?.value == "Single")
        model.beginBurst()
        try await Task.sleep(for: .milliseconds(300))
        model.endBurst()
        try await eventually("released") { !model.isBursting }
        // Its last files are still coming while the suggestions are sent.
        model.applyChecks()
        try await eventually("all done") { !model.isApplying && model.originalDriveMode == nil }
        #expect(model.setting(.driveMode)?.value == "Single")
        await model.shutdown()
    }

    @Test func aLostCameraDoesNotBlockTheNextOne() async throws {
        let camera = StepCamera(), model = try await connected(.hdr, camera)
        model.applyChecks()
        #expect(model.isApplying)
        model.select(connection: .none)
        try await eventually("free") { !model.isApplying && model.info == nil }
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        #expect(model.isIdle)
        await model.shutdown()
    }

    @Test func aPresetSetsTheDriveModeForGood() async throws {
        let (model, _) = try await simulated(.action, .simulatedPhoto)
        model.beginBurst()
        try await Task.sleep(for: .milliseconds(400))
        model.endBurst()
        try await eventually("released") { !model.isBursting }
        model.apply(CameraPreset(name: "Slow", values: ["drivemode": "Continuous low speed"], isPhoto: true))
        try await eventually("preset") { model.status.hasPrefix("Preset") }
        try await Task.sleep(for: .seconds(1.5))
        #expect(model.setting(.driveMode)?.value == "Continuous low speed")
        await model.shutdown()
    }

    // MARK: - Plans

    @Test func thePlanOfEarlierVersionsStays() throws {
        let defaults = try temporaryDefaults()
        defaults.set(Data(#"{"seriesFrames":500,"intervalSeconds":12,"delaySeconds":0,"usesLongExposure":false,"exposureSeconds":60,"pauseSeconds":3,"bracketFrames":7,"focusFrames":40,"intervalMovie":true,"drawsTrails":false}"#.utf8), forKey: "shooting")
        let model = try AppModel(defaults: defaults)
        model.begin(.night)
        model.begin(.stopMotion)
        model.begin(.everything)
        #expect(model.plan.seriesFrames == 500 && !model.plan.usesLongExposure && model.plan.intervalMovie && model.plan.pauseSeconds == 3 && model.plan.movie.framesPerSecond == 25)
        // A job that is opened for the first time gets nothing from the one before.
        model.begin(.action)
        #expect(model.plan.movie.framesPerSecond == 25 && !model.plan.movie.evensLight && model.plan.bracketFrames == 7)
    }

    /// What version 0.8.0 has saved, after only one workflow was ever opened in it.
    @Test func whatVersion080SavedStays() async throws {
        let defaults = try temporaryDefaults()
        func save(_ json: String, _ key: String) { defaults.set(Data(json.utf8), forKey: key) }
        save(#"{"seriesFrames":500,"intervalSeconds":12,"focusFrames":10,"intervalMovie":true}"#, "shooting")
        save(#""action""#, "workflow")
        save(#"{"plans":{"action":{"seriesFrames":500,"intervalSeconds":12,"focusFrames":10,"intervalMovie":true},"macro":{"focusFrames":10,"mergesFocus":true}}}"#, "workflowSettings")
        save(#"{"captureRate":50,"frameRate":"25.00","format":"XF-AVC YCC422 10 bit","curve":"Canon Log 3","space":"C.Gamut"}"#, "project")
        let camera = TableCamera(), model = try AppModel(defaults: defaults, makeBackend: { $0 == .none ? nil : camera })
        model.begin(.slowMotion)
        #expect(model.project.captureRate == 50)
        let other = try AppModel(defaults: defaults)
        other.begin(.everything)
        #expect(other.plan.seriesFrames == 500 && other.plan.intervalSeconds == 12)
        model.begin(.macro)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        #expect(model.plan.focusFrames == model.stackPhotos?.possible && model.plan.focusFrames > 10)
        await model.shutdown()
    }

    @Test func whatTheCameraReportsChangesNoPlan() async throws {
        let camera = TableCamera(), model = try await connected(.night, camera)
        (model.plan.seriesFrames, model.plan.pauseSeconds, model.plan.delaySeconds, model.plan.intervalMovie, model.plan.drawsTrails) = (200, 5, 0, true, true)
        let before = model.plan
        await camera.change(.battery, "99%")
        model.refreshSettings()
        try await eventually("battery") { model.setting(.battery)?.value == "99%" }
        #expect(model.plan == before)
        model.plan.usesLongExposure = false
        model.begin(.studio)
        model.begin(.night)
        #expect(!model.plan.usesLongExposure && model.plan.seriesFrames == 200)
        // The exposure itself does follow the lens.
        await camera.change(.aperture, "5.6")
        model.refreshSettings()
        try await eventually("aperture") { model.setting(.aperture)?.value == "5.6" }
        let old = model.plan.exposureSeconds
        model.keep(try #require(model.checks.first { $0.kind == .aperture }))
        #expect(model.plan.exposureSeconds > old && model.plan.exposureSeconds == model.workflowSettings.plannedSeconds)
        await model.shutdown()
    }

    @Test func numbersTypedBeforeConnectingStay() async throws {
        let camera = TableCamera(), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(.macro)
        model.plan.focusFrames = 25
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        #expect(model.plan.focusFrames == 25)
        await model.shutdown()
    }

    @Test func theSpeedBelongsToTheJob() throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.project.light = .mains50
        model.begin(.slowMotion)
        #expect(model.project.captureRate == 100)
        for job in [Workflow.everything, .monitor, .scene] {
            model.begin(job)
            #expect(model.project.captureRate == nil && model.project.shutterAngle == 180, "\(job)")
        }
        model.begin(.everything)
        model.project.captureRate = 50
        model.begin(.scene)
        model.begin(.studio)
        #expect(model.project.captureRate == nil)
        model.begin(.everything)
        #expect(model.project.captureRate == 50)
        model.begin(.slowMotion)
        #expect(model.project.captureRate == 100)
        // Version 0.8.0 saved it under another name.
        #expect(try JSONDecoder().decode(WorkflowSettings.self, from: Data(#"{"captureRate":60}"#.utf8)).captureRates == ["slowMotion": 60])
    }

    @Test func seriesThatCannotRunSayWhy() async throws {
        let camera = TableCamera(), model = try await connected(.night, camera)
        model.workflowSettings.night = .light
        (model.workflowSettings.bareSeconds, model.workflowSettings.filter) = (1.0 / 8, .nd1000)
        model.planNight(isNew: true)
        #expect(model.plan.exposureSeconds == 125 && model.primaryProblem?.contains("BULB") == true && model.primaryProblem?.contains("In M the camera chooses") == false)
        model.begin(.timeLapse)
        model.plan.seriesFrames = 100_000
        #expect(model.primaryProblem?.contains("99,999") == true)
        await model.shutdown()
    }

    // MARK: - Following the light

    @Test func theExposureFitsTheIntervalThatRuns() async throws {
        let (model, camera) = try await simulated(.timeLapse, .simulatedPhoto)
        model.workflowSettings.timeLapse.followsLight = true
        await camera.setLight(stops: 0, perPhoto: -0.5)
        // The plan of the guide says 7.2 s, but somebody has typed something else.
        (model.plan.seriesFrames, model.plan.intervalSeconds, model.plan.delaySeconds, model.plan.intervalMovie) = (30, 0.3, 0, false)
        #expect(model.longestInterval == 0.1 && model.checks.first { $0.kind == .shutter }?.target == "under 0.1 s")
        _ = try await camera.set(.shutterSpeed, to: "1/60")
        model.startInterval()
        try await eventually("finished", within: .seconds(60)) { !model.isSequenceRunning && model.waitingCopies == 0 && model.status.contains("finished") }
        #expect((model.setting(.shutterSpeed).flatMap { ShutterSpeed.seconds($0.value) } ?? 9) <= 0.102)
        await model.shutdown()
    }

    @Test func wholeStepsDoNotFlicker() {
        for isFull in [true, false] {
            var ramp = ExposureRamp(longest: 1), iso = 400.0, values: [Double] = []
            let choices = isFull ? ["100", "200", "400", "800", "1600", "3200"] : ["100", "125", "160", "200", "250", "320", "400", "500", "640", "800", "1000", "1250", "1600", "2000", "2500", "3200"]
            for index in 0..<160 {
                // Darker, then brighter again.
                let light = -0.02 * Double(index < 80 ? index : 160 - index), taken = ExposureRamp.stops(seconds: 1, iso: iso)
                let settings = [CameraSetting(key: .shutterSpeed, label: "", group: "", value: "1", choices: ["1"], format: .shutter), CameraSetting(key: .iso, label: "", group: "", value: "\(Int(iso))", choices: choices)]
                if let change = ramp.next(brightness: light + taken - 3, taken: taken, settings: settings), let value = Double(change.value) { iso = value }
                values.append(iso)
            }
            let changes = zip(values, values.dropFirst()).filter { $0 != $1 }.map { $0 < $1 }, turns = zip(changes, changes.dropFirst()).count { $0 != $1 }
            // Once up and once down, and no more.
            #expect(turns == 1 && changes.count >= 2, "whole steps \(isFull): \(values.map { Int($0) })")
        }
    }

    /// Every camera can be set to thirds, halves or whole steps. The shutter comes first in any case, and the ISO only when the interval has no more room.
    @Test func theShutterComesFirst() {
        func speeds(_ step: Double) -> [String] { stride(from: -9.0, through: 2, by: step).map { String(format: "%.5f", pow(2.0, $0)) } }
        func sensitivities(_ step: Double) -> [String] { stride(from: 0.0, through: 5, by: step).map { String(Int((100 * pow(2.0, $0)).rounded())) } }
        func settings(_ speed: String, _ speeds: [String], _ iso: String, _ sensitivities: [String], isLocked: Bool = false) -> [CameraSetting] {
            [CameraSetting(key: .shutterSpeed, label: "", group: "", value: speed, choices: speeds), CameraSetting(key: .iso, label: "", group: "", value: iso, choices: sensitivities, isReadOnly: isLocked)]
        }
        let steps: [(shutter: Double, iso: Double)] = [(1.0 / 3, 1.0 / 3), (0.5, 1.0 / 3), (0.5, 0.5), (1, 1.0 / 3), (1, 1), (1.0 / 3, 1)]
        for step in steps {
            let shutters = speeds(step.shutter), isos = sensitivities(step.iso)
            var ramp = ExposureRamp(longest: 1), speed = shutters[0], iso = "100", highest = 0.0, pictures: [Double] = []
            for index in 0..<400 {
                // Seven stops darker and back. The shutter has nine, so the ISO is never needed.
                let distance = abs(Double(index) - 200) / 200, light = -7 * (1 - distance)
                let taken = ExposureRamp.stops(seconds: Double(speed) ?? 1, iso: Double(iso) ?? 100)
                pictures.append(light + taken)
                if let change = ramp.next(brightness: light + taken, taken: taken, settings: settings(speed, shutters, iso, isos)) {
                    if change.key == .iso { iso = change.value } else { speed = change.value }
                }
                highest = max(highest, Double(iso) ?? 0)
            }
            let drift = pictures.map { abs($0 - pictures[0]) }.max() ?? 9
            #expect(highest == 100 && drift < 2, "shutter \(step.shutter), ISO \(step.iso): up to ISO \(highest), \(drift) stops")
        }
        // An ISO that the camera has locked does not lock the way back of the shutter.
        let shutters = speeds(1.0 / 3), isos = sensitivities(1.0 / 3)
        var ramp = ExposureRamp(longest: 1), speed = "0.25000"
        for index in 0..<40 {
            let taken = ExposureRamp.stops(seconds: Double(speed) ?? 1, iso: 400), brightness = Double(index) * 0.1 + taken
            if let change = ramp.next(brightness: brightness, taken: taken, settings: settings(speed, shutters, "400", isos, isLocked: true)) { speed = change.value }
        }
        #expect((Double(speed) ?? 1) < 0.1, "\(speed)")
    }

    // MARK: - Stop motion and film

    @Test func theFirstFrameOfAMovieFocuses() async throws {
        let camera = TableCamera(), model = try await connected(.stopMotion, camera)
        for _ in 0..<2 { try await shoot(model) }
        // Begin a New Movie
        (model.animation, model.hasFocused) = (nil, false)
        try await shoot(model)
        // Focus Again with the Next Photo, once
        model.focusesNext = true
        for _ in 0..<2 { try await shoot(model) }
        #expect(!model.focusesNext)
        model.select(connection: .none)
        try await eventually("off") { model.info == nil }
        model.begin(.film)
        model.connectConfirmedUSB()
        try await eventually("on") { model.info != nil }
        for _ in 0..<2 { try await shoot(model) }
        #expect(await camera.exposures == [.standard, .keepingFocus, .standard, .standard, .keepingFocus, .standard, .keepingFocus])
        await model.shutdown()
    }

    @Test func framesAreTakenOneByOne() async throws {
        let camera = StepCamera(), model = try await connected(.stopMotion, camera)
        for _ in 0..<2 { try await shoot(model) }
        try await eventually("drive mode back") { model.setting(.driveMode)?.value == "Continuous high speed" }
        // The second frame keeps the focus, so the button is only pressed for a moment. In a continuous mode that could make several photos.
        let log = await camera.log, single = try #require(log.firstIndex(of: "drivemode=Single")), back = try #require(log.lastIndex(of: "drivemode=Continuous high speed"))
        #expect(log.count { $0.hasPrefix("PHOTO") } == 2 && log[single...back].count { $0.hasPrefix("PHOTO") } == 1, "\(log)")
        await model.shutdown()
    }

    @Test func aLookAtAnotherJobDoesNotEndTheMovie() async throws {
        let (model, _) = try await simulated(.stopMotion, .simulatedPhoto)
        for _ in 0..<3 { try await shoot(model) }
        model.begin(.review)
        #expect(model.animation == nil && !model.showsOverlay)
        model.begin(.stopMotion)
        #expect(model.animationFrames == 3 && model.showsOverlay)
        try await shoot(model)
        #expect(model.session.groups.filter { $0.series?.kind == .animation }.map(\.shots.count) == [4])
        await model.shutdown()
    }

    @Test func theMovieIsSeenAgainAfterALookElsewhere() async throws {
        let (model, _) = try await simulated(.stopMotion, .simulatedPhoto)
        for _ in 0..<2 { try await shoot(model) }
        let animation = try #require(model.animation), other = model.session.folder.appending(path: "2026-12-01")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: other.appending(path: "OLD_1.JPG"), as: .jpeg)
        model.begin(.review)
        model.open(.folder(other))
        await model.session.opened()
        #expect(model.session.visibleShots.map(\.lead.name) == ["OLD_1.JPG"])
        model.begin(.stopMotion)
        try await shoot(model)
        await model.session.opened()
        #expect(model.animation == animation && model.animationFrames == 3)
        #expect(model.session.visibleShots.count { $0.lead.series == animation } == 3, "\(model.session.place)")
        await model.shutdown()
    }

    @Test func theOverlayIsBackAfterARestart() async throws {
        let defaults = try temporaryDefaults(), first = try AppModel(defaults: defaults)
        first.begin(.stopMotion)
        await first.shutdown()
        let next = try AppModel(defaults: defaults)
        #expect(next.showsHome && next.workflow == .stopMotion && !next.showsOverlay)
        next.begin(.stopMotion)
        #expect(next.showsOverlay)
    }

    @Test func anotherJobWhileTheShutterIsOpen() async throws {
        let camera = TableCamera(pause: .milliseconds(400)), model = try await connected(.stopMotion, camera)
        try await shoot(model)
        model.capture()
        try await Task.sleep(for: .milliseconds(100))
        model.begin(.film)
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 }
        let last = try #require(model.session.items.first)
        #expect(last.series != nil && last.film == nil && model.photoExposure == .standard)
        await model.shutdown()
    }

    @Test func theFirstFrameOfTheDayCanBeSeen() async throws {
        let defaults = try temporaryDefaults(), root = URL(filePath: try #require(defaults.string(forKey: "folder"))), old = root.appending(path: "2026-12-01")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: old.appending(path: "OLD_1.JPG"), as: .jpeg)
        let camera = TableCamera(), model = try AppModel(defaults: defaults, makeBackend: { $0 == .none ? nil : camera })
        model.begin()
        await model.session.opened()
        model.begin(.stopMotion)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        await camera.pressOnBody()
        try await eventually("arrived") { model.session.items.contains { $0.file != nil } && model.waitingCopies == 0 }
        await model.session.opened()
        #expect(model.session.visibleShots.contains { $0.lead.file != nil })
        await model.shutdown()
    }

    @Test func framesNobodyCanReadSaySo() async throws {
        let camera = StepCamera(junk: true), model = try await connected(.stopMotion, camera)
        for _ in 0..<3 { try await shoot(model) }
        model.playFrames(of: try #require(model.animation))
        try await eventually("message") { model.errorText != nil }
        #expect(model.viewing == .live)
        await model.shutdown()
    }

    // MARK: - Signal

    @Test func aCaptureCardKeepsItsSignal() async throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.begin(.monitor)
        model.choose(signal: .init(curve: .hlg, space: .bt2020))
        model.begin(.studio)
        #expect(model.options.curve == .rec709)
        model.begin(.monitor)
        #expect(model.options.curve == .hlg && model.options.space == .bt2020)
        // The LUT that did not fit photos comes back with the signal it belongs to.
        model.begin(.scene)
        model.apply(lut: .canonLog3)
        try await eventually("LUT") { model.activeLUT == .canonLog3 }
        model.begin(.studio)
        try await eventually("off") { model.activeLUT == nil }
        model.begin(.scene)
        try await eventually("back") { model.activeLUT == .canonLog3 }
        // Whoever chooses None while it is gone does not get it back either.
        model.begin(.studio)
        try await eventually("off") { model.activeLUT == nil }
        model.apply(lut: nil)
        model.begin(.scene)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.activeLUT == nil)
        model.apply(lut: .canonLog3)
        try await eventually("LUT") { model.activeLUT == .canonLog3 }
        // Whoever turns it off does not get it back.
        model.toggleLUT()
        try await eventually("off") { model.activeLUT == nil }
        model.begin(.studio)
        model.begin(.scene)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.activeLUT == nil)
    }

    @Test func theMenuOnlyOffersWhatItCanDo() async throws {
        let (model, camera) = try await simulated(.scene, .simulatedVideo)
        _ = try await camera.set(.whiteBalance, to: "awb")
        try await eventually("wb") { model.checks.contains { $0.kind == .whiteBalance && $0.state == .differs } }
        for check in model.checks where check.state == .differs { model.keep(check) }
        #expect(model.checks.allSatisfy(\.changes.isEmpty) && !model.studioChecks.allSatisfy(\.changes.isEmpty))
        await model.shutdown()
    }

    // MARK: - Delivering

    @Test func twoCardsAreDeliveredOnce() async throws {
        let model = try await connected(.studio, TwoCardCamera())
        for _ in 0..<3 { try await shoot(model) }
        let target = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        model.export(model.deliverable, ExportSettings(), to: target)
        try await eventually("export") { !model.isMerging && (model.errorText != nil || model.status.hasPrefix("Copied")) }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: target.filePath))
        #expect(model.errorText == nil && names == ["IMG_1.CR3", "IMG_2.CR3", "IMG_3.CR3"], "\(model.errorText ?? "") \(names)")
        await model.shutdown()
    }

    /// The cards can be set to different sizes. Then the larger file is the one to deliver, under its own name.
    @Test func theLargerOfTwoFilesIsDelivered() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String, _ size: Int) throws -> URL {
            let url = folder.appending(path: name)
            try Data(count: size).write(to: url)
            return url
        }
        let small = try file("IMG_1.JPG", 900), large = try file("IMG_1-2.JPG", 15_000), raw = try file("IMG_1.CR3", 40_000), copy = try file("IMG_1-2.CR3", 40_000), note = try file("IMG_1.xmp", 50), otherNote = try file("IMG_1-2.xmp", 60)
        // Two of the same size: the one with the name from the camera, together with its notes.
        #expect(Set(AppModel.once([raw, copy, note, otherNote])) == [raw, note])
        #expect(AppModel.once([small, large]) == [large] && AppModel.once([raw, small, large, note, otherNote]).count == 3)
        #expect(Set(AppModel.once([copy, large, otherNote])) == [copy, large, otherNote] && AppModel.once([raw, small, note]) == [raw, small, note] && AppModel.once([]).isEmpty)
    }

    @Test func aProtectedFolderIsRefusedAtOnce() async throws {
        let model = try await connected(.studio, TwoCardCamera())
        try await shoot(model)
        let target = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.filePath) }
        model.export(model.deliverable, ExportSettings(), to: target)
        #expect(model.errorText?.contains("protected") == true && !model.isMerging)
        #expect(IncompleteDelivery(files: ["A"], reason: "", isEmpty: true).localizedDescription.hasPrefix("None of the photos"))
        await model.shutdown()
    }

    @Test func oneDamagedPhotoDoesNotEndTheDelivery() async throws {
        let defaults = try temporaryDefaults(), root = URL(filePath: try #require(defaults.string(forKey: "folder"))), model = try AppModel(defaults: defaults)
        let day = root.appending(path: Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()))
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        for index in 1...5 {
            let url = day.appending(path: "IMG_\(index).JPG")
            if index == 2 { try Data("damaged".utf8).write(to: url) } else { try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: url, as: .jpeg) }
        }
        model.session.refresh()
        await model.session.opened()
        let target = root.deletingLastPathComponent().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var settings = ExportSettings()
        settings.kind = .jpeg
        model.export(model.deliverable, settings, to: target)
        try await eventually("export") { !model.isMerging && model.errorText != nil }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: target.filePath))
        #expect(names == ["IMG_1.jpg", "IMG_3.jpg", "IMG_4.jpg", "IMG_5.jpg"])
        #expect(model.errorText?.contains("IMG_2.JPG") == true && model.status.contains("except for 1 file"))
    }
}
