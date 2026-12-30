import AVFoundation
import Foundation
import ImageIO
import Merging
import Testing
import UniformTypeIdentifiers
@testable import CameraCore
@testable import R5CRemote

/// Takes photos, but loses its focus motor after the second one.
private actor BrokenFocusCamera: CameraBackend {
    nonisolated let displayName = "Broken"
    private var photos = 0
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .focusDrive]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported(key.rawValue) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        photos += 1
        return CaptureResult(files: [], date: Date())
    }
    func download(_ file: CapturedFile, to destination: URL) async throws {}
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws { if photos >= 2 { throw CameraError.deviceFailure("no focus") } }
}

/// Every photo has the same name.
private actor SameNameCamera: CameraBackend {
    nonisolated let displayName = "Same"
    private var photos = 0
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported(key.rawValue) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        photos += 1
        return CaptureResult(files: [CapturedFile(folder: "/", name: "IMG_0001.JPG")], date: Date().addingTimeInterval(Double(photos)))
    }
    func download(_ file: CapturedFile, to destination: URL) async throws { try Data("\(photos)".utf8).write(to: destination) }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// Takes a new value, but only reports it after a second.
private actor LateCamera: CameraBackend {
    nonisolated let displayName = "Late"
    private var iso = "400", pending: (value: String, since: ContinuousClock.Instant)?
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] {
        if let pending, ContinuousClock.now - pending.since > .seconds(1) { (iso, self.pending) = (pending.value, nil) }
        return [CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: iso, choices: ["400", "800", "1600"])]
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

@MainActor
@Suite(.serialized)
struct RegressionTests {
    private let defaults: UserDefaults
    private let root: URL

    init() throws {
        defaults = try temporaryDefaults()
        root = URL(filePath: try #require(defaults.string(forKey: "folder")), directoryHint: .isDirectory)
    }

    private var today: String { Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }

    private func picture(_ level: UInt8) -> PixelFrame { PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: level, count: 96 * 64 * 4)) }

    private func movies(_ names: [String]) async throws -> URL {
        let folder = root.appending(path: today, directoryHint: .isDirectory), frames = [root.appending(path: "a.png"), root.appending(path: "b.png")]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, url) in frames.enumerated() { try picture(UInt8(60 + index * 60)).write(to: url, as: .png) }
        for name in names { try await TimeLapse.write(frames, to: folder.appending(path: name), settings: MovieSettings(framesPerSecond: 12, format: .hevc, size: .hd)) }
        for url in frames { try FileManager.default.removeItem(at: url) }
        return folder
    }

    /// Stepping from one movie to the next used to leave the viewer empty.
    @Test func movieAfterAMoviePlays() async throws {
        _ = try await movies(["A.mov", "B.mov"])
        let model = try AppModel(defaults: defaults)
        model.session.refresh()
        await model.session.opened()
        let shots = model.session.groups.flatMap(\.shots)
        #expect(shots.count == 2)
        model.workspace = .viewer
        for shot in shots + [shots[0]] {
            model.select(shot)
            try await eventually("shown") { model.viewing == .movie(shot.lead.id) }
            #expect((model.player?.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent == shot.lead.name)
        }
    }

    /// A still or a recording that was moved away in the Finder and put back is there again.
    @Test func stillsPutBackAreSeen() async throws {
        let model = try AppModel(defaults: defaults)
        model.select(connection: .simulatedPhoto)
        try await eventually("live") { model.isLive && model.framesPerSecond != nil }
        model.grabStill()
        try await eventually("still") { model.session.items.contains { $0.kind == .still } }
        model.toggleMacRecording()
        try await Task.sleep(for: .milliseconds(600))
        model.toggleMacRecording()
        try await eventually("movie") { model.session.items.contains { $0.kind == .movie } }
        let urls = model.session.items.compactMap(\.url), away = root.deletingLastPathComponent().appending(path: "away", directoryHint: .isDirectory)
        #expect(urls.count == 2)
        try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        for url in urls { try FileManager.default.moveItem(at: url, to: away.appending(path: url.lastPathComponent)) }
        model.session.refresh()
        await model.session.opened()
        #expect(model.session.items.isEmpty)
        for url in urls { try FileManager.default.moveItem(at: away.appending(path: url.lastPathComponent), to: url) }
        model.session.refresh()
        await model.session.opened()
        #expect(Set(model.session.items.compactMap(\.url?.lastPathComponent)) == Set(urls.map(\.lastPathComponent)))
        await model.shutdown()
    }

    /// Nobody knows where the focus is after a series that failed and could not drive it back.
    @Test func focusMarksEndWithAFailedReturn() async throws {
        let model = try AppModel(defaults: defaults) { _ in BrokenFocusCamera() }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.isIdle }
        (model.plan.focusFrames, model.plan.settleSeconds, model.plan.returnsFocus) = (4, 0, true)
        model.markFocus(.near)
        for _ in 0..<6 { model.driveFocus(.far, model.plan.stepSize) }
        try await eventually("moved") { model.pendingMoves == 0 && model.focusMarks.position == 6 }
        model.markFocus(.far)
        #expect(model.focusMarks.range == 0...6)
        model.startFocusStack()
        try await eventually("ended") { model.isIdle && model.status.contains("failed") }
        #expect(model.focusMarks == FocusMarks())
    }

    /// Two quick changes of one setting are no refusal, also if the camera confirms them late.
    @Test func quickChangesAreNotTakenForRefused() async throws {
        let model = try AppModel(defaults: defaults) { _ in LateCamera() }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.setting(.iso) != nil }
        model.set(try #require(model.setting(.iso)), to: "800")
        try await Task.sleep(for: .milliseconds(400))
        model.set(try #require(model.setting(.iso)), to: "1600")
        // The first change is looked at before the second one, so its verdict would be here by then.
        try await eventually("confirmed", within: .seconds(20)) { model.status == "ISO: 1600" }
        #expect(model.errorText == nil && model.refused.isEmpty && model.setting(.iso)?.value == "1600")
    }

    /// The Mac may sleep again when the last merge is done.
    @Test func mergingEndsKeepingTheMacAwake() async throws {
        let model = try AppModel(defaults: defaults), folder = root.appending(path: today, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 1...3 { try picture(UInt8(40 * index)).write(to: folder.appending(path: "IMG_000\(index).JPG"), as: .jpeg) }
        model.session.refresh()
        await model.session.opened()
        model.group(Set(model.session.groups.flatMap(\.shots).map(\.id)), as: .interval)
        let series = try #require(model.session.groups.first?.series?.id)
        model.askForMovie(series)
        model.makeMovie(try #require(model.movieRequest))
        try await eventually("awake") { model.keepsAwake }
        try await eventually("movie", within: .seconds(60)) { !model.isMerging && model.session.items.contains { $0.kind == .movie } }
        #expect(!model.keepsAwake)
    }

    /// After formatting the card, the camera may start again at 0001. That is a new photo, while a file that is announced twice is not.
    @Test func namesThatStartAgainAreNewPhotos() async throws {
        let camera = SameNameCamera(), model = try AppModel(defaults: defaults) { _ in camera }
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.isIdle }
        func shoot() async throws {
            model.capture()
            try await eventually("taken") { model.isIdle && model.waitingCopies == 0 }
        }
        try await shoot()
        try await shoot()
        #expect(model.session.items.map(\.name) == ["IMG_0001.JPG"])
        model.nameLifetime = 0
        try await shoot()
        let urls = model.session.items.compactMap(\.url)
        #expect(Set(urls.map(\.lastPathComponent)) == ["IMG_0001.JPG", "IMG_0001-2.JPG"] && Set(model.session.items.map(\.shot)).count == 2)
    }

    /// The same address used to answer with the number from the first time. Needs a disk image, so it only runs when asked for.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_DISK"] != nil)) func freeSpaceIsUpToDate() async throws {
        func run(_ arguments: [String]) throws {
            let process = Process()
            (process.executableURL, process.arguments) = (URL(filePath: "/usr/bin/hdiutil"), arguments)
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        let folder = root.deletingLastPathComponent(), image = folder.appending(path: "free.dmg"), volume = folder.appending(path: "free", directoryHint: .isDirectory)
        try run(["create", "-quiet", "-size", "200m", "-fs", "APFS", "-volname", "R5CFREE", "-ov", image.path])
        try run(["attach", "-quiet", "-nobrowse", "-mountpoint", volume.path, image.path])
        defer { try? run(["detach", "-quiet", "-force", volume.path]) }
        let (before, after) = try await Task.detached {
            let before = SessionStore.availableBytes(at: volume)
            try Data(count: 80_000_000).write(to: volume.appending(path: "fill"))
            return (before, SessionStore.availableBytes(at: volume))
        }.value
        #expect(try #require(before) - (try #require(after)) > 50_000_000, "\(before ?? -1) \(after ?? -1)")
    }

    /// Damaged numbers in files of other programs must not end the app.
    @Test func damagedNumbersInFilesDoNoHarm() throws {
        let folder = root.appending(path: "damaged", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for value in [Double.infinity, 1e-30, 1e30, .nan, -1, 0] {
            let facts = PhotoFacts(properties: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifExposureTime: value, kCGImagePropertyExifFNumber: value, kCGImagePropertyExifISOSpeedRatings: [value]] as [CFString: Any]])
            #expect(facts.summary.isEmpty && facts.stops == nil)
        }
        #expect(PhotoFacts.date("2026:12:25 10:00:00", fraction: nil, offset: "+999999999999999999:00") != nil)
        let sidecar = folder.appending(path: "x.xmp")
        for text in ["99999999999999999999999", "5.", "-1", "7"] {
            try Data("<a xmp:Rating=\"\(text)\"/>".utf8).write(to: sidecar)
            #expect(Sidecar.read(sidecar)?.rating.map { (-1...5).contains($0) } != false)
        }
        // Inside the photo itself.
        for text in ["nan", "inf", "1e40", "3"] {
            let photo = folder.appending(path: "\(text).jpg"), metadata = CGImageMetadataCreateMutable(), data = NSMutableData()
            try picture(90).write(to: photo, as: .jpeg)
            let source = try #require(CGImageSourceCreateWithURL(photo as CFURL, nil))
            #expect(CGImageMetadataSetValueWithPath(metadata, nil, "xmp:Rating" as CFString, text as CFString))
            let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
            #expect(CGImageDestinationCopyImageSource(destination, source, [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: true] as CFDictionary, nil))
            try (data as Data).write(to: photo)
            #expect(PhotoFacts(photo)?.rating == (text == "3" ? 3 : text == "nan" ? nil : 5))
        }
    }
}
