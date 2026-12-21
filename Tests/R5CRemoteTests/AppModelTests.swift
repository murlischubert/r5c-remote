import AVFoundation
import CameraCore
import Merging
import Monitoring
import os
import Testing
@testable import R5CRemote

/// Waits for a condition instead of a fixed time. Merging gets a longer `limit`, because it is many times slower with the thread sanitizer.
@MainActor
func eventually(_ what: Comment, within limit: Duration = .seconds(10), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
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
        model.selectNeighbor(-1)
        try await eventually("older photo") { model.viewing == .item(model.session.items[1].id) }
        model.selectNeighbor(-1)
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
        try await Task.sleep(for: .milliseconds(1500))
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
        #expect(model.session.items.map(\.detail) == ["ISO 400 · 1/30 · f/4 · +2 EV", "ISO 400 · 1/125 · f/4 · 0 EV", "ISO 400 · 1/500 · f/4 · −2 EV"])
        #expect(model.setting(.shutterSpeed)?.value == "1/125")
    }

    @Test func focusStackReportsProgressAndFinishes() async throws {
        try await connect(.simulatedPhoto)
        model.plan.focusFrames = 3
        model.plan.settleSeconds = 0
        model.startFocusStack()
        #expect(!model.isIdle)
        try await eventually("sequence finished") { !model.isSequenceRunning }
        #expect(model.progress?.completed == 3)
        #expect(model.session.items.count == 3)
        #expect(model.status == "Focus bracket finished: 3 frames")
    }

    @Test func switchingCameraStopsSequence() async throws {
        try await connect(.simulatedPhoto)
        model.plan.delaySeconds = 0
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

    // MARK: - Bursts, brackets and series

    @Test func holdingTheReleaseMakesOneSeries() async throws {
        try await connect(.simulatedPhoto)
        model.plan.burstMode = "Super high speed continuous shooting"
        model.beginBurst()
        #expect(model.isBursting && !model.isIdle)
        try await eventually("several photos") { model.burstCount >= 4 }
        model.endBurst()
        try await eventually("finished") { model.status.hasPrefix("Burst finished") }
        let group = try #require(model.session.groups.last)
        #expect(model.session.groups.count == 1 && group.series?.kind == .burst)
        #expect(group.shots.count == model.burstCount && group.shots.count >= 4)
        // In the order they were taken, and the drive mode is back.
        #expect(group.shots.map(\.lead.name) == group.shots.map(\.lead.name).sorted())
        #expect(model.setting(.driveMode)?.value == "Single")
        #expect(model.isIdle && model.errorText == nil)
    }

    @Test func shortPressStillTakesAPhoto() async throws {
        try await connect(.simulatedPhoto)
        model.beginBurst()
        model.endBurst()
        try await eventually("finished") { model.status.hasPrefix("Burst finished") }
        #expect(model.session.items.count >= 1)
    }

    @Test func disconnectingLetsGoOfTheRelease() async throws {
        try await connect(.simulatedPhoto)
        model.beginBurst()
        try await eventually("shooting") { model.burstCount > 0 }
        model.select(connection: .none)
        try await eventually("disconnected") { model.info == nil && model.isIdle }
        #expect(model.errorText == nil)
    }

    @Test func seriesUseSingleShooting() async throws {
        try await connect(.simulatedPhoto)
        model.set(try #require(model.setting(.driveMode)), to: "Continuous high speed")
        try await eventually("set") { model.status == "Drive mode: High speed" }
        model.startBracket()
        try await eventually("switched") { model.setting(.driveMode)?.value == "Single" }
        #expect(model.isSequenceRunning)
        try await eventually("finished") { model.isIdle }
        #expect(model.setting(.driveMode)?.value == "Continuous high speed")
        #expect(model.session.items.count == 3)
    }

    @Test func bracketIsMergedInTheBackground() async throws {
        try await connect(.simulatedPhoto)
        model.plan.mergesExposures = true
        model.plan.savesLight = true
        model.session.showsNewPhotos = true
        model.startBracket()
        try await eventually("merged", within: .seconds(90)) { model.session.items.first?.kind == .merged }
        let item = try #require(model.session.items.first), url = try #require(item.url)
        #expect(item.name == "SIM_0001-HDR.tif" && item.detail == "HDR from 3 frames")
        #expect(FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("exr").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).allSatisfy { !$0.contains(".part") })
        // Frames and result are one group.
        let group = try #require(model.session.groups.last)
        #expect(group.series?.kind == .bracket && group.shots.count == 4)
        #expect(model.session.shots(of: try #require(group.series).id).count == 3)
        try await eventually("result shown") { model.viewing == .item(item.id) }
    }

    @Test func mergingLaterCopiesWhatIsMissing() async throws {
        try await connect(.simulatedPhoto)
        model.session.copiesPhotos = false
        model.session.mergesToJPEG = true
        model.plan.focusFrames = 3
        model.plan.settleSeconds = 0
        model.startFocusStack()
        try await eventually("finished") { model.isIdle && model.session.items.count == 3 }
        #expect(model.session.items.allSatisfy { $0.state == .onCard })
        let series = try #require(model.selectedSeries)
        model.merge(series.id, try #require(model.recipes(for: series).first).recipe)
        try await eventually("merged", within: .seconds(90)) { model.session.items.first?.kind == .merged }
        #expect(model.session.items.first?.name == "SIM_0001-Focus.jpg")
    }

    @Test func stoppedTimeLapseStillBecomesAMovie() async throws {
        try await connect(.simulatedPhoto)
        model.plan.seriesFrames = 500
        model.plan.intervalSeconds = 0.01
        model.plan.delaySeconds = 0
        model.plan.intervalMovie = true
        model.startInterval()
        try await eventually("some photos") { (model.progress?.completed ?? 0) >= 4 }
        model.cancelSequence()
        try await eventually("movie", within: .seconds(90)) { model.session.items.first?.kind == .movie }
        #expect(model.session.items.first?.name == "SIM_0001-Timelapse.mov")
        #expect(model.session.groups.count == 1)
    }

    @Test func longExposureNeedsBulbAboveThirtySeconds() async throws {
        try await connect(.simulatedPhoto)
        model.plan.exposureSeconds = 20
        #expect(model.longExposure?.speed == "20")
        model.plan.exposureSeconds = 60
        #expect(model.longExposure == nil)
        model.set(try #require(model.setting(.exposureMode)), to: "Bulb")
        try await eventually("bulb") { model.settings.isBulb }
        #expect(model.longExposure?.exposure == .bulb(.seconds(60)))
        model.plan.exposureSeconds = 0.5
        model.plan.delaySeconds = 0
        model.startLongExposure()
        try await eventually("exposing") { if case .exposing = model.phase { true } else { false } }
        try await eventually("finished") { model.status == "Long exposure finished" }
        #expect(model.session.items.first?.detail == "ISO 400 · 0.5 s · f/4")
        #expect(model.session.groups.last?.series == nil)
    }

    @Test func focusRangeIsMeasuredInOneStepSize() async throws {
        try await connect(.simulatedPhoto)
        func drive(_ direction: FocusDirection, _ size: FocusStepSize, _ count: Int) async throws {
            let goal = model.focusMarks.position + (size == model.plan.stepSize ? (direction == .far ? count : -count) : 0)
            for _ in 0..<count { model.driveFocus(direction, size) }
            try await eventually("moved") { model.focusMarks.position == goal }
        }
        model.plan.focusStep = "medium"
        try await drive(.near, .medium, 2)
        model.markFocus(.near)
        try await drive(.far, .medium, 6)
        model.markFocus(.far)
        try await drive(.near, .medium, 1)
        #expect(model.focusMarks.range == -2...4)
        #expect(model.focusStack.range == 6 && model.focusStack.approach == 5)
        model.plan.focusesNear = true
        #expect(model.focusStack.approach == 1)
        // A move of unknown length makes the count worthless.
        model.driveFocus(.far, .large)
        try await eventually("cleared") { model.focusMarks.range == nil }
    }

    @Test func finishAndQuitWaitsForTheMerge() async throws {
        try await connect(.simulatedPhoto)
        model.plan.mergesExposures = true
        model.startBracket()
        try await eventually("finished") { model.isIdle && model.isMerging }
        await model.shutdown(finishingCopies: true)
        #expect(model.session.items.first?.kind == .merged && !model.isMerging)
    }

    @Test func driveModeIsBackBeforeTheCameraIsLetGo() async throws {
        let camera = SimulatedCamera(mode: .photo)
        let model = try AppModel(defaults: defaults) { _ in camera }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        model.beginBurst()
        try await eventually("shooting") { model.burstCount > 0 }
        #expect(model.setting(.driveMode)?.value == "Continuous high speed")
        await model.shutdown()
        _ = try await camera.connect()
        #expect(try await camera.settings().first { $0.key == .driveMode }?.value == "Single")
    }

    /// The bracket has to wait until the files of the burst are in, otherwise they would be taken for its frames.
    @Test func bracketRightAfterABurstGetsItsOwnPhotos() async throws {
        try await connect(.simulatedPhoto)
        model.beginBurst()
        try await eventually("shooting") { model.burstCount >= 3 }
        model.endBurst()
        try await eventually("let go") { model.isIdle }
        model.startBracket()
        try await eventually("finished") { model.isIdle && model.status.hasPrefix("Exposure bracket finished") }
        let groups = model.session.groups
        #expect(groups.map { $0.series?.kind } == [.burst, .bracket])
        #expect(groups.last?.shots.count == 3 && groups.last?.shots.allSatisfy { $0.lead.detail.hasSuffix("EV") } == true)
    }

    @Test func longSeriesStayCompleteAndFast() {
        let store = model.session, series = store.begin(.interval), clock = ContinuousClock()
        for index in 0..<12_000 { store.add(.photo, name: "IMG_\(index).CR3", detail: "", series: index < 8000 ? series : nil, state: .onCard) }
        #expect(store.shots(of: series).count == 8000)
        var sections: [ShotGroup] = []
        let time = clock.measure { sections = store.sections }
        #expect(sections.map(\.shots.count) == [8000, 4000])
        #expect(time < .seconds(1), "\(time)")
        // Asking again costs nothing until something changes.
        #expect(clock.measure { for _ in 0..<100 { _ = store.groups.count } } < .milliseconds(50))
    }

    @Test func holdingAnArrowKeyEndsAtTheRightPhoto() async throws {
        try await connect(.simulatedPhoto)
        for expected in 1...6 {
            model.capture()
            try await eventually("captured") { model.isIdle && model.waitingCopies == 0 && model.session.items.count == expected }
        }
        for _ in 0..<5 { model.selectNeighbor(-1) }
        let shot = try #require(model.selectedShot)
        try await eventually("shown") { model.viewing == .item(shot.lead.id) }
        #expect(shot.lead.name == "SIM_0002.JPG")
    }

    @Test func rawAndJPEGAreOnePhoto() async throws {
        let camera = PairCamera()
        let model = try AppModel(defaults: defaults) { _ in camera }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        model.capture()
        try await eventually("captured") { model.isIdle && model.session.items.count == 2 }
        let shot = try #require(model.session.groups.first?.shots.first)
        #expect(model.session.groups.count == 1 && shot.items.count == 2)
        #expect(shot.lead.name == "IMG_1.JPG")
        // Stars are written next to the RAW file once it has been copied.
        try await eventually("copied") { model.waitingCopies == 0 }
        model.selection = shot.id
        model.rate(4)
        let raw = try #require(model.session.items.first { $0.isRAW }?.url), sidecar = Sidecar.url(for: raw)
        #expect(try String(contentsOf: sidecar, encoding: .utf8).contains("xmp:Rating=\"4\""))
        model.rate(-1)
        #expect(try String(contentsOf: sidecar, encoding: .utf8).contains("xmp:Rating=\"-1\""))
        // Settings of other programs are left alone.
        try Data("<other/>".utf8).write(to: sidecar)
        model.rate(2)
        #expect(try String(contentsOf: sidecar, encoding: .utf8) == "<other/>")
        model.session.filter = .stars(3)
        #expect(model.session.groups.isEmpty)
        model.session.filter = .keepers
        #expect(model.session.groups.count == 1)
    }

    @Test func collapsedSeriesCountAsOneStep() async throws {
        try await connect(.simulatedPhoto)
        model.startBracket()
        try await eventually("finished") { model.isIdle && model.waitingCopies == 0 && model.session.items.count == 3 }
        model.capture()
        try await eventually("captured") { model.isIdle && model.session.items.count == 4 }
        let series = try #require(model.session.groups.first?.series)
        #expect(model.session.visibleShots.count == 4)
        model.session.collapsed.insert(series.id)
        #expect(model.session.visibleShots.count == 2)
        model.selectNeighbor(1)
        model.selectNeighbor(-1)
        #expect(model.selectedSeries?.id == series.id)
    }

    @Test func seriesTilesUseTheWindow() {
        #expect(SeriesPane.cellWidth(count: 1, in: CGSize(width: 1000, height: 700)) > 900)
        let three = SeriesPane.cellWidth(count: 3, in: CGSize(width: 1000, height: 400))
        #expect(three > 300 && three < 330)
        #expect(SeriesPane.cellWidth(count: 200, in: CGSize(width: 1000, height: 400)) == 170)
    }

    @Test func freeSpaceOfOtherVolumes() {
        #expect(SessionStore.usableBytes(important: 0, plain: 500) == 500)
        #expect(SessionStore.usableBytes(important: 900, plain: 500) == 900)
        #expect(SessionStore.usableBytes(important: nil, plain: nil) == nil)
    }

    // MARK: - Movies from series

    @Test func everySeriesCanBecomeAMovie() async throws {
        try await connect(.simulatedPhoto)
        model.plan.movie = MovieSettings(framesPerSecond: 12, format: .hevc, size: .hd, order: .thereAndBack)
        (model.plan.focusFrames, model.plan.settleSeconds, model.plan.focusMovie) = (4, 0, true)
        model.startFocusStack()
        try await eventually("movie", within: .seconds(90)) { model.session.items.first?.kind == .movie }
        let movie = try #require(model.session.items.first)
        #expect(movie.name == "SIM_0001-FocusPull.mov" && movie.detail == "Focus pull from 4 photos · 12 fps · HEVC" && movie.series == model.session.groups.first?.series?.id)
        #expect(MergedName("SIM_0001-FocusPull")?.kind == .focus && MergedName("A-StopMotion-2")?.kind == .burst && MergedName("A-ExposureRamp")?.kind == .bracket)
        // Later, with other choices, from the context menu.
        model.askForMovie(try #require(movie.series))
        var request = try #require(model.movieRequest)
        #expect(request.photos == 4 && request.kind == .focus && request.settings == model.plan.movie)
        request.settings.format = .prores
        model.makeMovie(request)
        try await eventually("second movie", within: .seconds(90)) { model.session.items.first?.name == "SIM_0001-FocusPull-2.mov" }
        #expect(model.plan.movie.format == .prores && model.session.items.first?.detail.hasSuffix("ProRes 422") == true)
        // It plays in the viewer.
        model.workspace = .viewer
        model.select(try #require(model.session.groups.first?.shots.last))
        try await eventually("playing") { if case .movie = model.viewing { model.player != nil } else { false } }
        // Another photo stops the movie, with its sound.
        model.select(try #require(model.session.groups.first?.shots.first))
        try await eventually("photo shown") { if case .item = model.viewing { true } else { false } }
        #expect(model.player == nil)
        model.select(try #require(model.session.groups.first?.shots.last))
        try await eventually("playing again") { model.player != nil }
        model.showLive()
        #expect(model.player == nil && model.viewing == .live)
    }

    @Test func moviesNeedSpace() async throws {
        // Room for the photos, but not for anything else afterwards.
        let isFull = OSAllocatedUnfairLock(initialState: false)
        let model = try AppModel(defaults: defaults, freeSpace: { _ in isFull.withLock { $0 } ? 2_010_000_000 : 100_000_000_000 })
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.isIdle }
        model.startBracket()
        try await eventually("bracket") { model.isIdle && model.waitingCopies == 0 && model.session.items.count == 3 }
        isFull.withLock { $0 = true }
        model.merge(try #require(model.session.items.first?.series), .movie(model.plan.movie, .bracket))
        try await eventually("refused") { model.errorText != nil }
        #expect(model.errorText?.contains("not enough space") == true && !model.session.items.contains { $0.kind == .movie })
    }

    @Test func copiesStopBeforeTheDiskIsFull() async throws {
        let model = try AppModel(defaults: defaults, freeSpace: { _ in 500_000_000 })
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.isIdle }
        model.capture()
        try await eventually("failed") { if case .failed(let reason) = model.session.items.first?.state { reason.contains("space") } else { false } }
    }

    @Test func savedChoicesOfEarlierVersionsAreKept() throws {
        let old = #"{"burstMode":"","bracketFrames":5,"bracketThirds":3,"mergesExposures":true,"savesLight":false,"focusFrames":10,"focusesNear":false,"focusStep":"small","focusMoves":1,"settleSeconds":0.5,"returnsFocus":true,"mergesFocus":false,"seriesFrames":100,"intervalSeconds":5,"delaySeconds":2,"usesLongExposure":false,"exposureSeconds":60,"pauseSeconds":1,"result":"Star trails","movieRate":30}"#
        let plan = try JSONDecoder().decode(ShootingPlan.self, from: Data(old.utf8))
        #expect(plan.bracketFrames == 5 && plan.mergesExposures && plan.drawsTrails && !plan.intervalMovie && plan.movie.framesPerSecond == 30)
        let again = try JSONDecoder().decode(ShootingPlan.self, from: JSONEncoder().encode(plan))
        #expect(again == plan)
    }

    // MARK: - Camera settings

    @Test func settingsTheCameraDecidesAreLocked() async throws {
        try await connect(.simulatedPhoto)
        #expect(model.setting(.shutterSpeed)?.isReadOnly == false && model.setting(.exposureCompensation)?.reason != nil)
        model.set(try #require(model.setting(.exposureMode)), to: "AV")
        try await eventually("Av") { model.setting(.shutterSpeed)?.isReadOnly == true }
        let shutter = try #require(model.setting(.shutterSpeed))
        #expect(shutter.isReadOnly && shutter.reason?.contains("Av") == true && model.setting(.exposureCompensation)?.isReadOnly == false)
        // A bracket now uses exposure compensation, and the files tell the exposures apart.
        (model.plan.bracketFrames, model.plan.mergesExposures) = (3, true)
        model.startBracket()
        try await eventually("merged", within: .seconds(90)) { model.errorText != nil || model.isIdle && model.session.items.first?.kind == .merged }
        #expect(model.errorText == nil)
    }

    @Test func refusedValuesAreReportedAndNotOfferedAgain() async throws {
        let stubborn = StubbornCamera(), model = try AppModel(defaults: defaults) { _ in stubborn }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.setting(.shutterSpeed) != nil }
        model.set(try #require(model.setting(.shutterSpeed)), to: "1/8000")
        try await eventually("refused") { model.errorText != nil }
        #expect(model.refused[.shutterSpeed] == ["1/8000"] && model.setting(.shutterSpeed)?.value == "1/125" && model.errorTopic == .settings)
        model.errorText = nil
        model.set(try #require(model.setting(.shutterSpeed)), to: "1/60")
        // The chosen value is shown at once, so this waits for the answer of the camera.
        try await eventually("taken") { model.status == "Shutter: 1/60" }
        #expect(model.errorText == nil && model.refused[.shutterSpeed] == ["1/8000"])
        // Set on the camera itself, it is no longer refused.
        await stubborn.turnDial(to: "1/8000")
        model.refreshSettings()
        try await eventually("taken on the camera") { model.setting(.shutterSpeed)?.value == "1/8000" }
        #expect(model.refused[.shutterSpeed]?.isEmpty == true)
        // Another mode may allow it.
        model.set(try #require(model.setting(.exposureMode)), to: "AV")
        try await eventually("Av") { model.status.hasPrefix("Mode") }
        #expect(model.refused.isEmpty)
    }

    @Test func slowCamerasAreNotTakenForRefusing() async throws {
        let model = try AppModel(defaults: defaults) { _ in LateConfirmingCamera() }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.setting(.iso) != nil }
        model.set(try #require(model.setting(.iso)), to: "800")
        try await eventually("confirmed late", within: .seconds(6)) { model.status == "ISO: 800" }
        #expect(model.errorText == nil && model.refused.isEmpty && model.setting(.iso)?.value == "800")
    }

    /// After a long series the camera is still writing. The app neither loses its live view nor calls the series a failure.
    @Test func busyCameraAfterASeriesIsNoError() async throws {
        let model = try AppModel(defaults: defaults) { _ in BusyAfterSeriesCamera() }
        model.select(connection: .simulatedPhoto)
        try await eventually("live") { model.info != nil && model.isLive && model.setting(.shutterSpeed) != nil }
        (model.plan.bracketFrames, model.plan.bracketThirds) = (5, 3)
        try await SequenceRunner.$patience.withValue(.milliseconds(400)) {
            model.startBracket()
            try await eventually("finished") { model.isIdle && model.status.contains("finished") }
        }
        #expect(model.errorText == nil && model.notice?.text.contains("1/125") == true && model.status.hasPrefix("Exposure bracket finished: 5"))
        // The live view waited for the camera.
        #expect(model.video == .backend)
    }

    /// The camera makes the live view. Without exposure simulation it keeps the standard brightness, and the app says so.
    @Test(arguments: [true, false]) func liveViewWithoutTheExposureIsNoticed(simulates: Bool) async throws {
        let model = try AppModel(defaults: defaults) { _ in SimulatedCamera(mode: .photo, simulatesExposure: simulates) }
        model.select(connection: .simulatedPhoto)
        try await eventually("live") { model.info != nil && model.isLive && model.scopes != nil }
        try await Task.sleep(for: .milliseconds(300))
        model.set(try #require(model.setting(.shutterSpeed)), to: "1/1000")
        try await Task.sleep(for: .seconds(3))
        #expect(model.isLiveViewUnexposed == !simulates)
        // Small changes and Auto ISO prove nothing.
        model.set(try #require(model.setting(.iso)), to: "Auto")
        try await eventually("auto") { model.setting(.iso)?.value == "Auto" }
        model.set(try #require(model.setting(.shutterSpeed)), to: "1/125")
        try await Task.sleep(for: .seconds(2.5))
        #expect(model.isLiveViewUnexposed == !simulates)
    }

    @Test func monitoringSetupIsRemembered() throws {
        model.options.zebra = true
        model.viewer.guide = .scope
        model.waveformMode = .luma
        model.showsScopes = false
        model.workspace = .grid
        model.plan.bracketFrames = 7
        let next = try AppModel(defaults: defaults)
        #expect(next.options == model.options)
        #expect(next.viewer == model.viewer)
        #expect(next.waveformMode == .luma)
        #expect(!next.showsScopes && next.showsFilmstrip && next.workspace == .grid)
        #expect(next.plan == model.plan)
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

    func capture(_ exposure: Exposure) async throws -> CaptureResult {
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

/// Delivers RAW and JPEG under the same name.
/// Keeps its value for some choices, like a camera that does not allow them in its mode.
private actor StubbornCamera: CameraBackend {
    nonisolated let displayName = "Stubborn"
    private var table = [
        CameraSetting(key: .exposureMode, label: "Mode", group: "Exposure", value: "Manual", choices: ["AV", "Manual"]),
        CameraSetting(key: .shutterSpeed, label: "Shutter", group: "Exposure", value: "1/125", choices: ["1/60", "1/125", "1/8000"]),
        CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: "400", choices: ["400", "800"]),
    ]
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { table }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        let index = table.firstIndex { $0.key == key }!
        if value != "1/8000" { table[index] = table[index].with(value: value) }
        return table[index]
    }
    /// Like turning the dial on the camera.
    func turnDial(to value: String) { table[1] = table[1].with(value: value) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { CaptureResult(files: [], date: Date()) }
    func download(_ file: CapturedFile, to destination: URL) async throws {}
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// Busy for good after the fifth photo, also for live view.
private actor BusyAfterSeriesCamera: CameraBackend {
    nonisolated let displayName = "Busy"
    private var speed = "1/125", photos = 0
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .liveView]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] {
        [CameraSetting(key: .exposureMode, label: "Mode", group: "Exposure", value: "Manual", choices: ["Manual", "AV"]), CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: "100", choices: ["100", "200"]),
         CameraSetting(key: .shutterSpeed, label: "Shutter", group: "Exposure", value: speed, choices: ["1/15", "1/30", "1/60", "1/125", "1/250", "1/500", "1/1000"])]
    }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        if photos >= 5 { throw CameraError.busy }
        if key == .shutterSpeed { speed = value }
        return try await settings().first { $0.key == key }!
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        photos += 1
        return CaptureResult(files: [], date: Date())
    }
    func liveViewFrame() async throws -> PixelFrame {
        if photos >= 5 { throw CameraError.busy }
        return PixelFrame(width: 64, height: 48, bgra: [UInt8](repeating: 90, count: 64 * 48 * 4))
    }
    func download(_ file: CapturedFile, to destination: URL) async throws {}
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// Takes a new value, but only reports it after a second.
private actor LateConfirmingCamera: CameraBackend {
    nonisolated let displayName = "Late"
    private var iso = "400", pending: (value: String, since: ContinuousClock.Instant)?
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] {
        if let pending, ContinuousClock.now - pending.since > .seconds(1) { (iso, self.pending) = (pending.value, nil) }
        return [CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: iso, choices: ["400", "800"])]
    }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        pending = (value, .now)
        return try await settings()[0]
    }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { CaptureResult(files: [], date: Date()) }
    func download(_ file: CapturedFile, to destination: URL) async throws {}
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

private actor PairCamera: CameraBackend {
    nonisolated let displayName = "Pair"
    private var count = 0
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported(key.rawValue) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        count += 1
        return CaptureResult(files: ["CR3", "JPG"].map { CapturedFile(folder: "/", name: "IMG_\(count).\($0)") }, date: Date())
    }
    func download(_ file: CapturedFile, to destination: URL) async throws { try Data(file.name.utf8).write(to: destination) }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}
