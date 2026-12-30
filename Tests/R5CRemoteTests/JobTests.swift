@testable import CameraCore
import FilmScan
import Foundation
import ImageIO
import Merging
import Monitoring
import Testing
import UniformTypeIdentifiers
@testable import R5CRemote

/// A camera over USB that takes a new value at once, but only reports it after more than a second.
private actor LateCamera: CameraBackend {
    nonisolated let displayName = "Late"
    private var values = ["autoexposuremode": "AV", "shutterspeed": "1/30", "iso": "400", "aperture": "4"]
    private var pending: [(key: String, value: String, since: ContinuousClock.Instant)] = []
    private(set) var sent: [String] = []
    private var onBody: [CapturedFile] = []
    private(set) var exposures: [Exposure] = []
    private var count = 0

    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] {
        for change in pending where ContinuousClock.now - change.since > .milliseconds(1100) { values[change.key] = change.value }
        pending.removeAll { ContinuousClock.now - $0.since > .milliseconds(1100) }
        return [
            CameraSetting(key: .exposureMode, label: "Mode", group: "E", value: values["autoexposuremode"]!, choices: ["AV", "Manual", "TV"]),
            CameraSetting(key: .iso, label: "ISO", group: "E", value: values["iso"]!, choices: ["100", "200", "400", "800"]),
            CameraSetting(key: .shutterSpeed, label: "Shutter", group: "E", value: values["shutterspeed"]!, choices: ["1/30", "1/60", "1/125", "1/160", "1/200", "1/1000"]),
            CameraSetting(key: .aperture, label: "Aperture", group: "E", value: values["aperture"]!, choices: ["2.8", "4", "5.6", "8"]),
        ]
    }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        sent.append("\(key.rawValue)=\(value)")
        pending.append((key.rawValue, value, .now))
        return try await settings().first { $0.key == key }!
    }
    func pressOnBody() {
        count += 1
        onBody.append(CapturedFile(folder: "/", name: "IMG_\(count).JPG"))
    }
    func newFiles(within limit: Duration) async throws -> [CapturedFile] {
        defer { onBody = [] }
        return onBody
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        exposures.append(exposure)
        count += 1
        return CaptureResult(files: [CapturedFile(folder: "/", name: "IMG_\(count).JPG")], date: Date())
    }
    func download(_ file: CapturedFile, to destination: URL) async throws {
        try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: destination, as: .jpeg)
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// Changing between jobs, and what each of them must not do to the others.
@MainActor
@Suite(.serialized)
struct JobTests {
    private let defaults: UserDefaults
    private let model: AppModel
    private let root: URL

    init() throws {
        defaults = try temporaryDefaults()
        root = URL(filePath: try #require(defaults.string(forKey: "folder")))
        model = try AppModel(defaults: defaults)
    }

    private func connect(_ workflow: Workflow, _ model: AppModel? = nil) async throws {
        let model = model ?? self.model
        model.begin(workflow)
        model.select(connection: workflow.mode == .video ? .simulatedVideo : .simulatedPhoto)
        try await eventually("connected") { model.info?.mode == (workflow.mode ?? .photo) && model.isLive && model.scopes != nil }
    }

    private func photos(_ count: Int, _ model: AppModel? = nil) async throws {
        let model = model ?? self.model
        for _ in 0..<count {
            model.capture()
            try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.session.items.first?.url != nil }
        }
    }

    // MARK: - Every job has its own plan

    @Test func jobsDoNotOverwriteEachOther() {
        model.begin(.timeLapse)
        #expect(model.plan.seriesFrames == 250 && !model.plan.usesLongExposure && model.plan.intervalMovie && model.plan.movie.evensLight)
        model.begin(.night)
        #expect(model.plan.seriesFrames == 1 && model.plan.usesLongExposure && !model.plan.intervalMovie)
        model.begin(.stopMotion)
        #expect(model.plan.movie.framesPerSecond == 12)
        model.begin(.timeLapse)
        #expect(model.plan.seriesFrames == 250 && !model.plan.usesLongExposure && model.plan.intervalMovie && model.plan.movie.framesPerSecond == 25)
        // What somebody has chosen stays, also when the plan is worked out again.
        model.plan.intervalMovie = false
        model.workflowSettings.timeLapse.movieSeconds = 20
        model.planTimeLapse()
        #expect(!model.plan.intervalMovie && model.plan.seriesFrames == 500)
        model.begin(.night)
        model.plan.seriesFrames = 20
        model.workflowSettings.focalLength = 50
        model.planNight()
        #expect(model.plan.seriesFrames == 20 && model.workflow == .night)
    }

    @Test func slowMotionKeepsItsSpeedToItself() {
        model.project.light = .mains50
        model.begin(.slowMotion)
        #expect(model.project.captureRate == 100 && model.project.shutterAngle == 360)
        model.begin(.interview)
        #expect(model.project.captureRate == nil && model.project.shutterAngle == 180)
        model.begin(.slowMotion)
        #expect(model.project.captureRate == 100)
    }

    @Test func choicesSurviveQuitting() async throws {
        model.begin(.macro)
        model.plan.mergesFocus = false
        model.showsScopes = true
        model.options.zebra = true
        await model.shutdown()
        let next = try AppModel(defaults: defaults)
        next.begin(.macro)
        #expect(!next.plan.mergesFocus && next.showsScopes && next.options.zebra)
    }

    @Test func theLastJobOpensComplete() throws {
        model.begin(.film)
        model.skipsHome = true
        let film = try AppModel(defaults: defaults)
        #expect(!film.showsHome && film.workflow == .film && film.film.settings.isOn)
        film.begin(.stopMotion)
        let animation = try AppModel(defaults: defaults)
        #expect(animation.workflow == .stopMotion && animation.showsOverlay && !animation.film.settings.isOn)
    }

    // MARK: - Film

    @Test func filmStaysInItsJob() async throws {
        try await connect(.everything)
        model.film.settings.isOn = true
        model.begin(.studio)
        try await photos(1)
        #expect(!model.film.settings.isOn && model.session.items.first?.film == nil)
        // A time-lapse that is running stays a time-lapse of ordinary photos.
        model.begin(.timeLapse)
        (model.plan.seriesFrames, model.plan.intervalSeconds, model.plan.intervalMovie, model.plan.delaySeconds) = (6, 0.3, false, 0)
        model.startInterval()
        try await eventually("two frames") { (model.progress?.completed ?? 0) >= 2 }
        model.begin(.film)
        try await eventually("finished") { !model.isSequenceRunning && model.waitingCopies == 0 }
        let series = try #require(model.session.groups.compactMap(\.series).last { $0.kind == .interval })
        #expect(model.session.shots(of: series.id).count >= 5 && model.session.shots(of: series.id).allSatisfy { $0.lead.film == nil })
    }

    // MARK: - Signal

    @Test func theSignalFollowsTheProjectWithoutAConnection() async throws {
        #expect(model.project.curve == .canonLog3)
        model.begin(.interview)
        #expect(model.options.curve == .canonLog3 && model.options.space == .cinemaGamut && model.options.zebraBandLevel == model.skinLevel && (43...49).contains(model.skinLevel))
        model.workflowSettings.skin = .dark
        model.options.zebraBandLevel = model.skinLevel
        #expect((24...33).contains(model.skinLevel))
        model.choose(signal: .init(curve: .pq, space: .bt2020))
        #expect(model.project.curve == .pq && model.options.curve == .pq && model.options.zebraBandLevel == model.skinLevel && (31...38).contains(model.skinLevel))
        // A level of one's own stays.
        model.options.zebraBandLevel = 60
        model.choose(signal: .init(curve: .hlg, space: .bt2020))
        #expect(model.options.zebraBandLevel == 60)
        model.begin(.studio)
        #expect(model.options.curve == .rec709)
    }

    @Test func pictureProfilesOfTheCamera() throws {
        // Canon has published no formula for Wide DR, so the app does not pretend to know its stops.
        #expect(!SignalCurve.wideDR.isKnown && SignalCurve.wideDR.stops(ofLevel: 0.41) == nil && !ScopeScale.stops.fits(.wideDR) && ScopeScale.stops.fits(.rec709))
        #expect(ShootProject.Picture(curve: .wideDR, space: .bt709).name == "BT.709 Wide DR / BT.709" && BodyStep.picture.text(ShootProject(curve: .rec709, space: .bt709)).contains("C5"))
        // Version 0.7 only had one picture for normal screens.
        let old = try JSONDecoder().decode(ShootProject.self, from: Data(#"{"curve":"Rec.709","frameRate":"25.00"}"#.utf8))
        #expect(old.curve == .wideDR && old.space == .bt709 && old.baseISO == 400)
        #expect(try JSONDecoder().decode(ShootProject.self, from: JSONEncoder().encode(ShootProject(curve: .rec709, space: .bt709))).curve == .rec709)
        #expect(try JSONDecoder().decode(AnalysisOptions.self, from: Data(#"{"curve":"Canon Log 3"}"#.utf8)).space == .cinemaGamut)
    }

    // MARK: - Slow motion

    @Test func slowMotionFollowsTheManual() {
        func rates(_ rate: String, _ format: String, _ frame: SensorFrame) -> [Int] { SlowMotion.rates(for: rate, format: format, frame: frame) }
        // The tables on pages 126 and 127, without the normal speed.
        let slow = [1, 5, 15, 17, 19, 21, 23], middle = [26, 28, 30], fast = [34, 38, 42, 46, 50, 54, 58, 60]
        #expect(rates("25.00", "XF-AVC YCC422 10 bit", .full4K) == slow + middle + fast + [75, 100, 120] && rates("25.00", "XF-AVC YCC422 10 bit", .super35At4K) == slow + middle + fast)
        #expect(rates("25.00", "RAW LT", .full8K) == slow + middle + fast && rates("25.00", "RAW ST", .full8K) == slow + middle && rates("23.98", "RAW HQ", .super35At6K).suffix(3) == [26, 28, 30])
        #expect(rates("25.00", "MP4(HEVC) YCC422 10 bit", .full8K) == slow && rates("24.00", "MP4(HEVC) YCC420 10 bit", .full8K) == [1, 2, 3, 6, 12, 16, 18, 20, 22] && rates("29.97", "MP4(HEVC) YCC420 10 bit", .full8K).last == 28)
        #expect(rates("59.94", "RAW LT", .super16At3K) == [1, 2, 3, 6, 15, 30, 44, 48, 52, 56, 90, 120] && rates("50.00", "XF-AVC YCC422 10 bit", .full4K) == [1, 5, 15, 25, 34, 38, 42, 46, 54, 58, 60, 75, 100, 120])
        // These have no clips with 50 or 60 pictures per second at all.
        #expect(rates("50.00", "RAW HQ", .super35At6K).isEmpty && rates("59.94", "RAW ST", .full8K).isEmpty && rates("50.00", "MP4(HEVC) YCC422 10 bit", .full8K).isEmpty && !rates("50.00", "RAW HQ", .super16At3K).isEmpty)
        #expect(SlowMotion.frames(for: "HDMI RAW").isEmpty && rates("25.00", "HDMI RAW", .full8K).isEmpty)
        model.begin(.slowMotion)
        model.project.format = "RAW LT"
        #expect(model.project.frame == .super35At6K && model.project.captureRate == 60)
        // No angle covers a whole flash of the lamps at 120 frames per second.
        var project = ShootProject(frameRate: "25.00", light: .mains50)
        project.captureRate = 120
        #expect(project.flickersAtAnyAngle && project.shutterAngle == 180)
        project.captureRate = 100
        #expect(!project.flickersAtAnyAngle && project.shutterAngle == 360)
        #expect(BodyStep.relay.text(ShootProject(format: "RAW LT")).contains("does not work with RAW"))
    }

    // MARK: - Suggestions

    @Test func aValueCanBeKept() async throws {
        try await connect(.studio)
        let check = try #require(model.checks.first { $0.kind == .iso && $0.state == .differs } ?? model.checks.first { $0.state == .differs })
        let open = model.checks.count { $0.state == .differs }
        model.keep(check)
        #expect(model.checks.count { $0.state == .differs } == open - 1 && model.checks.first { $0.kind == check.kind }?.state == .kept)
        model.applyChecks()
        try await eventually("others") { model.status == "All suggestions set" }
        #expect(model.checks.first { $0.kind == check.kind }?.current == check.current && model.state(of: .settings) == .done)
        // Asked again as soon as it is another value.
        model.keep(check, false)
        #expect(model.checks.first { $0.kind == check.kind }?.state == .differs)
    }

    @Test func slowLensesHaveSuggestionsToo() {
        var choices = WorkflowSettings()
        for night in WorkflowSettings.Night.allCases {
            choices.night = night
            for widest in ["1.2", "2.8", "6.3", "7.1", "11"] {
                let settings = [CameraSetting(key: .exposureMode, label: "", group: "", value: "Manual", choices: ["Manual", "Bulb"]), CameraSetting(key: .aperture, label: "", group: "", value: "22", choices: [widest, "16", "22"])]
                let check = StudioCheck.photo(for: .night, choices, settings: settings, exposure: 10).first { $0.kind == .aperture }
                #expect(check != nil && (night == .light || check?.changes.first?.value == widest), "\(night) \(widest)")
            }
        }
        for scale in [0.1, 0.5, 1, 5] {
            choices.macro.magnification = scale
            let check = StudioCheck.photo(for: .macro, choices, settings: [CameraSetting(key: .aperture, label: "", group: "", value: "22", choices: ["2.8", "4", "5.6", "8", "11", "22"])]).first { $0.kind == .aperture }
            #expect(check?.changes.isEmpty == false, "\(scale)")
        }
    }

    @Test func starsAreTimedForTheApertureTheyAreTakenWith() async throws {
        try await connect(.night)
        model.set(try #require(model.setting(.aperture)), to: "5.6")
        try await eventually("aperture") { model.setting(.aperture)?.value == "5.6" && model.status.contains(":") }
        // The app suggests the widest opening, so that is what counts, not the one that is set by chance.
        #expect(model.starAperture == 2.8 && model.plan.exposureSeconds <= (StarRule.seconds(focalLength: 24, aperture: 2.8) ?? 0) * 1.02)
        let time = model.plan.exposureSeconds
        model.keep(try #require(model.checks.first { $0.kind == .aperture }))
        model.planNight()
        #expect(model.starAperture == 5.6 && model.plan.exposureSeconds > time)
        // A time that somebody has typed is not touched.
        model.plan.exposureSeconds = 4
        model.followPlan()
        #expect(model.plan.exposureSeconds == 4)
    }

    @Test func theStackFitsTheMarkedRange() async throws {
        try await connect(.macro)
        let needed = try #require(model.stackPhotos?.needed)
        #expect(model.plan.focusFrames == needed && needed > 21)
        model.markFocus(.near)
        for _ in 0..<20 { model.driveFocus(.far, model.plan.stepSize) }
        try await eventually("moved") { model.pendingMoves == 0 && model.focusMarks.position == 20 }
        model.markFocus(.far)
        #expect(model.stackPhotos?.possible == 21 && model.plan.focusFrames == 21 && model.primaryProblem == nil)
        // A number of one's own stays.
        model.plan.focusFrames = 12
        model.workflowSettings.macro.depth = 3
        model.followPlan()
        #expect(model.plan.focusFrames == 12)
    }

    @Test func theLiveViewSaysWhatTheExposureNeeds() async throws {
        try await connect(.macro)
        func shutter(_ value: String) async throws {
            model.set(try #require(model.setting(.shutterSpeed)), to: value)
            try await eventually("shutter") { model.setting(.shutterSpeed)?.value == value && model.status.contains(":") }
        }
        try await shutter("1/1000")
        try await eventually("too dark") { model.exposureHint?.change?.key == .shutterSpeed }
        let brighter = try #require(model.exposureHint?.change.flatMap { ShutterSpeed.seconds($0.value) })
        #expect(brighter > 1.0 / 900)
        try await shutter("1/4")
        try await eventually("too bright") { model.exposureHint?.text.contains("clipped") == true }
        #expect((model.exposureHint?.change.flatMap { ShutterSpeed.seconds($0.value) } ?? 1) < 0.25)
        // Flash cannot be seen in the live view, so nobody can say anything about it.
        model.begin(.studio)
        #expect(model.exposureHint == nil)
    }

    @Test func aPresetWaitsForALateCamera() async throws {
        let camera = LateCamera(), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(.studio)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        model.apply(CameraPreset(name: "Flash", values: ["autoexposuremode": "Manual", "iso": "100", "shutterspeed": "1/160", "aperture": "8"], isPhoto: true))
        try await eventually("preset") { model.status.hasPrefix("Preset") }
        #expect(model.status == "Preset “Flash” is set" && model.setting(.shutterSpeed)?.value == "1/160")
        let sent = await camera.sent
        #expect(sent.contains("shutterspeed=1/160") && Set(sent).count == sent.count)
        await model.shutdown()
    }

    // MARK: - Stop motion

    @Test func anAnimationGoesOnTheNextDay() async throws {
        try await connect(.stopMotion)
        try await photos(3)
        await model.shutdown()
        let day = try #require(try FileManager.default.contentsOfDirectory(atPath: root.filePath).first { $0.hasPrefix("20") })
        try FileManager.default.moveItem(at: root.appending(path: day), to: root.appending(path: "2026-12-01"))
        let next = try AppModel(defaults: defaults)
        next.session.refresh()
        await next.session.opened()
        try await connect(.stopMotion, next)
        let last = try #require(next.session.groups.compactMap(\.series).last { $0.kind == .animation })
        next.animation = last.id
        #expect(next.animationFrames == 3)
        try await photos(1, next)
        await next.session.opened()
        #expect(next.animationFrames == 4 && next.session.shots(of: last.id).allSatisfy { $0.lead.url?.deletingLastPathComponent().lastPathComponent == "2026-12-01" })
        // Looking at another folder does not take frames away.
        next.session.open(.today)
        await next.session.opened()
        #expect(next.animationFrames == 4)
        await next.shutdown()
        let third = try AppModel(defaults: defaults)
        third.session.open(.all)
        await third.session.opened()
        #expect(third.session.groups.compactMap(\.series).count { $0.kind == .animation } == 1)
    }

    /// Studio & Portrait promises every photo large on the Mac. In other jobs the live view stays, and a choice counts everywhere.
    @Test func newPhotosOpenInTheStudio() async throws {
        let defaults = try temporaryDefaults(), model = try AppModel(defaults: defaults)
        #expect(!model.session.showsNewPhotos)
        try await connect(.studio, model)
        #expect(model.session.showsNewPhotos)
        try await photos(1, model)
        try await eventually("in the viewer") { model.viewing != .live }
        model.begin(.macro)
        #expect(!model.session.showsNewPhotos)
        model.begin(.studio)
        model.session.showsNewPhotos = false
        await model.shutdown()
        let next = try AppModel(defaults: defaults)
        next.begin(.studio)
        #expect(!next.session.showsNewPhotos)
        await next.shutdown()
    }

    @Test func framesFromTheBodyBelongToTheAnimation() async throws {
        let camera = LateCamera(), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(.stopMotion)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        try await photos(1, model)
        await camera.pressOnBody()
        model.capture()
        try await eventually("photos") { model.isIdle && model.waitingCopies == 0 && model.session.items.count == 3 }
        #expect(model.animationFrames == 3)
        // New frames never cover the live view, and only the first one may focus.
        model.session.showsNewPhotos = true
        try await photos(1, model)
        #expect(model.viewing == .live)
        #expect(await camera.exposures == [.standard, .keepingFocus, .keepingFocus])
        model.workflowSettings.keepsFocus = false
        try await photos(1, model)
        #expect(await camera.exposures.last == .standard)
        await model.shutdown()
    }

    @Test func aClickEndsTheFlipbook() async throws {
        try await connect(.stopMotion)
        try await photos(4)
        model.plan.movie.framesPerSecond = 24
        let movie = try #require(model.animation), shot = model.session.shots(of: movie)[0]
        for _ in 0..<3 {
            model.playFrames(of: movie)
            try await eventually("playing") { model.status.hasPrefix("Playing") }
            try await Task.sleep(for: .milliseconds(120))
            model.click(shot)
            try await eventually("photo") { model.viewing == .item(shot.lead.id) }
            try await Task.sleep(for: .milliseconds(150))
            #expect(model.viewing == .item(shot.lead.id))
        }
        // Nobody watches it behind the first page.
        model.playFrames(of: movie)
        try await eventually("playing") { model.viewing == .flipbook(movie) }
        model.goHome()
        #expect(model.viewing == .live)
    }

    @Test func aRejectedFrameDoesNotShineThrough() async throws {
        try await connect(.stopMotion)
        try await photos(1)
        try await eventually("overlay") { model.hasOverlay }
        model.select(model.session.shots(of: try #require(model.animation))[0])
        model.rate(-1)
        try await eventually("gone") { !model.hasOverlay }
    }

    // MARK: - Following the light

    @Test func theExposureFollowsASunset() async throws {
        let camera = SimulatedCamera(mode: .photo, captureDuration: .milliseconds(20)), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(.timeLapse)
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.isLive }
        model.workflowSettings.timeLapse.followsLight = true
        // Three stops darker within 24 photos.
        await camera.setLight(stops: 0, perPhoto: -0.125)
        (model.plan.seriesFrames, model.plan.intervalSeconds, model.plan.delaySeconds, model.plan.intervalMovie) = (24, 0.35, 0, false)
        let before = try #require(model.setting(.shutterSpeed).flatMap { ShutterSpeed.seconds($0.value) })
        model.startInterval()
        try await eventually("finished", within: .seconds(60)) { !model.isSequenceRunning && model.waitingCopies == 0 && model.status.contains("finished") }
        let shutter = try #require(model.setting(.shutterSpeed).flatMap { ShutterSpeed.seconds($0.value) }), iso = try #require(model.setting(.iso).flatMap { Double($0.value) })
        let gained = ExposureRamp.stops(seconds: shutter, iso: iso) - ExposureRamp.stops(seconds: before, iso: 400)
        #expect(gained > 1.3 && gained < 3.2, "gained \(gained)")
        await model.shutdown()
    }

    // MARK: - Delivering

    @Test func filmIsDeliveredWithoutNumbersToo() async throws {
        let folder = root.appending(path: Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let exif: [CFString: Any] = [kCGImagePropertyExifBodySerialNumber: "SERIAL123", kCGImagePropertyExifCameraOwnerName: "Jane Doe", kCGImagePropertyExifLensSerialNumber: "LENS9"]
        try StudioScene(width: 480, height: 320).frame(StudioScene.Look(focus: 13, aperture: 4, iso: 100, seed: 1)).write(to: folder.appending(path: "IMG_0001.JPG"), as: .jpeg, properties: [kCGImagePropertyExifDictionary: exif])
        model.session.refresh()
        await model.session.opened()
        let shot = try #require(model.session.items.first?.shot)
        func export(film: Bool, pixels: Int, quality: Double) async throws -> (text: String, bytes: Int, files: [String]) {
            model.setFilm([shot], isFilm: film)
            let target = root.deletingLastPathComponent().appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            var settings = ExportSettings()
            (settings.kind, settings.pixels, settings.isPrivate, settings.quality) = (.jpeg, pixels, true, quality)
            model.status = ""
            model.export([shot], settings, to: target)
            try await eventually("export") { !model.isMerging && model.status.hasPrefix("Copied") }
            let file = target.appending(path: "IMG_0001.jpg"), source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            return ("\(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) ?? [:] as CFDictionary)", try Data(contentsOf: file).count, try FileManager.default.contentsOfDirectory(atPath: target.filePath))
        }
        for film in [false, true] {
            for pixels in [0, 240] {
                let result = try await export(film: film, pixels: pixels, quality: 60)
                #expect(!result.text.contains("SERIAL123") && !result.text.contains("Jane Doe") && !result.text.contains("LENS9") && result.files == ["IMG_0001.jpg"], "film \(film), \(pixels) px")
            }
        }
        #expect(try await export(film: true, pixels: 0, quality: 100).bytes > export(film: true, pixels: 0, quality: 60).bytes)
        // Next to a RAW file of the same name, a copy would be taken for its JPEG.
        let target = root.deletingLastPathComponent().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data([1]).write(to: target.appending(path: "IMG_0001.CR3"))
        var settings = ExportSettings()
        settings.kind = .jpeg
        model.status = ""
        model.export([shot], settings, to: target)
        try await eventually("export") { !model.isMerging && model.status.hasPrefix("Copied") }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: target.filePath)) == ["IMG_0001.CR3", "IMG_0001-2.jpg"])
    }

    @Test func starsAreDeliveredFirst() async throws {
        try await connect(.studio)
        try await photos(3)
        #expect(model.deliverable.count == 3 && !model.deliversStars)
        let shots = model.session.visibleShots
        model.rate([shots[0].id], 4)
        #expect(model.deliverable == [shots[0].id] && model.deliversStars)
        model.session.filter = .all
    }

    // MARK: - Speed

    /// Version 0.8.0 compared every photo with all others whenever the menu bar was built, so a click on a scope took half a second with 3000 photos.
    @Test func manyPhotosDoNotSlowTheWindowDown() {
        func fill(_ count: Int) {
            var series = model.session.begin(.burst)
            for index in 0..<count {
                if index % 20 == 0 { series = model.session.begin(.burst) }
                _ = model.session.add(.photo, name: "IMG_\(index).CR3", detail: "", series: index % 3 == 0 ? nil : series, state: .onMac(root.appending(path: "IMG_\(index).CR3")))
            }
        }
        fill(4000)
        _ = model.session.groups
        // The sanitizers make everything several times slower. Comparing all with all would still be far beyond the limit.
        let slowness = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__tsan_init") == nil && dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__asan_init") == nil ? 1 : 5
        /// The middle of five attempts, so that a busy Mac does not decide.
        func time(_ body: () -> Void) -> Duration { (0..<5).map { _ in ContinuousClock().measure(body) }.sorted()[2] }
        // Everything the menu bar and the guide ask for with every change. Comparing all with all would take many seconds here.
        for marks in [false, true] {
            if marks { model.markAll() }
            #expect(time { _ = (model.hasDeliverable, model.hasChosenFilm, model.chosen, model.rejected, model.selectedSeries) } < .milliseconds(150) * slowness, "menu bar, marked \(marks)")
            #expect(time { _ = (model.deliverable, model.deliversStars) } < .milliseconds(200) * slowness, "delivering, marked \(marks)")
        }
        #expect(model.deliverable.count == 4000 && model.hasDeliverable && !model.hasChosenFilm)
        model.begin(.interview)
        #expect(time { for step in Workflow.interview.steps { _ = model.state(of: step) } } < .milliseconds(150) * slowness)
        model.begin(.studio)
        #expect(time { for step in Workflow.studio.steps { _ = model.state(of: step) } } < .milliseconds(150) * slowness)
    }

    /// The guide, the bar below the picture and the menus read `options`. A click on a scope must not lay them out again.
    @Test func theScopesHaveSettingsOfTheirOwn() throws {
        final class Flag: @unchecked Sendable { var isRaised = false }
        func touches(_ change: () -> Void) -> Bool {
            let flag = Flag()
            withObservationTracking { _ = (model.options, model.shownOptions, Aid.allCases.map { model.binding($0).wrappedValue }, model.checks, Workflow.interview.steps.map(model.state)) } onChange: { flag.isRaised = true }
            change()
            return flag.isRaised
        }
        model.begin(.interview)
        #expect(!touches { model.measuring.enlarge() } && !touches { model.measuring.vectorRange = .middle } && !touches { model.measuring.vectorAfterLUT = false } && !touches { model.scopeSettings.showsSkinLine.toggle() })
        #expect(touches { model.options.zebra.toggle() })
        // They still reach the measurement, and survive the next start.
        #expect(model.measuring.applied(to: model.options).vectorZoom == 2 && model.measuring.applied(to: model.options).zebra == model.options.zebra)
        #expect(try AppModel(defaults: defaults).measuring == model.measuring)
        // Version 0.8.0 kept them with the other options, and 0.7.0 had none.
        let old = try temporaryDefaults()
        old.set(try JSONEncoder().encode(AnalysisOptions(vectorZoom: 4, vectorRange: .shadows, vectorAfterLUT: false, waveformAfterLUT: true)), forKey: "analysis")
        let migrated = try AppModel(defaults: old).measuring
        #expect(migrated.vectorZoom == 4 && migrated.vectorRange == .shadows && !migrated.vectorAfterLUT && migrated.waveformAfterLUT)
        #expect(try AppModel(defaults: temporaryDefaults()).measuring == ScopeMeasuring())
        #expect(try JSONDecoder().decode(ScopeMeasuring.self, from: Data(#"{"vectorZoom":0}"#.utf8)).vectorZoom == 1)
    }

    // MARK: - Window

    @Test func aRunningClipAlwaysHasItsButton() async throws {
        try await connect(.scene)
        model.toggleRecording()
        try await eventually("recording") { model.isRecording }
        for workflow in [Workflow.review, .monitor, .liveMovie] {
            model.begin(workflow)
            #expect(model.primary == .clip, "\(workflow)")
        }
        model.toggleRecording()
        try await eventually("stopped") { !model.isRecording }
        #expect(model.primary == .macRecording)
    }

    @Test func thePictureAloneGivesBackWhatWasThere() {
        model.begin(.scene)
        (model.showsTools, model.showsFilmstrip, model.showsScopes) = (true, true, false)
        model.togglePictureOnly()
        #expect(!model.showsTools && !model.showsFilmstrip && !model.showsScopes)
        model.moveStep(1)
        #expect(model.showsTools)
        model.showsTools = false
        model.togglePictureOnly()
        #expect(model.showsTools && model.showsFilmstrip && !model.showsScopes)
    }

    @Test func workCountsAsDone() async throws {
        try await connect(.studio)
        #expect(model.state(of: .shoot) == .open)
        try await photos(1)
        #expect(model.state(of: .shoot) == .done)
        // In VIDEO (Cinema), suggestions say nothing before the project is right.
        try await connect(.scene)
        #expect(model.state(of: .settings) != .done)
        model.finish(.plan)
        model.applyChecks()
        try await eventually("settings") { model.state(of: .settings) == .done }
    }

    @Test func absurdNumbersAreHarmless() throws {
        model.begin(.timeLapse)
        model.workflowSettings.timeLapse.eventMinutes = 1e25
        model.workflowSettings.timeLapse.movieSeconds = 1e25
        model.planTimeLapse()
        _ = (model.seriesSeconds, model.primaryCaption, model.seriesWarnings, model.workflowSettings.timeLapse.speedUp)
        model.begin(.night)
        model.plan.exposureSeconds = 1e25
        model.workflowSettings.trailMinutes = 1e25
        model.planTrails()
        _ = (model.primaryCaption, model.longExposure, model.checks)
        model.begin(.macro)
        (model.workflowSettings.macro.depth, model.workflowSettings.macro.magnification) = (1e25, 5)
        #expect(model.stackPhotos?.needed == 500 && AppModel.length(1e-25) == "1/1000000000 s" && !AppModel.length(1e25).isEmpty)
        // Saved with these numbers, the app still opens.
        #expect(try AppModel(defaults: defaults).workflowSettings.macro.depth == 1e25)
    }
}
