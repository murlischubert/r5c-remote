import CameraCore
import FilmScan
import Foundation
import ImageIO
import Merging
import Monitoring
import Testing
@testable import R5CRemote

@MainActor
@Suite(.serialized)
struct WorkflowTests {
    private let defaults: UserDefaults
    private let model: AppModel
    private let root: URL

    init() throws {
        defaults = try temporaryDefaults()
        root = URL(filePath: try #require(defaults.string(forKey: "folder")))
        model = try AppModel(defaults: defaults)
    }

    private func connect(_ workflow: Workflow) async throws {
        model.begin(workflow)
        let side = workflow.mode ?? .photo
        model.select(connection: side == .photo ? .simulatedPhoto : .simulatedVideo)
        try await eventually("connected") { model.info?.mode == side && model.isLive }
    }

    private func set(_ key: SettingKey, _ value: String) async throws {
        model.set(try #require(model.setting(key)), to: value)
        try await eventually("\(key.rawValue) \(value)") { model.setting(key)?.value == value && model.status.contains(":") }
    }

    private func photos(_ count: Int) async throws {
        for _ in 0..<count {
            model.capture()
            try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.session.items.first?.url != nil }
        }
    }

    // MARK: - Definitions

    @Test func everyWorkflowIsComplete() {
        #expect(Set(Workflow.photo + Workflow.video + Workflow.both) == Set(Workflow.allCases) && Workflow.photo.count + Workflow.video.count + Workflow.both.count == Workflow.allCases.count)
        for workflow in Workflow.allCases {
            #expect(!workflow.title.isEmpty && !workflow.promise.isEmpty && !workflow.tools.isEmpty, "\(workflow)")
            #expect(Set(workflow.steps).count == workflow.steps.count && Set(workflow.tools).count == workflow.tools.count && Set(workflow.aids).count == workflow.aids.count, "\(workflow)")
            // The guide leads, except where everything is on the screen anyway.
            #expect((workflow.tools.first == .guide) == !workflow.steps.isEmpty, "\(workflow)")
            for step in workflow.steps { #expect(!workflow.title(of: step).isEmpty && workflow.text(of: step).hasSuffix(".") || workflow.text(of: step).hasSuffix("?"), "\(workflow) \(step)") }
            #expect(Set(workflow.steps.map(workflow.title)).count == workflow.steps.count, "\(workflow)")
            // Tools for the other side of the camera only stand in the way.
            if workflow.mode == .photo { #expect(!workflow.tools.contains(.cinema)) }
            if workflow.mode == .video { #expect(!workflow.tools.contains(.shooting) && !workflow.tools.contains(.film)) }
        }
        #expect(Set(Workflow.everything.tools) == Set(Tool.allCases.filter { $0 != .guide }) && Set(Workflow.everything.aids) == Set(Aid.allCases))
    }

    // MARK: - Choosing

    @Test func theAppBeginsWithTheQuestion() throws {
        #expect(model.showsHome && model.workflow == nil)
        model.begin(.timeLapse)
        #expect(!model.showsHome && model.tool == .guide && model.openStep == .connect)
        // The next time, the page is there again with the last one marked, unless somebody has switched that off.
        #expect(try AppModel(defaults: defaults).showsHome && AppModel(defaults: defaults).workflow == .timeLapse)
        model.skipsHome = true
        let next = try AppModel(defaults: defaults)
        #expect(!next.showsHome && next.workflow == .timeLapse && next.tool == .guide)
    }

    @Test func everyWorkflowKeepsItsLayout() {
        model.begin(.scene)
        #expect(model.showsScopes && !model.showsFilmstrip)
        model.showsScopes = false
        model.options.falseColor = true
        model.begin(.macro)
        #expect(!model.showsScopes && model.showsFilmstrip && model.options.peaking && !model.options.falseColor)
        model.goHome()
        model.begin(.scene)
        #expect(!model.showsScopes && model.options.falseColor && !model.options.peaking)
        model.begin(.review)
        #expect(model.workspace == .grid && model.primary == .none)
    }

    @Test func theSimulatorChangesSidesButARunningClipDoesNot() async throws {
        try await connect(.studio)
        model.begin(.interview)
        try await eventually("other side") { model.info?.mode == .video && model.isLive }
        model.toggleRecording()
        try await eventually("recording") { model.isRecording }
        model.begin(.macro)
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.isRecording && model.mode == .video && model.state(of: .connect) == .open)
        model.toggleRecording()
        try await eventually("stopped") { !model.isRecording }
    }

    @Test func filmIsOnlyScannedInItsWorkflow() async throws {
        try await connect(.film)
        #expect(model.film.settings.isOn)
        model.begin(.studio)
        #expect(!model.film.settings.isOn)
        try await photos(1)
        #expect(model.session.items.first?.film == nil)
    }

    @Test func hardwareIsNeverConnectedByItself() {
        for workflow in Workflow.allCases { model.begin(workflow) }
        #expect(model.connection == .none && !model.isConfirmingUSB && !model.isConnectingNetwork)
    }

    // MARK: - Guide

    @Test func stepsFollowTheWork() async throws {
        model.begin(.hdr)
        #expect(model.openStep == .connect && model.state(of: .connect) == .open)
        try await connect(.hdr)
        #expect(model.state(of: .connect) == .done)
        model.finish(.connect)
        #expect(model.openStep == .settings)
        guard case .attention = model.state(of: .settings) else { throw Failure.state }
        model.applyChecks()
        try await eventually("suggestions") { model.status == "All suggestions set" }
        #expect(model.state(of: .settings) == .done && ExposureMode(model.setting(.exposureMode)?.value) == .manual && model.setting(.aperture)?.value == "8")
        for step in Workflow.hdr.steps { model.finish(step) }
        #expect(model.openStep == nil)
        model.moveStep(1)
        #expect(model.openStep == .connect)
        model.moveStep(-1)
        #expect(model.openStep == .connect)
    }

    private enum Failure: Error { case state }

    // MARK: - Suggestions

    /// The settings of a real camera, as libgphoto2 names them.
    private func camera(_ values: [String: String]) -> [CameraSetting] {
        let lists = [
            "autoexposuremode": ["P", "TV", "AV", "Manual", "Bulb", "Fv"], "iso": ["Auto", "100", "200", "400", "800", "1600", "3200", "6400"], "aperture": ["1.4", "2", "2.8", "4", "5.6", "8", "11", "16"],
            "shutterspeed": ["30", "15", "1", "1/30", "1/60", "1/125", "1/160", "1/200", "1/250", "1/500", "1/1000", "1/4000"], "whitebalance": ["Auto", "AWB White", "Daylight", "Tungsten", "Flash", "Color Temperature"],
            "imageformat": ["Large Fine JPEG", "RAW", "cRAW", "RAW + Large Fine JPEG"], "focusmode": ["One Shot", "AI Servo"],
        ]
        return lists.map { key, choices in CameraSetting(key: SettingKey(rawValue: key), label: key, group: "", value: values[key] ?? choices[0], choices: choices) }
    }

    @Test func suggestionsFitTheJob() throws {
        func suggested(_ workflow: Workflow, _ values: [String: String] = [:], exposure: Double? = nil, _ change: (inout WorkflowSettings) -> Void = { _ in }) -> [String: String] {
            var choices = WorkflowSettings()
            change(&choices)
            return Dictionary(uniqueKeysWithValues: StudioCheck.photo(for: workflow, choices, settings: camera(values), exposure: exposure).flatMap(\.changes).map { ($0.key.rawValue, $0.value) })
        }
        let flash = suggested(.studio, ["shutterspeed": "1/500", "autoexposuremode": "Manual"])
        #expect(flash == ["shutterspeed": "1/160", "iso": "100", "whitebalance": "Flash", "imageformat": "RAW"])
        // Both files are RAW too, a fixed white balance stays, and 1/200 still works with flash.
        #expect(suggested(.studio, ["shutterspeed": "1/200", "autoexposuremode": "Manual", "iso": "200", "whitebalance": "Daylight", "imageformat": "RAW + Large Fine JPEG"]).isEmpty)
        #expect(suggested(.studio, ["autoexposuremode": "AV", "iso": "Auto", "whitebalance": "Daylight", "imageformat": "cRAW"]) { $0.light = .window }.isEmpty)
        #expect(suggested(.action, ["shutterspeed": "1/125"]) == ["autoexposuremode": "TV", "shutterspeed": "1/1000", "focusmode": "AI Servo"])
        #expect(suggested(.action, ["shutterspeed": "1/4000", "autoexposuremode": "Manual", "focusmode": "AI Servo"]).isEmpty)
        #expect(suggested(.macro, ["aperture": "16", "autoexposuremode": "Manual", "iso": "100", "whitebalance": "Flash", "imageformat": "RAW"]) == ["aperture": "5.6"])
        // Longer than the camera can do by itself.
        #expect(suggested(.night, ["autoexposuremode": "Manual"], exposure: 120)["autoexposuremode"] == "Bulb" && suggested(.night, exposure: 13)["autoexposuremode"] == "Manual")
        #expect(suggested(.night, exposure: 13)["aperture"] == nil && suggested(.night, ["aperture": "8"], exposure: 13)["aperture"] == "1.4")
        // The exposure has to leave time for saving.
        #expect(suggested(.timeLapse, ["shutterspeed": "15", "autoexposuremode": "Manual"])["shutterspeed"] != nil && suggested(.timeLapse, ["shutterspeed": "1", "autoexposuremode": "Manual"])["shutterspeed"] == nil)
        // “AWB White” is automatic too.
        #expect(suggested(.timeLapse, ["whitebalance": "AWB White"])["whitebalance"] == "Daylight")
        for workflow in Workflow.photo {
            for check in StudioCheck.photo(for: workflow, WorkflowSettings(), settings: camera([:]), exposure: 10) {
                #expect(!check.reason.isEmpty && !check.target.isEmpty)
                for change in check.changes { #expect(camera([:]).first { $0.key == change.key }?.choices.contains(change.value) == true, "\(workflow) \(change.value)") }
            }
        }
        // A setting the camera does not have is no suggestion.
        #expect(StudioCheck.photo(for: .studio, WorkflowSettings(), settings: []).isEmpty)
    }

    @Test func everySuggestionCanBeTakenOver() async throws {
        try await connect(.studio)
        for workflow in Workflow.photo {
            model.begin(workflow)
            if workflow == .night { model.planNight() }
            model.status = ""
            model.applyChecks()
            try await eventually("\(workflow)") { model.status == "All suggestions set" }
            #expect(model.checks.allSatisfy { $0.state == .fits } && model.errorText == nil, "\(workflow)")
        }
    }

    // MARK: - Main button

    @Test func theMainButtonDoesTheJob() async throws {
        try await connect(.studio)
        let actions = Workflow.photo.map { workflow in
            model.begin(workflow)
            return model.primary
        }
        #expect(actions == [.photo, .burst, .stack, .bracket, .longExposure, .interval, .photo, .photo, .macRecording])
        model.begin(.night)
        model.workflowSettings.night = .trails
        // Another subject, as the guide does it.
        model.planNight(isNew: true)
        #expect(model.primary == .interval && model.plan.drawsTrails && model.plan.exposureSeconds == 30)
        try await connect(.scene)
        for workflow in Workflow.video {
            model.begin(workflow)
            #expect(model.primary == .clip)
        }
        model.begin(.everything)
        #expect(model.primary == .clip)
    }

    @Test func aTimeLapseComesFromItsPlan() async throws {
        try await connect(.timeLapse)
        #expect(model.plan.seriesFrames == 250 && model.plan.intervalSeconds == 7.2 && model.plan.intervalMovie && !model.plan.usesLongExposure)
        // Very short, so that the test does not wait.
        model.workflowSettings.timeLapse = TimeLapsePlan(eventMinutes: 0.01, movieSeconds: 0.2, framesPerSecond: 25)
        model.planTimeLapse()
        model.plan.delaySeconds = 0
        #expect(model.plan.seriesFrames == 5 && model.primaryProblem == nil)
        model.startPrimary()
        try await eventually("movie", within: .seconds(60)) { model.session.items.first?.kind == .movie && model.isIdle }
        #expect(model.session.groups.last?.series?.kind == .interval && model.session.items.first?.detail.contains("25 fps") == true)
    }

    @Test func nightsAreWorkedOut() async throws {
        try await connect(.night)
        model.workflowSettings.focalLength = 14
        try await set(.aperture, "2.8")
        model.planNight()
        // 16.4 s by the rule, so the next shorter speed of the camera.
        #expect(model.plan.exposureSeconds == 15 && model.plan.seriesFrames == 1 && model.longExposure?.speed == "15")
        model.workflowSettings.focalLength = 200
        model.planNight()
        #expect(model.plan.exposureSeconds == 1)
    }

    @Test func seriesWarnBeforeTheyFail() {
        model.plan.intervalSeconds = 2
        #expect(model.seriesWarnings.isEmpty)
        model.update([
            CameraSetting(key: SettingKey(rawValue: "availableshots"), label: "", group: "", value: "80", choices: [], isReadOnly: true),
            CameraSetting(key: .battery, label: "", group: "", value: "75%", choices: [], isReadOnly: true),
            CameraSetting(key: .shutterSpeed, label: "", group: "", value: "5", choices: ["5"]),
        ])
        model.plan.seriesFrames = 3000
        #expect(model.seriesWarnings.count == 3 && model.seriesWarnings[0].contains("80") && model.seriesWarnings[2].contains("5 s"))
    }

    // MARK: - Stop motion

    @Test func framesBelongToOneMovie() async throws {
        try await connect(.stopMotion)
        #expect(model.showsOverlay && model.overlaySource == .lastPhoto && !model.hasOverlay)
        try await photos(3)
        let movie = try #require(model.animation)
        #expect(model.animationFrames == 3 && model.session.shots(of: movie).count == 3 && model.session.series[movie]?.kind == .animation)
        try await eventually("last frame shines through") { model.hasOverlay }
        // A frame that went wrong is left out, and the photo stays.
        model.rejectLastFrame()
        #expect(model.animationFrames == 2 && model.session.shots(of: movie).count == 3)
        try await photos(1)
        #expect(model.animationFrames == 3)
        model.playFrames(of: movie)
        try await eventually("preview") { model.status.hasPrefix("Playing 3 frames") && model.viewing == .flipbook(movie) }
        // The next frame ends the preview.
        try await photos(1)
        #expect(model.viewing == .live && model.animationFrames == 4)
        model.merge(movie, .movie(model.plan.movie, .animation))
        try await eventually("movie", within: .seconds(60)) { model.session.items.first?.kind == .movie }
        let made = try #require(model.session.items.first)
        #expect(made.detail.hasPrefix("Stop-motion from 4 photos") && made.name.contains("-Animation") && made.series == movie)
        model.animation = nil
        try await photos(1)
        #expect(model.animation != movie && model.animationFrames == 1)
        // Photos of other jobs are single ones again.
        model.begin(.studio)
        try await photos(1)
        #expect(model.session.items.first?.series == nil && !model.showsOverlay)
    }

    @Test func animationsAreRecognizedInAFolder() throws {
        #expect(MergedName("IMG_0001-Animation")?.kind == .animation && MergedName("IMG_0001-Animation-2")?.first == "IMG_0001")
        let kind = try JSONDecoder().decode([PhotoSeries.Kind].self, from: Data(#"["Stop Motion","Burst"]"#.utf8))
        #expect(kind == [.animation, .burst])
    }

    // MARK: - Presets

    @Test func presetsBringTheSettingsBack() async throws {
        try await connect(.studio)
        for (key, value) in [(SettingKey.exposureMode, "Manual"), (.iso, "200"), (.aperture, "8"), (.shutterSpeed, "1/160"), (.whiteBalance, "Flash")] { try await set(key, value) }
        model.savePreset(named: "  Studio left ")
        let preset = try #require(model.presets.first)
        #expect(preset.name == "Studio left" && preset.values["aperture"] == "8" && preset.values["batterylevel"] == nil && preset.summary(model.settings) == "M · ISO 200 · 1/160 · f/8")
        for (key, value) in [(SettingKey.iso, "3200"), (.aperture, "2.8"), (.exposureMode, "AV")] { try await set(key, value) }
        model.apply(preset)
        try await eventually("preset") { model.status == "Preset “Studio left” is set" }
        #expect(model.setting(.iso)?.value == "200" && model.setting(.aperture)?.value == "8" && model.setting(.exposureMode)?.value == "Manual" && model.setting(.shutterSpeed)?.value == "1/160")
        // The same name replaces the old one, and it is there after the next start.
        model.savePreset(named: "Studio left")
        #expect(model.presets.count == 1 && (try? AppModel(defaults: defaults).presets) == model.presets)
        // It says nothing about the other side of the camera.
        try await connect(.scene)
        #expect(model.fittingPresets.isEmpty)
        model.apply(preset)
        #expect(model.setting(.iso)?.value == "800")
    }

    // MARK: - Handing over

    @Test func originalsAreHandedOverWithoutOverwriting() async throws {
        try await connect(.studio)
        try await photos(3)
        model.session.rate(shot: model.session.items[0].shot, -1)
        #expect(model.deliverable.count == 2)
        let target = root.deletingLastPathComponent().appending(path: "client", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: target.appending(path: "SIM_0001.JPG"))
        model.export(model.deliverable, ExportSettings(), to: target)
        try await eventually("copied") { !model.isMerging && model.status.hasPrefix("Copied 2 photos") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted() == ["SIM_0001-2.JPG", "SIM_0001.JPG", "SIM_0002.JPG"])
        #expect(try Data(contentsOf: target.appending(path: "SIM_0001.JPG")) == Data("mine".utf8))
        let original = try #require(model.session.items.first { $0.name == "SIM_0002.JPG" }?.url)
        #expect(try Data(contentsOf: original) == Data(contentsOf: target.appending(path: "SIM_0002.JPG")))
    }

    @Test func smallJPEGsAreMadeUpright() async throws {
        try await connect(.studio)
        try await photos(1)
        let shot = model.session.items[0].shot
        model.rotate([shot], by: 1)
        let target = root.deletingLastPathComponent().appending(path: "web", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var settings = ExportSettings()
        (settings.kind, settings.pixels, settings.quality) = (.jpeg, 1080, 80)
        model.export([shot], settings, to: target)
        try await eventually("copied") { !model.isMerging && model.status.hasPrefix("Copied 1 photo") }
        let source = try #require(CGImageSourceCreateWithURL(target.appending(path: "SIM_0001.jpg") as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 1080 && properties[kCGImagePropertyPixelWidth] as? Int == 720 && (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        #expect((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifFNumber] as? Double == 4)
        // The choices are there the next time.
        #expect(model.exportSettings == settings)
    }

    @Test func nothingIsHandedOverToACard() async throws {
        try await connect(.studio)
        try await photos(1)
        let card = root.deletingLastPathComponent().appending(path: "card/DCIM/100EOSR5", directoryHint: .isDirectory)
        // The rule itself, because a test cannot plug in a card.
        #expect(PhotoLibrary.isCard(["/", "Volumes", "EOS", "DCIM", "100"], volume: ["/", "Volumes", "EOS"], content: ["DCIM"], own: ["/", "Users", "a"]))
        #expect(!PhotoLibrary.isCard(card, own: root))
    }

    // MARK: - Finding

    @Test func functionsAreFoundByOtherWords() async throws {
        try await connect(.studio)
        let items = model.paletteItems { _ in }
        #expect(Set(items.map(\.id)).count == items.count)
        func first(_ query: String) -> String? { items.enumerated().compactMap { index, item in item.rank(query).map { (item.title, $0, index) } }.min { ($0.1, $0.2) < ($1.1, $1.2) }?.0 }
        for (text, title) in [("time", "Time-Lapse"), ("zeb", "Zebra"), ("onion", "Stop Motion"), ("layout", "Overlay"), ("export", "Deliver Photos…"), ("hand over", "Deliver Photos…"), ("false", "False Color")] { #expect(first(text) == title, "\(text)") }
        #expect(first("nits") != nil)
        #expect(first("white balance") == "White balance" && first("qqq") == nil && first("client folder") == nil)
        try #require(items.first { $0.title == "Zebra" }).run()
        #expect(model.options.zebra != Workflow.studio.layout.zebra)
        try #require(items.first { $0.title == "Cinema Setup" }).run()
        #expect(model.tool == .cinema && !model.showsHome)
    }

    @Test func thePictureCanHaveTheWholeWindow() {
        model.begin(.scene)
        model.togglePictureOnly()
        #expect(!model.showsTools && !model.showsScopes && !model.showsFilmstrip)
        model.togglePictureOnly()
        #expect(model.showsTools && model.showsScopes && !model.showsFilmstrip)
    }

    @Test func timesAreWrittenForPeople() {
        #expect([0.004, 0.25, 0.5, 7.2, 60, 1795, 3600, 4320].map(AppModel.length) == ["1/250 s", "1/4 s", "0.5 s", "7.2 s", "1 min", "29 min 55 s", "1 h", "1 h 12 min"])
        #expect(AppModel.duration(0.25) == "0.3 s" || AppModel.duration(0.25) == "0.2 s")
        #expect(AppModel.duration(.infinity) == "277777 h 46 min" && AppModel.length(-3) == "0 s")
    }
}

/// Measuring log and HDR signals.
@MainActor
@Suite(.serialized)
struct SignalTests {
    @Test func theSpotMeterReadsEverySignal() throws {
        func reading(_ curve: SignalCurve, _ space: SignalSpace, _ light: Double, lut: CubeLUT? = nil) -> SpotReading {
            SpotReading(level: SIMD3(repeating: curve.level(ofLight: light)), curve: curve, space: space, lut: lut)
        }
        #expect(reading(.rec709, .bt709, 0.18).text == "41% · 0.0 stops" && reading(.canonLog3, .cinemaGamut, 0.72).text == "55% · +2.0 stops")
        #expect(reading(.pq, .bt2020, 0.18).text == "38% · 26 nits · 0.0 stops" && reading(.hlg, .bt2020, 1).text == "75% · 203 nits · +2.5 stops")
        #expect(reading(.rec709, .bt709, 1).text == "100% · clipped" && reading(.rec709, .bt709, 0.18).skin == nil)
        // The same skin has the same hue in every signal. With a LUT, its tone curve turns the hue a little.
        let skin = [0.42, 0.225, 0.16], expected = SpotReading(level: SIMD3(skin.map(SignalCurve.rec709.level)), curve: .rec709, space: .bt709)
        #expect(expected.skin == "On the skin line", "\(expected.skinDeviation ?? 99)")
        for picture in ShootProject.pictures {
            // Rec. 709 light in the primaries of the signal: the inverse of what the app does.
            let light = solve(picture.space.toRec709, skin), level = light.map { picture.curve.level(ofLight: $0) }
            let plain = SpotReading(level: SIMD3(level[0], level[1], level[2]), curve: picture.curve, space: picture.space)
            #expect(abs(try #require(plain.skinDeviation) - expected.skinDeviation!) < 0.2, "\(picture.name): \(plain.skin ?? "–")")
            guard picture.curve.needsViewingLUT else { continue }
            let seen = SpotReading(level: SIMD3(level[0], level[1], level[2]), curve: picture.curve, space: picture.space, lut: .viewing(picture.curve, picture.space))
            #expect(abs(try #require(seen.skinDeviation) - expected.skinDeviation!) < 4, "\(picture.name): \(seen.skinDeviation ?? 99)")
        }
    }

    /// Three equations with three unknowns.
    private func solve(_ m: [[Double]], _ v: [Double]) -> [Double] {
        func det(_ a: [[Double]]) -> Double { a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0]) + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]) }
        return (0..<3).map { column in det(m.enumerated().map { row, line in line.enumerated().map { $0 == column ? v[row] : $1 } }) / det(m) }
    }

    @Test func theViewingLUTFollowsTheSignal() async throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.select(connection: .simulatedVideo)
        try await eventually("log") { model.isLive && model.activeLUT == .canonLog3 }
        for picture in ShootProject.pictures {
            model.choose(signal: picture)
            try await eventually("\(picture.name)") { model.activeLUT == LUTFile.viewing(picture.curve, picture.space) }
            #expect(model.options.curve == picture.curve && model.options.space == picture.space && model.project.picture == picture)
        }
        #expect(model.activeLUT == nil && model.errorText == nil)
    }

    /// Stills have the LUT already, and photos are no log pictures.
    @Test func finishedPicturesGetNoLUTAgain() async throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.select(connection: .simulatedVideo)
        try await eventually("log") { model.isLive && model.activeLUT == .canonLog3 && model.scopes != nil }
        model.grabStill()
        try await eventually("still") { model.session.items.first?.url != nil }
        let still = try #require(model.session.items.first), url = try #require(still.url), file = try #require(PixelFrame.load(url, maxPixelSize: 4096))
        model.show(still)
        try await eventually("shown") { model.viewing == .item(still.id) && model.renderer.monitorPicture?.width == file.width }
        try await Task.sleep(for: .milliseconds(150))
        let shown = try #require(model.renderer.monitorPicture)
        let worst = zip(shown.bgra, file.bgra).map { abs(Int($0) - Int($1)) }.max() ?? 255
        #expect(worst <= 2, "\(worst)")
        #expect(model.shownOptions.curve == .rec709 && model.waveformCurve == .rec709 && model.options.curve == .canonLog3)
        model.showLive()
        #expect(model.shownOptions.curve == .canonLog3)
    }

    @Test func projectsOfEarlierVersionsAreKept() throws {
        let old = Data(#"{"production":"Alps","camera":"B","frameRate":"24.00","format":"RAW LT","curve":"Canon Log 3","light":"50 Hz mains","usesHighBase":true,"kelvin":3200,"done":["power"]}"#.utf8)
        let project = try JSONDecoder().decode(ShootProject.self, from: old)
        #expect(project.production == "Alps" && project.camera == "B" && project.space == .cinemaGamut && project.captureRate == nil && project.done == [.power] && project.kelvin == 3200)
        #expect(try JSONDecoder().decode(ShootProject.self, from: Data(#"{"curve":"Rec.709"}"#.utf8)).space == .bt709)
        #expect(try JSONDecoder().decode(ShootProject.self, from: JSONEncoder().encode(project)) == project)
    }

    @Test func slowMotionSetsTheShutter() {
        var project = ShootProject(frameRate: "25.00")
        project.captureRate = 100
        #expect(project.slowdown == 4 && project.shutterAngle == 180)
        project.light = .mains50
        // At 100 frames per second, a whole flash of 1/100 s needs the whole frame.
        #expect(project.shutterAngle == 360)
        for rate in ShootProject.frameRates {
            for format in ShootProject.formats {
                for (frame, fastest) in SlowMotion.frames(for: format) {
                    let rates = SlowMotion.rates(for: rate, format: format, frame: frame), normal = Int((Double(rate) ?? 0).rounded())
                    #expect(rates == rates.sorted() && Set(rates).count == rates.count && !rates.contains(normal) && rates.allSatisfy { $0 >= 1 && $0 <= fastest }, "\(rate) \(format) \(frame)")
                }
            }
        }
        #expect(BodyStep.speed.text(project).contains("100") && BodyStep.picture.text(ShootProject(curve: .pq, space: .bt2020)).contains("C3"))
    }

    @Test func scalesFitTheirSignal() {
        for curve in SignalCurve.allCases {
            for scale in ScopeScale.allCases where scale.fits(curve) {
                let marks = scale.marks(for: curve)
                #expect(marks.count >= 4 && zip(marks, marks.dropFirst()).allSatisfy { $0.level < $1.level } && marks.allSatisfy { (0...1).contains($0.level) }, "\(curve) \(scale)")
            }
        }
        #expect(!ScopeScale.nits.fits(.canonLog3) && ScopeScale.nits.fits(.pq))
        #expect(ScopeScale.code.marks(for: .rec709).first?.label == "64" && ScopeScale.stops.marks(for: .canonLog3).first { $0.label == "0" }.map { abs($0.level - 0.328) < 0.001 } == true)
    }
}
