import AppKit
import SwiftUI
import os
@testable import CameraCore
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import R5CRemote

/// A small photo with the given metadata.
private func writePhoto(_ url: URL, orientation: UInt32 = 1, date: String? = nil, fraction: String = "00", seconds: Double = 1.0 / 125, rating: Int? = nil) throws {
    var exif: [CFString: Any] = [kCGImagePropertyExifExposureTime: seconds, kCGImagePropertyExifFNumber: 4.0, kCGImagePropertyExifISOSpeedRatings: [400]]
    if let date { (exif[kCGImagePropertyExifDateTimeOriginal], exif[kCGImagePropertyExifSubsecTimeOriginal]) = (date, fraction) }
    var bytes = [UInt8](repeating: 60, count: 96 * 64 * 4)
    for index in 0..<96 * 4 { bytes[index] = 220 }
    let type: UTType = ["tif", "cr3", "dng"].contains(url.pathExtension.lowercased()) ? .tiff : .jpeg
    try PixelFrame(width: 96, height: 64, bgra: bytes).write(to: url, as: type, properties: [kCGImagePropertyOrientation: orientation, kCGImagePropertyExifDictionary: exif])
    guard let rating else { return }
    // Stars inside the file, like those given in the camera.
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), metadata = CGImageMetadataCreateMutable(), data = NSMutableData()
    #expect(CGImageMetadataSetValueWithPath(metadata, nil, "xmp:Rating" as CFString, "\(rating)" as CFString))
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    #expect(CGImageDestinationCopyImageSource(destination, source, [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: true] as CFDictionary, nil))
    try (data as Data).write(to: url)
}

/// Stands in for the Trash of the user.
private final class FakeTrash: Sendable {
    let folder: URL
    let refused: Set<String>

    init(_ folder: URL, refusing: Set<String> = []) throws {
        self.folder = folder
        refused = refusing
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func take(_ url: URL) throws -> URL {
        if refused.contains(url.lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
        let target = folder.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }

    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { String($0.dropFirst(37)) }.sorted() }
}

/// Like the EOS R5 C after it has been turned upright: the first photo still says that it is horizontal.
private actor TurnedCamera: CameraBackend {
    nonisolated let displayName = "Turned"
    private var count = 0
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer, .focusDrive]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported(key.rawValue) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        count += 1
        return CaptureResult(files: [CapturedFile(folder: "/", name: "IMG_000\(count).JPG")], date: Date())
    }
    func download(_ file: CapturedFile, to destination: URL) async throws {
        let index = Int(file.stem.suffix(1))!
        try StudioScene(width: 480, height: 320).frame(StudioScene.Look(focus: 9 + Float(index) * 4, aperture: 2.8, iso: 100, seed: index)).write(to: destination, as: .jpeg, properties: [kCGImagePropertyOrientation: index == 1 ? 1 : 6])
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

@MainActor
@Suite(.serialized)
struct LibraryTests {
    private let defaults: UserDefaults
    private let root: URL
    private let trash: FakeTrash

    init() throws {
        defaults = try temporaryDefaults()
        root = URL(filePath: try #require(defaults.string(forKey: "folder")), directoryHint: .isDirectory)
        trash = try FakeTrash(root.deletingLastPathComponent().appending(path: "trash"))
    }

    private func makeModel(_ camera: (any CameraBackend)? = nil, trash other: FakeTrash? = nil) throws -> AppModel {
        let trash = other ?? trash
        guard let camera else { return try AppModel(defaults: defaults, trash: { try trash.take($0) }) }
        return try AppModel(defaults: defaults, makeBackend: { _ in camera }, trash: { try trash.take($0) })
    }

    private func day(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var today: String { Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }
    private func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    private func open(_ model: AppModel, _ place: Place? = nil) async {
        if let place { model.open(place) } else { model.session.refresh() }
        await model.session.opened()
    }

    // MARK: - Reading

    @Test func photosOfEarlierSessionsAreShown() async throws {
        let old = try day("2026-12-01"), new = try day("2026-12-05")
        for name in ["IMG_0002.JPG", "IMG_0002.CR3", "IMG_0001.JPG"] { try writePhoto(old.appending(path: name), date: "2026:12:01 10:0\(name.dropFirst(7).prefix(1)):00") }
        try writePhoto(new.appending(path: "IMG_0003.JPG"), date: "2026:12:05 09:00:00")
        for name in [".hidden.JPG", "IMG_0004.JPG.part", "IMG_0005.part.tif", "notes.txt"] { try Data([1]).write(to: old.appending(path: name)) }
        // Looks like a folder, but is a package.
        let package = root.appending(path: "Photos.photoslibrary")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try writePhoto(package.appending(path: "A.JPG"))

        let model = try makeModel(), session = model.session
        await open(model)
        #expect(session.folders.map(\.url.lastPathComponent) == ["2026-12-05", "2026-12-01"] && session.folders.map(\.count) == [1, 2])
        // Nothing from today, so the latest day is there at once.
        #expect(session.groups.flatMap(\.shots).map(\.lead.name) == ["IMG_0003.JPG"])
        await open(model, .folder(session.folders[1].url))
        let shots = session.groups.flatMap(\.shots)
        #expect(shots.map(\.lead.name) == ["IMG_0001.JPG", "IMG_0002.JPG"] && shots.map(\.items.count) == [1, 2])
        #expect(shots[0].lead.detail == "ISO 400 · 1/125 · f/4")
        await open(model, .all)
        #expect(session.groups.count == 3 && session.sections.count == 2 && session.sections.allSatisfy { $0.day != nil })
        await open(model, .session)
        #expect(session.groups.isEmpty && session.items.isEmpty)
    }

    @Test func seriesAndStarsAreStillThereNextTime() async throws {
        let first = try makeModel()
        first.select(connection: .simulatedPhoto)
        try await eventually("connected") { first.info != nil }
        first.plan.mergesExposures = true
        first.startBracket()
        try await eventually("merged", within: .seconds(90)) { first.isIdle && first.session.items.first?.kind == .merged }
        first.capture()
        try await eventually("single") { first.isIdle && first.waitingCopies == 0 && first.session.items.count == 5 }
        let shots = first.session.groups.flatMap(\.shots)
        first.session.rate(shot: shots[1].id, 4)
        first.session.rate(shot: shots[4].id, -1)
        first.rotate([shots[4].id], by: 1)
        await first.shutdown()

        let second = try makeModel()
        await open(second)
        let groups = second.session.groups, again = groups.flatMap(\.shots)
        #expect(groups.map { $0.series?.kind } == [.bracket, nil] && groups[0].series?.id == first.session.groups[0].series?.id)
        #expect(again.map(\.rating) == [0, 4, 0, 0, -1] && again.map(\.lead.kind) == [.photo, .photo, .photo, .merged, .photo])
        #expect(again.map(\.lead.detail) == shots.map(\.lead.detail) && again[4].lead.turns == 1)
        // The record does not show up as a photo, and reading again changes nothing.
        let ids = second.session.items.map(\.id)
        await open(second)
        #expect(second.session.items.map(\.id) == ids)

        // A bracket from an earlier session can be merged again, next to its photos.
        second.merge(try #require(groups[0].series).id, .exposure(savesLight: false))
        second.open(.session)
        try await eventually("merged again", within: .seconds(90)) { !second.isMerging }
        #expect(second.errorText == nil && second.session.items.first?.name == "SIM_0001-HDR-2.tif")
    }

    @Test func otherProgramsMayChangeTheFolder() async throws {
        let folder = try day(today), model = try makeModel(), session = model.session
        try writePhoto(folder.appending(path: "IMG_0001.CR3"))
        try writePhoto(folder.appending(path: "IMG_0002.JPG"), rating: 3)
        await open(model)
        #expect(session.groups.flatMap(\.shots).map(\.rating).sorted() == [0, 3])
        let raw = folder.appending(path: "IMG_0001.CR3"), sidecar = Sidecar.url(for: raw)
        // The way Lightroom writes it, with settings that must survive.
        let foreign = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF><rdf:Description xmp:Rating="5" tiff:Orientation="8" crs:Exposure2012="+0.35"/></rdf:RDF></x:xmpmeta>
        """
        try Data(foreign.utf8).write(to: sidecar)
        try writePhoto(folder.appending(path: "IMG_0003.JPG"))
        await open(model)
        let shot = try #require(session.groups.flatMap(\.shots).first { $0.lead.name == "IMG_0001.CR3" })
        #expect(shot.rating == 5 && shot.lead.turns == 3 && session.items.count == 3)
        session.rate(shot: shot.id, 2)
        #expect(try String(contentsOf: sidecar, encoding: .utf8) == foreign.replacingOccurrences(of: "xmp:Rating=\"5\"", with: "xmp:Rating=\"2\""))
        try FileManager.default.removeItem(at: raw)
        await open(model)
        #expect(session.items.map(\.name).sorted() == ["IMG_0002.JPG", "IMG_0003.JPG"])
    }

    @Test func anotherFolderCanBeOpened() async throws {
        let card = root.deletingLastPathComponent().appending(path: "card/100EOSR5", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        try writePhoto(card.appending(path: "IMG_0001.JPG"), date: "2026:11:30 10:00:00")
        let camera = TurnedCamera(), model = try makeModel(camera)
        model.session.browse(card.deletingLastPathComponent())
        await model.session.opened()
        #expect(model.session.groups.flatMap(\.shots).map(\.lead.name) == ["IMG_0001.JPG"])
        // Looking does not leave anything behind.
        model.session.saveRecords()
        #expect(names(card) == ["IMG_0001.JPG"])
        // New photos come into view again.
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        model.capture()
        try await eventually("captured") { model.isIdle && model.waitingCopies == 0 && model.session.items.contains { !$0.isFromDisk } }
        #expect(model.session.browsed == nil && model.session.place == .today && model.session.groups.flatMap(\.shots).map(\.lead.isFromDisk) == [false])
    }

    @Test func damagedOrNewerRecordsDoNoHarm() async throws {
        let folder = try day(today), record = folder.appending(path: PhotoLibrary.recordName)
        try writePhoto(folder.appending(path: "IMG_0001.JPG"))
        try Data("{\"version\": 99, \"files\": 7}".utf8).write(to: record)
        let model = try makeModel()
        await open(model)
        model.session.rate(shot: try #require(model.session.items.first).shot, 3)
        model.session.saveRecords()
        #expect(try String(contentsOf: record, encoding: .utf8).contains("99"))
        try Data("not a record".utf8).write(to: record)
        await open(model)
        #expect(model.session.items.count == 1)
        model.session.rate(shot: try #require(model.session.items.first).shot, 4)
        model.session.saveRecords()
        #expect(try JSONDecoder().decode(FolderRecord.self, from: Data(contentsOf: record)).files["IMG_0001.JPG"]?.rating == 4)
    }

    @Test func largeFoldersOpenQuickly() async throws {
        let folder = try day("2026-12-01"), original = folder.appending(path: "IMG_00000.JPG"), count = 4000
        try writePhoto(original, date: "2026:12:01 10:00:00")
        for index in 1..<count { try FileManager.default.linkItem(at: original, to: folder.appending(path: String(format: "IMG_%05d.JPG", index))) }
        let model = try makeModel(), clock = ContinuousClock()
        let first = await clock.measure { await open(model) }
        #expect(model.session.items.count == count)
        let again = await clock.measure { await open(model) }
        model.markAll()
        let rating = clock.measure { model.rate(3) }, saving = clock.measure { model.session.saveRecords() }
        // Now everything is in the record.
        let next = try makeModel(), recorded = await clock.measure { await open(next) }
        #expect(next.session.items.allSatisfy { $0.rating == 3 })
        print("Large folder: first \(first), again \(again), rating \(rating), saving \(saving), from the record \(recorded)")
        #expect(first < .seconds(15) && again < .seconds(2) && rating < .seconds(1) && saving < .seconds(2) && recorded < .seconds(2))
    }

    /// A filter or another folder must never lead to photos being deleted that nobody sees.
    @Test func hiddenPhotosAreSafe() async throws {
        let model = try makeModel()
        _ = try await filled(model)
        model.markAll()
        let shots = model.session.groups.flatMap(\.shots)
        model.session.rate([shots[0].id], 5)
        model.session.filter = .stars(3)
        #expect(model.marked.count == 5 && model.chosen == [shots[0].id] && model.targets(of: shots[0]) == [shots[0].id])
        model.rate(4)
        model.session.filter = .all
        #expect(model.session.groups.flatMap(\.shots).map(\.rating) == [4, 0, 0, 0, 0])
        model.open(.session)
        #expect(model.marked.isEmpty && model.chosen.isEmpty)
    }

    /// Without photos from today, the latest day is open. A photo taken with the button on the camera has to show up anyway.
    @Test func firstPhotoOfTheDayIsSeen() async throws {
        try writePhoto(try day("2026-12-01").appending(path: "IMG_0001.JPG"))
        let model = try makeModel(), session = model.session
        await open(model)
        #expect(session.place != .today && session.groups.count == 1)
        session.add(.photo, name: "IMG_0002.JPG", detail: "", state: .copying)
        #expect(session.place == .today && session.groups.flatMap(\.shots).map(\.lead.name) == ["IMG_0002.JPG"])
        // A folder somebody has opened stays.
        model.open(.all)
        session.add(.photo, name: "IMG_0003.JPG", detail: "", state: .copying)
        #expect(session.place == .all)
    }

    @Test func deletingIsConfirmedInTheWindow() async throws {
        _ = NSApplication.shared
        let model = try makeModel()
        _ = try await filled(model)
        let host = NSHostingView(rootView: ContentView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await eventually("undo is possible") { model.undoManager != nil }
        model.markAll()
        model.askToDelete(model.chosen)
        try await eventually("dialog") { window.attachedSheet != nil }
        let sheet = try #require(window.attachedSheet)
        func texts(_ view: NSView) -> [String] { ((view as? NSButton).map { [$0.title] } ?? (view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts) }
        let all = texts(try #require(sheet.contentView)).joined(separator: "|")
        #expect(all.contains("Move 4 items and 1 merged result to the Trash?") && all.contains("Delete Photos, Keep Merged Results") && all.contains("Cancel"), "\(all)")
        if let path = ProcessInfo.processInfo.environment["R5C_SNAPSHOT"], let view = sheet.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: URL(filePath: path).appending(path: "delete.png"))
        }
        model.deletion = nil
        try await eventually("closed") { window.attachedSheet == nil }
        #expect(model.session.items.count == 9)
    }

    // MARK: - Orientation

    @Test func firstPhotoAfterTurningTheCameraIsCorrected() async throws {
        let model = try makeModel(TurnedCamera())
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        (model.plan.focusFrames, model.plan.settleSeconds, model.plan.mergesFocus) = (4, 0, true)
        model.startFocusStack()
        try await eventually("merged", within: .seconds(90)) { model.errorText != nil || model.isIdle && model.session.items.first?.kind == .merged }
        #expect(model.errorText == nil)
        let shots = model.session.groups.flatMap(\.shots), photos = shots.filter { $0.lead.kind == .photo }
        #expect(photos.map(\.lead.turns) == [1, 0, 0, 0] && photos.allSatisfy { $0.lead.shownOrientation == .right })
        for shot in shots {
            let image = try #require(await Thumbnails.shared.image(for: shot.lead))
            #expect(image.width < image.height, "\(shot.lead.name)")
        }
        // The viewer shows it upright too.
        model.show(photos[0].lead)
        try await eventually("shown") { model.viewing == .item(photos[0].lead.id) && model.imageSize != nil }
        try await eventually("upright") { model.imageSize.map { $0.width < $0.height } == true }
        // Turning by hand is seen at once.
        model.rotate([photos[0].id], by: -1)
        try await eventually("turned") { model.imageSize.map { $0.width > $0.height } == true }
    }

    @Test func turnsOfRawPhotosAreWrittenForOtherPrograms() async throws {
        let folder = try day(today), raw = folder.appending(path: "IMG_0001.CR3"), model = try makeModel()
        try writePhoto(raw, orientation: 6)
        await open(model)
        let shot = try #require(model.session.items.first).shot
        model.rotate([shot], by: 1)
        #expect(Sidecar.read(Sidecar.url(for: raw)) == .init(rating: 0, orientation: 3))
        model.session.rate(shot: shot, 5)
        #expect(Sidecar.read(Sidecar.url(for: raw)) == .init(rating: 5, orientation: 3))
        model.rotate([shot], by: -1)
        #expect(Sidecar.read(Sidecar.url(for: raw)) == .init(rating: 5, orientation: 6))
        #expect(PhotoFacts(raw)?.orientation == .right)
    }

    @Test func picturesAreTurnedClockwise() throws {
        // Two pixels: red on the left, blue on the right.
        let frame = PixelFrame(width: 2, height: 1, bgra: [0, 0, 255, 255, 255, 0, 0, 255]), image = try #require(frame.cgImage)
        func reds(_ turns: Int) throws -> [Bool] {
            let a = try #require(PixelFrame(image, turns: turns)), b = try #require(image.turned(turns).flatMap { PixelFrame($0) })
            #expect(a == b && a.width == (turns % 2 == 0 ? 2 : 1))
            return [a.bgra[2] > 128, a.bgra[6] > 128]
        }
        #expect(try reds(0) == [true, false] && reds(1) == [true, false] && reds(2) == [false, true] && reds(3) == [false, true])
    }

    // MARK: - Finding series

    private func frames(_ start: Double, _ pauses: [Double], seconds: [Double] = [0.01], first: Int) -> [SeriesFinder.Frame] {
        var time = start
        return (0...pauses.count).map { index in
            let length = seconds[index % seconds.count]
            defer { if index < pauses.count { time += length + pauses[index] } }
            return .init(stem: "IMG_\(first + index)", start: Date(timeIntervalSinceReferenceDate: time), seconds: length, stops: log2(length))
        }
    }

    @Test func seriesAreRecognizedByTheirRhythm() {
        let bracket = frames(0, [1.2, 1.1, 1.4, 1.2, 1.1], seconds: [1.0 / 60, 1.0 / 250, 1.0 / 15], first: 1)
        let burst = frames(100, Array(repeating: 0.08, count: 9), first: 10), focus = frames(200, [1.5, 1.6, 1.4, 1.5, 1.5], first: 30)
        let lapse = frames(300, Array(repeating: 10, count: 20), first: 40), casual = frames(700, [2.5, 0.9, 8, 1.1], first: 70)
        let all = bracket + burst + focus + lapse + casual
        // Two brackets right after one another stay two.
        #expect(SeriesFinder.find(all) == [.init(kind: .bracket, frames: 0..<3), .init(kind: .bracket, frames: 3..<6), .init(kind: .burst, frames: 6..<16), .init(kind: .focus, frames: 16..<22), .init(kind: .interval, frames: 22..<43)])
        #expect(SeriesFinder.find(casual).isEmpty && SeriesFinder.find([]).isEmpty)
        // A merged result proves what a short series was.
        let short = frames(0, [1, 2.5], first: 1)
        #expect(SeriesFinder.find(short).isEmpty)
        #expect(SeriesFinder.find(short, merged: [MergedName("IMG_1-Focus-2")!]) == [.init(kind: .focus, frames: 0..<3)])
    }

    /// Folders of version 0.3.0 do not say which photos belong together.
    @Test func seriesOfEarlierVersionsAreFound() async throws {
        let folder = try day("2026-12-20")
        for (index, seconds) in [1.0 / 125, 1.0 / 500, 1.0 / 30].enumerated() { try writePhoto(folder.appending(path: "IMG_000\(index + 1).JPG"), orientation: index == 0 ? 1 : 8, date: "2026:12:20 12:00:0\(index)", seconds: seconds) }
        try writePhoto(folder.appending(path: "IMG_0001-HDR.tif"), date: "2026:12:20 12:00:01")
        try writePhoto(folder.appending(path: "IMG_0009.JPG"), date: "2026:12:20 13:00:00")
        let model = try makeModel(), session = model.session
        await open(model)
        #expect(session.groups.map { $0.series?.kind } == [.bracket, nil])
        #expect(session.groups[0].shots.map(\.lead.kind).count { $0 == .merged } == 1 && session.groups[0].shots.count == 4)
        #expect(session.shots(of: session.groups[0].id).map(\.lead.turns) == [3, 0, 0])
        // Breaking it up is remembered, also after reading again.
        session.ungroup(session.groups[0].id)
        await open(model)
        #expect(session.groups.count == 5)
        session.saveRecords()
        let next = try makeModel()
        await open(next)
        #expect(next.session.groups.count == 5)
        // By hand it works with any photos.
        next.session.group(Set(next.session.groups.prefix(3).flatMap(\.shots).map(\.id)), as: .focus)
        #expect(next.session.groups.first?.series?.kind == .focus && next.session.groups.count == 3)
    }

    /// The app knows what it has shot itself, so single photos in quick succession stay single.
    @Test func ownSinglePhotosAreNotGrouped() async throws {
        let folder = try day(today), model = try makeModel(), session = model.session
        for (index, seconds) in [1.0 / 125, 1.0 / 500, 1.0 / 30].enumerated() {
            let url = folder.appending(path: "IMG_000\(index + 1).JPG")
            try writePhoto(url, date: "2026:12:20 12:00:0\(index)", seconds: seconds)
            session.add(.photo, name: url.lastPathComponent, detail: "", state: .onMac(url))
        }
        await open(model)
        session.saveRecords()
        let next = try makeModel()
        await open(next)
        #expect(next.session.groups.count == 3 && next.session.groups.allSatisfy { $0.series == nil })
        // Asked for, they are found.
        #expect(await next.session.findSeries() == 1 && next.session.groups.count == 1)
    }

    @Test func resultsOfProtectedFoldersAreSavedElsewhere() async throws {
        let folder = try day("2026-12-01"), session = try makeModel().session
        #expect(try session.destination(for: "A.tif", in: folder).folderPath.hasSuffix("2026-12-01"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(try session.destination(for: "B.tif", in: folder).folderPath.hasSuffix(today))
    }

    // MARK: - Deleting

    private func filled(_ model: AppModel) async throws -> URL {
        let folder = try day(today)
        for index in 1...4 { for type in ["JPG", "CR3"] { try writePhoto(folder.appending(path: "IMG_000\(index).\(type)"), date: "2026:12:20 12:0\(index):00") } }
        try writePhoto(folder.appending(path: "IMG_0001-HDR.tif"), date: "2026:12:20 12:08:00")
        try Data([1]).write(to: folder.appending(path: "IMG_0001-HDR.exr"))
        await open(model)
        return folder
    }

    @Test func deletedPhotosGoToTheTrashAndComeBack() async throws {
        let model = try makeModel(), undo = UndoManager(), folder = try await filled(model), session = model.session, before = names(folder)
        model.undoManager = undo
        session.group(Set(session.groups.flatMap(\.shots).filter { $0.lead.kind == .merged || $0.lead.name < "IMG_0004" }.map(\.id)), as: .bracket)
        session.rate(shot: session.groups[0].shots[1].id, 3)
        let series = session.groups[0].id, order = session.groups.flatMap(\.shots).map(\.lead.name)
        #expect(session.groups[0].shots.count == 4 && names(folder).contains("IMG_0002.xmp"))

        model.markSeries(series)
        model.askToDelete(model.marked)
        let request = try #require(model.deletion)
        // Three photos with RAW and JPEG, an XMP file, and the merged picture with its light.
        #expect(request.files == 9 && request.photos.count == 3 && request.results == 1 && (request.bytes ?? 0) > 1000)
        #expect(names(folder).count == before.count + 1 + (names(folder).contains(PhotoLibrary.recordName) ? 1 : 0))
        model.confirm(request)
        try await eventually("deleted") { session.items.count == 2 }
        #expect(trash.names.count == 9 && names(folder).filter { !$0.hasPrefix(".") } == ["IMG_0004.CR3", "IMG_0004.JPG"])
        #expect(session.groups.count == 1 && model.selectedShot?.lead.name == "IMG_0004.JPG")
        await open(model)
        #expect(session.items.count == 2)

        try await eventually("can undo") { undo.canUndo }
        undo.undo()
        try await eventually("back") { session.items.count == 9 }
        #expect(trash.names.isEmpty && session.groups.flatMap(\.shots).map(\.lead.name) == order && session.groups[0].shots[1].rating == 3)
        session.saveRecords()
        let next = try makeModel()
        await open(next)
        #expect(next.session.groups.map { $0.series?.kind } == [.bracket, nil] && next.session.groups[0].shots[1].rating == 3)
    }

    @Test func mergedResultsCanBeKept() async throws {
        let model = try makeModel(), folder = try await filled(model)
        model.askToDelete(Set(model.session.items.map(\.shot)))
        model.confirm(try #require(model.deletion), keepingResults: true)
        try await eventually("deleted") { model.session.items.count == 1 }
        #expect(names(folder).filter { !$0.hasPrefix(".") } == ["IMG_0001-HDR.exr", "IMG_0001-HDR.tif"])
    }

    @Test func filesThatCannotBeDeletedStayInTheList() async throws {
        let model = try makeModel(trash: try FakeTrash(root.deletingLastPathComponent().appending(path: "other"), refusing: ["IMG_0002.CR3"])), folder = try await filled(model)
        model.askToDelete(Set(model.session.items.filter { $0.name < "IMG_0003" && $0.kind == .photo }.map(\.shot)))
        model.confirm(try #require(model.deletion))
        try await eventually("reported") { model.errorText != nil }
        // Nothing is deleted for good in another way.
        #expect(names(folder).contains("IMG_0002.CR3") && model.session.items.contains { $0.name == "IMG_0002.CR3" })
        #expect(!model.session.items.contains { $0.name.hasPrefix("IMG_0001.") })
    }

    @Test func photosInUseAreNotDeleted() async throws {
        let model = try makeModel()
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        model.plan.mergesExposures = true
        model.startBracket()
        try await eventually("shooting") { !model.session.items.isEmpty }
        model.askToDelete([model.session.items[0].shot])
        #expect(model.deletion == nil)
        try await eventually("merged", within: .seconds(90)) { model.isIdle && !model.isMerging && model.session.items.first?.kind == .merged }
        model.errorText = nil
        model.askToDelete([model.session.items[1].shot])
        #expect(model.deletion != nil && model.errorText == nil)
        model.deletion = nil
        // Photos that are only on the card have nothing to delete.
        model.session.copiesPhotos = false
        model.capture()
        try await eventually("captured") { model.isIdle && model.session.items.first?.state == .onCard }
        model.askToDelete([model.session.items[0].shot])
        #expect(model.deletion == nil && model.errorText?.contains("card") == true)
        let count = model.session.items.count
        model.session.remove(shot: model.session.items[0].shot)
        #expect(model.session.items.count == count - 1)
    }

    @Test func deletingTheShownPhotoMovesOn() async throws {
        let model = try makeModel(), folder = try await filled(model)
        model.deletesWithoutAsking = true
        let shots = model.session.groups.flatMap(\.shots)
        model.select(shots[1])
        try await eventually("shown") { model.viewing == .item(shots[1].lead.id) }
        model.askToDelete(model.marked)
        try await eventually("next") { model.viewing == .item(shots[2].lead.id) }
        #expect(model.selection == shots[2].id && !names(folder).contains("IMG_0002.JPG"))
        // Several photos are never deleted without a question.
        model.markAll()
        model.askToDelete(model.marked)
        model.confirm(try #require(model.deletion))
        try await eventually("live") { model.viewing == .live && model.session.items.isEmpty }
        #expect(model.selection == nil)
    }

    // MARK: - Copies, cards and other programs

    /// A copied folder brings its record along, with the same numbers for photos and series.
    @Test func copiesOfAFolderAreOtherPhotos() async throws {
        let model = try makeModel(), session = model.session
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        model.startBracket()
        try await eventually("finished") { model.isIdle && model.waitingCopies == 0 && session.items.count == 3 }
        session.rate(shot: session.items[0].shot, 4)
        session.saveRecords()
        let original = root.appending(path: today), copy = root.appending(path: "Backup"), before = names(original)
        try FileManager.default.copyItem(at: original, to: copy)

        // The original is still part of the session while the copy is on the screen.
        model.browse(copy)
        await session.opened()
        await open(model, .folder(copy))
        let shots = session.groups.flatMap(\.shots)
        #expect(shots.count == 3 && session.groups.count == 1 && shots.allSatisfy { $0.items.count == 1 && $0.lead.url?.folderPath == copy.path } && shots.map(\.rating).contains(4))
        model.askToDelete([shots[0].id])
        #expect(model.deletion?.files == 1)
        model.confirm(try #require(model.deletion))
        try await eventually("deleted") { !FileManager.default.fileExists(atPath: copy.appending(path: "SIM_0001.JPG").path) }
        #expect(names(original) == before && trash.names == ["SIM_0001.JPG"])

        // Both at once are two series, and what is changed in one stays there.
        model.browse(nil)
        await open(model, .all)
        #expect(session.groups.count == 2 && session.groups.map { $0.series?.kind } == [.bracket, .bracket] && session.groups.map(\.shots.count).sorted() == [2, 3])
        let copied = try #require(session.groups.first { $0.shots.count == 2 })
        model.rotate([copied.shots[0].id], by: 1)
        session.saveRecords()
        let next = try makeModel()
        await open(next, .folder(copy))
        #expect(next.session.groups.count == 1 && next.session.groups[0].shots.map(\.lead.turns).sorted() == [0, 1])
        await open(next, .today)
        #expect(next.session.groups.count == 1 && next.session.groups[0].shots.allSatisfy { $0.lead.turns == 0 })
    }

    @Test func cardsAreRecognized() {
        func isCard(_ folder: String, _ volume: String, _ content: [String], own: String = "/Users/a/Pictures/R5C Remote") -> Bool {
            PhotoLibrary.isCard(URL(filePath: folder).pathComponents, volume: URL(filePath: volume).pathComponents, content: content, own: URL(filePath: own).pathComponents)
        }
        let card = ["DCIM", "CONTENTS", "MISC"]
        // Photos, movies and the top of the card.
        for folder in ["/DCIM/100EOSR5", "/CONTENTS/CLIPS001", ""] { #expect(isCard("/Volumes/EOS_DIGITAL" + folder, "/Volumes/EOS_DIGITAL", card)) }
        #expect(isCard("/Volumes/EOS/dcim", "/Volumes/EOS", ["dcim"]))
        // A copy of a card in a folder of a disk, and the startup disk.
        #expect(!isCard("/Volumes/Archive/2026/DCIM/100EOSR5", "/Volumes/Archive", ["2026"]) && !isCard("/Users/a/DCIM", "/", ["DCIM", "Users"]))
        // Somebody saves to a disk that also has a folder DCIM. Only that folder of the app may be changed, and never DCIM itself.
        #expect(!isCard("/Volumes/SSD/Shoots/2026-12-20", "/Volumes/SSD", card, own: "/Volumes/SSD/Shoots") && isCard("/Volumes/SSD/Other", "/Volumes/SSD", card, own: "/Volumes/SSD/Shoots"))
        #expect(isCard("/Volumes/SSD/DCIM/100EOSR5", "/Volumes/SSD", card, own: "/Volumes/SSD/DCIM") && isCard("/Volumes/SSD/DCIM", "/Volumes/SSD", card, own: "/Volumes/SSD"))
    }

    /// With a real volume: R5C_DISK=1 swift test --filter cardInAReader
    @Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_DISK"] != nil))
    func cardInAReaderIsNeverChanged() async throws {
        let image = root.deletingLastPathComponent().appending(path: "card.dmg"), mount = root.deletingLastPathComponent().appending(path: "EOS_DIGITAL")
        func hdiutil(_ arguments: String...) throws {
            let process = Process()
            (process.executableURL, process.arguments, process.standardOutput) = (URL(filePath: "/usr/bin/hdiutil"), arguments, FileHandle.nullDevice)
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        try hdiutil("create", "-size", "20m", "-fs", "ExFAT", "-volname", "EOS_DIGITAL", image.path)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try hdiutil("attach", image.path, "-nobrowse", "-mountpoint", mount.path)
        defer { try? hdiutil("detach", mount.path, "-force") }
        let card = mount.appending(path: "DCIM/100EOSR5")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        for (index, seconds) in [1.0 / 125, 1.0 / 500, 1.0 / 30].enumerated() { for type in ["CR3", "JPG"] { try writePhoto(card.appending(path: "IMG_000\(index + 1).\(type)"), date: "2026:12:20 12:00:0\(index)", seconds: seconds) } }
        let before = names(card).filter { !$0.hasPrefix("._") }

        let model = try makeModel(), session = model.session
        // Choosing the card itself is enough.
        model.browse(mount)
        await session.opened()
        #expect(session.groups.count == 3 && session.cards.count == 1)
        await session.findSeries()
        let series = try #require(session.groups.first?.series)
        session.rate(shot: session.groups[0].shots[0].id, 5)
        model.rotate([session.groups[0].shots[0].id], by: 1)
        model.askToDelete(model.visibleShots(of: series.id))
        #expect(model.deletion == nil && model.errorText?.contains("card") == true)
        let (removal, _) = await session.delete(model.visibleShots(of: series.id))
        #expect(removal.items.isEmpty)
        model.merge(series.id, .exposure(savesLight: false))
        try await eventually("merged", within: .seconds(90)) { !model.isMerging }
        // Film from a card: the positive is saved on the Mac, and no settings for Lightroom next to the RAW file.
        let negative = session.groups[0].shots[0].id
        model.film.settings.writesCameraRaw = true
        model.film.settings.writesLUT = true
        model.setFilm([negative], isFilm: true)
        model.saveFilm([negative])
        try await eventually("positive", within: .seconds(60)) { !model.isMerging && names(root.appending(path: today)).contains { $0.hasSuffix("-Positive.cube") } }
        #expect(names(root.appending(path: today)).contains("IMG_0001-Positive.jpg") && model.status.contains("on a card"))
        // Movies are in another folder of the card.
        let clips = mount.appending(path: "CONTENTS/CLIPS001")
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        try Data([1]).write(to: clips.appending(path: "A001.MP4"))
        model.errorText = nil
        model.browse(clips)
        await session.opened()
        let clip = try #require(session.groups.first?.shots.first)
        session.rate(shot: clip.id, 2)
        model.askToDelete([clip.id])
        #expect(model.deletion == nil && model.errorText?.contains("card") == true)
        session.saveRecords()
        #expect(names(clips).filter { !$0.hasPrefix("._") } == ["A001.MP4"])
        #expect(names(card).filter { !$0.hasPrefix("._") } == before && trash.names.isEmpty)
        #expect(names(root.appending(path: today)).contains("IMG_0001-HDR.tif"))
        // Also after another folder has been opened.
        await open(model, .session)
        #expect(try session.destination(for: "Late.tif", in: card).folderPath == root.appending(path: today).path)
    }

    /// Recipes for Lightroom go next to RAW files, with the stars, but never over the work of another program.
    @Test func recipesForLightroomAreWrittenOnce() async throws {
        let folder = try day(today), model = try makeModel(), session = model.session
        for name in ["IMG_0001.CR3", "IMG_0002.CR3"] { try writePhoto(folder.appending(path: name)) }
        let foreign = Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><a crs:Exposure2012="+0.50"/></x:xmpmeta>"#.utf8)
        try foreign.write(to: folder.appending(path: "IMG_0002.xmp"))
        await open(model)
        let shots = Dictionary(uniqueKeysWithValues: session.items.map { ($0.name, $0.shot) }), first = try #require(shots["IMG_0001.CR3"]), second = try #require(shots["IMG_0002.CR3"])
        session.rate(shot: first, 4)
        model.film.settings.writesCameraRaw = true
        model.setFilm([first, second], isFilm: true)
        for round in 1...2 {
            model.saveFilm([first, second])
            try await eventually("saved", within: .seconds(60)) { !model.isMerging && session.items.count { $0.kind == .merged } == round * 2 }
        }
        let text = try String(contentsOf: folder.appending(path: "IMG_0001.xmp"), encoding: .utf8)
        #expect(text.contains("crs:ToneCurvePV2012Red") && Sidecar.read(folder.appending(path: "IMG_0001.xmp"))?.rating == 4)
        #expect(try Data(contentsOf: folder.appending(path: "IMG_0002.xmp")) == foreign && model.status.contains("another program"))
        // Other stars afterwards keep the recipe.
        session.rate(shot: first, 2)
        let later = try String(contentsOf: folder.appending(path: "IMG_0001.xmp"), encoding: .utf8)
        #expect(later.contains("crs:ToneCurvePV2012Red") && Sidecar.read(folder.appending(path: "IMG_0001.xmp"))?.rating == 2)
    }

    @Test func starsOfOtherProgramsCountForTheWholePhoto() async throws {
        let folder = try day(today), model = try makeModel(), session = model.session
        for type in ["CR3", "JPG"] { try writePhoto(folder.appending(path: "IMG_0001.\(type)")) }
        await open(model)
        let shot = try #require(session.items.first).shot, sidecar = Sidecar.url(for: folder.appending(path: "IMG_0001.CR3"))
        session.rate(shot: shot, -1)
        #expect(model.rejected == [shot])
        for (text, rating, turns) in [("<a xmp:Rating=\"4\" tiff:Orientation=\"6\"/>", 4, 1), ("<a xmp:Rating=\"0\" tiff:Orientation=\"1\"/>", 0, 0)] {
            try Data(text.utf8).write(to: sidecar)
            await open(model)
            #expect(session.items.count == 2 && session.items.allSatisfy { $0.rating == rating && $0.turns == turns } && model.rejected.isEmpty)
            session.saveRecords()
            let next = try makeModel()
            await open(next)
            #expect(next.session.items.allSatisfy { $0.rating == rating && $0.turns == turns })
        }
    }

    @Test func unreadableRecordsAreKept() async throws {
        let folder = try day(today), record = folder.appending(path: PhotoLibrary.recordName), url = folder.appending(path: "IMG_0001.JPG")
        try writePhoto(url)
        let first = try makeModel()
        await open(first)
        first.session.rate(shot: try #require(first.session.items.first).shot, 5)
        first.session.saveRecords()
        let content = try Data(contentsOf: record)
        // Not readable for a moment, and then in a format of a later version with the same number.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: record.path)
        let second = try makeModel()
        await open(second)
        second.session.rate(shot: try #require(second.session.items.first).shot, 1)
        second.session.saveRecords()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: record.path)
        #expect(try Data(contentsOf: record) == content)
        let later = try #require(String(data: content, encoding: .utf8)).replacingOccurrences(of: "\"photo\"", with: "\"hologram\"")
        try Data(later.utf8).write(to: record)
        let third = try makeModel()
        await open(third)
        third.session.rate(shot: try #require(third.session.items.first).shot, 2)
        third.session.saveRecords()
        #expect(try String(contentsOf: record, encoding: .utf8) == later)
        // Broken ones are set aside.
        try Data("broken".utf8).write(to: record)
        let fourth = try makeModel()
        await open(fourth)
        fourth.session.rate(shot: try #require(fourth.session.items.first).shot, 3)
        fourth.session.saveRecords()
        #expect(try String(contentsOf: folder.appending(path: ".r5c-remote-damaged.json"), encoding: .utf8) == "broken")
    }

    /// Only what is on the screen is deleted, also with “Delete Series”.
    @Test func deletingASeriesRespectsTheFilter() async throws {
        let model = try makeModel(), session = model.session
        _ = try await filled(model)
        let shots = session.groups.flatMap(\.shots).filter { $0.lead.kind == .photo }
        model.group(Set(shots.map(\.id)), as: .burst)
        let series = try #require(session.groups.first?.series).id
        session.rate([shots[0].id, shots[1].id], 4)
        #expect(model.visibleShots(of: series).count == 4)
        session.filter = .stars(3)
        #expect(model.visibleShots(of: series) == [shots[0].id, shots[1].id])
    }

    @Test func namesOfDifferentPhotosNeverMeet() async throws {
        let session = try makeModel().session, folder = try day(today)
        func item(_ name: String, _ shot: UUID? = nil) throws -> SessionItem {
            let id = session.add(.photo, name: name, detail: "", shot: shot, state: .copying)
            return try #require(session.items.first { $0.id == id })
        }
        func copy(_ item: SessionItem) throws -> String {
            let url = try session.destination(for: item)
            try writePhoto(url)
            session.update(item.id, .onMac(url))
            session.release(url)
            return url.lastPathComponent
        }
        // After the numbers have started again: a JPEG from before, then RAW and JPEG of another photo.
        #expect(try copy(item("IMG_0001.JPG")) == "IMG_0001.JPG")
        let raw = try item("IMG_0001.CR3"), jpeg = try item("IMG_0001.JPG", raw.shot)
        #expect(try copy(raw) == "IMG_0001-2.CR3" && copy(jpeg) == "IMG_0001-2.JPG")
        // Results and their light share one name that nothing else has.
        try Data([1]).write(to: folder.appending(path: "IMG_0001-HDR.exr"))
        #expect(try session.destination(for: "IMG_0001-HDR.jpg", in: folder, sharing: SessionStore.mergedTypes).lastPathComponent == "IMG_0001-HDR-2.jpg")
    }

    @Test func editedAndReplacedFilesAreNoticed() async throws {
        let folder = try day(today), url = folder.appending(path: "IMG_0001.JPG"), model = try makeModel()
        try writePhoto(url, date: "2026:12:20 12:00:00")
        await open(model)
        let shot = try #require(model.session.items.first).shot
        model.rotate([shot], by: 1)
        model.session.rate(shot: shot, 3)
        model.session.saveRecords()
        // Another program turns the photo itself.
        try writePhoto(url, orientation: 6, date: "2026:12:20 12:00:00", seconds: 1.0 / 60, rating: 1)
        let second = try makeModel()
        await open(second)
        #expect(second.session.items.map(\.turns) == [0] && second.session.items.map(\.rating) == [3])
        // Another photo with the same name.
        try writePhoto(url, date: "2026:12:21 08:00:00", seconds: 1.0 / 2000, rating: 2)
        let third = try makeModel()
        await open(third)
        #expect(third.session.items.map(\.rating) == [2] && third.session.items[0].detail.contains("1/2000"))
    }

    @Test func clipsAndStillsAreNotCalledResults() async throws {
        let folder = try day(today), model = try makeModel()
        for name in ["IMG_0001.JPG", "Still_1.png", "IMG_0001-Focus.tif"] { try writePhoto(folder.appending(path: name)) }
        for name in ["R5C_1.mov", "IMG_0001-Timelapse.mov"] { try Data([1]).write(to: folder.appending(path: name)) }
        await open(model)
        model.markAll()
        model.askToDelete(model.chosen)
        let request = try #require(model.deletion)
        #expect(request.photos.count == 3 && request.results == 2)
    }

    @Test func groupingByHandTurnsNothing() async throws {
        let folder = try day(today), model = try makeModel()
        for index in 1...3 { try writePhoto(folder.appending(path: "IMG_000\(index).CR3"), orientation: index == 1 ? 1 : 6) }
        await open(model)
        model.group(Set(model.session.items.map(\.shot)), as: .interval)
        #expect(model.session.groups.count == 1 && model.session.items.allSatisfy { $0.turns == 0 })
        #expect(!names(folder).contains { $0.hasSuffix(".xmp") })
    }

    /// A time-lapse that began yesterday stays together, in its folder and on the screen.
    @Test func seriesGoOnAfterMidnight() async throws {
        let session = try makeModel().session, yesterday = try day("2026-12-19"), series = session.begin(.interval)
        let first = yesterday.appending(path: "IMG_0001.JPG")
        try writePhoto(first)
        session.add(.photo, name: "IMG_0001.JPG", detail: "", series: series, state: .onMac(first))
        let id = session.add(.photo, name: "IMG_0002.JPG", detail: "", series: series, state: .copying), item = try #require(session.items.first { $0.id == id })
        #expect(try session.destination(for: item).folderPath == yesterday.path)
        #expect(session.place == .today && session.groups.map(\.shots.count) == [2])
    }

    @Test func seriesBeingTakenStayTogether() async throws {
        let model = try makeModel()
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil }
        model.startBracket()
        try await eventually("shooting") { !model.session.items.isEmpty }
        let series = try #require(model.session.items[0].series)
        model.ungroup(series)
        #expect(model.errorText != nil && model.session.series[series] != nil)
        try await eventually("finished") { model.isIdle && model.waitingCopies == 0 }
        model.ungroup(series)
        #expect(model.session.groups.allSatisfy { $0.series == nil })
    }

    @Test func closedFoldersAreNotMarkedAsSearched() async throws {
        let folder = try day("2026-12-18")
        for (index, seconds) in [1.0 / 125, 1.0 / 500, 1.0 / 30].enumerated() { try writePhoto(folder.appending(path: "IMG_000\(index + 1).JPG"), date: "2026:12:18 12:00:0\(index)", seconds: seconds) }
        let model = try makeModel(), session = model.session
        // With a filter, the hidden photos belong to the series too.
        session.filter = .stars(1)
        #expect(await session.findSeries(in: folder.path, among: ["IMG_0001.JPG"]) == 0)
        await open(model)
        session.filter = .all
        #expect(session.groups.map { $0.series?.kind } == [.bracket] && session.groups[0].shots.count == 3)
    }

    @Test func longTimeLapsesAreFoundQuickly() {
        let many = frames(0, Array(repeating: 8, count: 9_999), first: 1), brackets = frames(0, (0..<5_999).map { $0 % 3 == 2 ? 20 : 1 }, seconds: [1.0 / 60, 1.0 / 250, 1.0 / 15], first: 1), clock = ContinuousClock()
        var found: [SeriesFinder.Found] = [], pairs: [SeriesFinder.Found] = []
        let time = clock.measure {
            found = SeriesFinder.find(many)
            pairs = SeriesFinder.find(brackets)
        }
        #expect(found == [.init(kind: .interval, frames: 0..<10_000)] && pairs.count == 2_000)
        #expect(time < .seconds(1), "\(time)")
    }

    /// Cinema RAW Light cannot play in the app. Stepping over it opens nothing; a double-click opens its own app.
    @Test func unplayableMoviesOpenOnlyWhenAsked() async throws {
        let folder = try day(today), model = try makeModel()
        try Data("not a movie".utf8).write(to: folder.appending(path: "A001.CRM"))
        await open(model)
        let opened = OSAllocatedUnfairLock(initialState: [String]())
        model.openExternally = { url in opened.withLock { $0.append(url.lastPathComponent) } }
        let clip = try #require(model.session.groups.first?.shots.first)
        model.workspace = .viewer
        model.select(clip)
        try await eventually("said") { model.status.contains("cannot be played here") }
        #expect(opened.withLock { $0 }.isEmpty && model.viewing == .live)
        model.open(clip)
        try await eventually("opened") { opened.withLock { $0 } == ["A001.CRM"] }
    }

    // MARK: - Marking

    @Test func clicksMarkLikeInTheFinder() async throws {
        let model = try makeModel()
        _ = try await filled(model)
        let shots = model.session.groups.flatMap(\.shots), ids = shots.map(\.id)
        model.workspace = .grid
        model.click(shots[1])
        model.click(shots[3], modifiers: .shift)
        #expect(model.marked == Set(ids[1...3]) && model.selection == ids[3])
        model.click(shots[2], modifiers: .command)
        #expect(model.marked == [ids[1], ids[3]])
        model.click(shots[0], modifiers: .command)
        #expect(model.marked.count == 3 && model.selection == ids[0])
        model.rate(4)
        #expect(model.session.groups.flatMap(\.shots).map(\.rating) == [4, 4, 0, 4, 0])
        #expect(model.targets(of: shots[4]) == [ids[4]] && model.targets(of: shots[1]).count == 3)
        model.selectNeighbor(1)
        #expect(model.marked == [ids[1]])
        model.selectNeighbor(1, extends: true)
        model.selectNeighbor(1, extends: true)
        #expect(model.marked == Set(ids[1...3]))
        model.session.rate([ids[4]], -1)
        #expect(model.rejected == [ids[4]])
    }
}

@Test func sidecarsOfTheOldVersionAreStillOurs() throws {
    // Exactly what version 0.3.0 wrote.
    let old = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:CreatorTool="R5C Remote" xmp:Rating="-1"/>
     </rdf:RDF>
    </x:xmpmeta>

    """
    #expect(Sidecar.text(.init(rating: -1)) == old)
    let photo = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).CR3"), url = Sidecar.url(for: photo)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(old.utf8).write(to: url)
    Sidecar.write(.init(rating: 2, orientation: 8), for: photo)
    #expect(Sidecar.read(url) == .init(rating: 2, orientation: 8))
    // Other programs also write elements.
    try Data("<a><xmp:Rating>3</xmp:Rating><tiff:Orientation>6</tiff:Orientation></a>".utf8).write(to: url)
    #expect(Sidecar.read(url) == .init(rating: 3, orientation: 6))
    Sidecar.write(.init(rating: 1), for: photo)
    #expect(try String(contentsOf: url, encoding: .utf8) == "<a><xmp:Rating>1</xmp:Rating><tiff:Orientation>6</tiff:Orientation></a>")
}

@Test func datesOfPhotosKeepFractionsAndZones() throws {
    let a = try #require(PhotoFacts.date("2026:12:20 18:03:59", fraction: "25", offset: "+01:00")), b = try #require(PhotoFacts.date("2026:12:20 17:03:59", fraction: nil, offset: "+00:00"))
    #expect(abs(a.timeIntervalSince(b) - 0.25) < 0.001)
    #expect(PhotoFacts.date("    :  :     :  :  ", fraction: nil, offset: nil) == nil && PhotoFacts.date("0000:00:00 00:00:00", fraction: nil, offset: nil) == nil)
}
