import AppKit
import AVFoundation
import CameraCore
import FilmScan
@testable import Merging
@testable import Monitoring
import SwiftUI
import Testing
import USBLink
@testable import R5CRemote

/// Every photo has a name. After `limit` photos the card is full.
private actor PlainCamera: CameraBackend {
    nonisolated let displayName = "Plain"
    private var count = 0, announced: [CapturedFile] = []
    private let limit: Int
    init(limit: Int = .max) { self.limit = limit }
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [CameraSetting(key: .shutterSpeed, label: "Shutter", group: "E", value: "1/125", choices: ["1/60", "1/125"])] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported(key.rawValue) }
    func capture(_ kind: Exposure) async throws -> CaptureResult {
        guard count < limit else { throw CameraError.deviceFailure("The card is full.") }
        count += 1
        return CaptureResult(files: [CapturedFile(folder: "/", name: "IMG_\(count).JPG")], date: Date())
    }
    func recordOnBody() { announced.append(CapturedFile(folder: "/", name: "MVI_0007.MP4")) }
    func newFiles(within limit: Duration) async throws -> [CapturedFile] {
        defer { announced = [] }
        return announced
    }
    func download(_ file: CapturedFile, to destination: URL) async throws {
        try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: destination, as: .jpeg)
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// Copies fail as `problem` says. The card can be changed for one on which photos with the same names were taken at another time.
private actor MoodyCamera: CameraBackend {
    nonisolated let displayName = "Moody"
    private let identity: Int, types: [String]
    private var count = 0, drive: String?, problem: @Sendable (CapturedFile) -> String?, cardAge: TimeInterval = 0
    init(_ identity: Int = 1, types: [String] = ["JPG"], drive: String? = nil, problem: @escaping @Sendable (CapturedFile) -> String? = { _ in nil }) { (self.identity, self.types, self.drive, self.problem) = (identity, types, drive, problem) }
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer], identity: identity) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] {
        [CameraSetting(key: .shutterSpeed, label: "Shutter", group: "E", value: "1/125", choices: ["1/60", "1/125"])] + (drive.map { [CameraSetting(key: .driveMode, label: "Drive", group: "D", value: $0, choices: ["Single", "Continuous high speed"])] } ?? [])
    }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        try await Task.sleep(for: .milliseconds(100))
        drive = value
        return CameraSetting(key: key, label: "", group: "", value: value, choices: [])
    }
    func capture(_ kind: Exposure) async throws -> CaptureResult {
        count += 1
        return CaptureResult(files: types.map { CapturedFile(folder: "/", name: "IMG_\(count).\($0)") }, date: Date())
    }
    func change(cardAge: TimeInterval = 0, problem: @escaping @Sendable (CapturedFile) -> String? = { _ in nil }) { (self.cardAge, self.problem) = (cardAge, problem) }
    func download(_ file: CapturedFile, to destination: URL) async throws {
        try await Task.sleep(for: .milliseconds(20))
        if let text = problem(file) { throw CameraError.deviceFailure(text) }
        let image = try #require(CIContext().createCGImage(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64)), from: CGRect(x: 0, y: 0, width: 96, height: 64)))
        let taken = Date(timeIntervalSinceNow: -cardAge).formatted(Date.VerbatimFormatStyle(format: "\(year: .defaultDigits):\(month: .twoDigits):\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let target = try #require(CGImageDestinationCreateWithURL(destination as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, image, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]] as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
    }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

/// Hands photos over that are on this Mac already, as the helper does for a Sony or a Fujifilm.
private actor HandingCamera: CameraBackend {
    nonisolated let displayName = "Handing"
    private var files: [CapturedFile]
    private let model: String
    init(_ files: [CapturedFile], model: String = "Sony Alpha-A7 IV") { (self.files, self.model) = (files, model) }
    func connect() async throws -> CameraInfo { CameraInfo(model: model, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer], identity: 7) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported("settings") }
    func capture(_ exposure: Exposure) async throws -> CaptureResult { CaptureResult(files: [files.removeFirst()], date: Date()) }
    func download(_ file: CapturedFile, to destination: URL) async throws { Issue.record("The camera was asked for a photo that is on this Mac.") }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

/// Full disks, protected folders, damaged files and odd numbers: nothing may be lost without a word.
@MainActor
@Suite(.serialized)
struct EdgeTests {
    private func connected(_ workflow: Workflow, _ camera: any CameraBackend) async throws -> AppModel {
        let model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : camera })
        model.begin(workflow)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        return model
    }

    private func interval(_ model: AppModel, _ count: Int, makesMovie: Bool = false) async throws {
        (model.plan.seriesFrames, model.plan.intervalSeconds, model.plan.delaySeconds, model.plan.intervalMovie, model.plan.drawsTrails) = (count, 0.05, 0, makesMovie, false)
        model.startInterval()
        try await eventually("series") { !model.isSequenceRunning && model.waitingCopies == 0 }
    }

    private func folder(isProtected: Bool) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if isProtected { try protect(url, true) }
        return url
    }

    private func protect(_ url: URL, _ isProtected: Bool) throws { try FileManager.default.setAttributes([.posixPermissions: isProtected ? 0o555 : 0o755], ofItemAtPath: url.path) }

    // MARK: - Copying

    @Test func photosOnlyOnTheCardAreSaidAndCopiedAgain() async throws {
        let model = try await connected(.timeLapse, PlainCamera()), base = try folder(isProtected: true)
        defer { try? protect(base, false) }
        model.session.folder = base.appending(path: "Shoot", directoryHint: .isDirectory)
        try await interval(model, 6)
        #expect(model.uncopied.count == 6 && model.notice?.title == "6 photos are only on the card")
        // Once for each reason, not once for each photo.
        model.notice = nil
        model.capture()
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.uncopied.count == 7 }
        #expect(model.notice == nil)
        try protect(base, false)
        model.copyMissing()
        try await eventually("copied") { model.waitingCopies == 0 }
        #expect(model.uncopied.isEmpty && model.session.items.count == 7 && model.session.items.allSatisfy { $0.url != nil } && model.notice == nil)
        await model.shutdown()
    }

    private func shoot(_ model: AppModel) async throws {
        model.capture()
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 }
        // The message comes right afterwards.
        try await Task.sleep(for: .milliseconds(50))
    }

    /// The RAW file does not fit, the small JPEG does.
    @Test func aLostRAWNextToAGoodJPEGIsSaid() async throws {
        let model = try await connected(.studio, MoodyCamera(types: ["CR3", "JPG"]) { $0.name.hasSuffix("CR3") ? "Only a part arrived." : nil })
        try await shoot(model)
        #expect(model.uncopied.map(\.name) == ["IMG_1.CR3"] && model.notice?.title == "One photo is only on the card")
        await model.shutdown()
    }

    @Test func aGapInASeriesIsSaid() async throws {
        let model = try await connected(.timeLapse, MoodyCamera { ["IMG_3.JPG", "IMG_4.JPG", "IMG_5.JPG"].contains($0.name) ? "The disk is gone." : nil })
        try await interval(model, 10)
        try await eventually("said") { model.notice != nil }
        #expect(model.uncopied.count == 3 && model.notice?.title == "3 photos are only on the card")
        await model.shutdown()
    }

    /// The reason contains the name of the file, and the disk stays full.
    @Test func oneMessageIsEnough() async throws {
        let model = try await connected(.studio, MoodyCamera { "Only a part of \($0.name) arrived." })
        var said = 0
        for _ in 0..<4 {
            try await shoot(model)
            if model.notice != nil { said += 1 }
            model.notice = nil
        }
        #expect(said == 1 && model.uncopied.count == 4)
        await model.shutdown()
    }

    /// While the drive mode is being put back, the copy has failed already.
    @Test func aFailureBeforeTheReleaseIsOver() async throws {
        let model = try await connected(.film, MoodyCamera(drive: "Continuous high speed") { _ in "The folder is protected." })
        model.hasFocused = true
        try await shoot(model)
        try await eventually("said") { model.notice != nil }
        #expect(model.uncopied.count == 1)
        await model.shutdown()
    }

    /// Two bodies number their photos alike, and so do two cards.
    @Test func onlyTheRightCameraAndCardBringAPhoto() async throws {
        let first = MoodyCamera(1) { $0.name == "IMG_2.JPG" ? "The disk is gone." : nil }, second = MoodyCamera(2)
        var cameras: [any CameraBackend] = [first, second, first]
        let model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : cameras.removeFirst() })
        model.begin(.studio)
        for (index, identity) in [1, 2, 1].enumerated() {
            model.connectConfirmedUSB()
            try await eventually("camera") { model.info?.identity == identity && model.isIdle }
            if index == 0 {
                try await shoot(model)
                try await shoot(model)
                #expect(model.uncopied.count == 1)
            }
            let missing = try #require(model.uncopied.first)
            if index == 1 {
                #expect(!model.canCopy(missing))
                model.copyMissing()
                #expect(model.waitingCopies == 0 && model.uncopied.count == 1)
            }
        }
        // Another card, on which IMG_2 is from last week.
        await first.change(cardAge: 7 * 86_400)
        model.copyMissing()
        try await eventually("refused") { model.waitingCopies == 0 }
        #expect(model.uncopied.count == 1 && model.session.items.count == 2)
        if case .failed(let reason) = model.uncopied.first?.state { #expect(reason.contains("another photo named IMG_2.JPG")) }
        await first.change()
        model.copyMissing()
        try await eventually("copied") { model.waitingCopies == 0 }
        #expect(model.uncopied.isEmpty)
        await model.shutdown()
    }

    // MARK: - Photos that the camera does not keep

    private func waiting(_ names: [String]) throws -> (room: URL, files: [CapturedFile]) {
        let room = try folder(isProtected: false)
        return (room, try names.map { name in
            let place = try WaitingRoom.place(for: name, in: room)
            try Data(name.utf8).write(to: place)
            return CapturedFile(folder: "/", name: name, localPath: place.path(percentEncoded: false))
        })
    }

    /// Such a photo exists only here, so it moves on even if the user does not want copies, and waits if it cannot.
    @Test func photosOnlyOnThisMacAreNeverLost() async throws {
        let (room, files) = try waiting(["DSC00001.ARW", "DSC00002.ARW"]), base = try folder(isProtected: true), camera = HandingCamera(files)
        defer { try? protect(base, false) }
        let model = try await connected(.studio, camera)
        model.waitingRoom = room
        model.session.copiesPhotos = false
        model.session.folder = base.appending(path: "Shoot", directoryHint: .isDirectory)
        try await shoot(model)
        #expect(model.uncopied.count == 1 && model.notice?.title == "One photo is not in its folder yet" && model.notice?.text.contains("on this Mac") == true && model.notice?.text.contains("format") == false)
        #expect(WaitingRoom.files(in: room).count == 2)
        // The camera is not needed any more.
        model.select(connection: .none)
        try await eventually("gone") { model.info == nil }
        try protect(base, false)
        #expect(model.uncopied.allSatisfy(model.canCopy))
        model.copyMissing()
        try await eventually("moved") { model.waitingCopies == 0 }
        let copy = try Data(contentsOf: #require(model.session.items.first?.url))
        #expect(model.uncopied.isEmpty && copy == Data("DSC00001.ARW".utf8) && WaitingRoom.files(in: room).count == 1)
        await model.shutdown()
    }

    private func picture(taken: Date) throws -> Data {
        let area = CGRect(x: 0, y: 0, width: 96, height: 64), data = NSMutableData(), format = Date.VerbatimFormatStyle(format: "\(year: .defaultDigits):\(month: .twoDigits):\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian))
        let image = try #require(CIContext().createCGImage(CIImage(color: .gray).cropped(to: area), from: area)), target = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, image, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken.formatted(format)]] as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
        return data as Data
    }

    /// The clock of the camera was never set. For a photo on a card that means another card, but this one is the only copy.
    @Test func aWrongClockCostsNoPhoto() async throws {
        let (room, files) = try waiting(["DSC00001.JPG"]), base = try folder(isProtected: true), old = try picture(taken: Date(timeIntervalSinceNow: -900 * 86_400))
        defer { try? protect(base, false) }
        try old.write(to: URL(filePath: #require(files[0].localPath)))
        let model = try await connected(.studio, HandingCamera(files))
        model.waitingRoom = room
        model.session.folder = base.appending(path: "Shoot", directoryHint: .isDirectory)
        try await shoot(model)
        #expect(model.uncopied.count == 1)
        try protect(base, false)
        model.copyMissing()
        try await eventually("moved") { model.waitingCopies == 0 }
        let url = try #require(model.session.items.first?.url)
        #expect(model.uncopied.isEmpty && FileManager.default.contentsEqual(atPath: url.path, andPath: url.path) && (try? Data(contentsOf: url)) == old)
        await model.shutdown()
    }

    /// Whatever goes wrong on the way, one complete copy is always there.
    @Test func theWaitingFileGoesLast() throws {
        let (room, files) = try waiting(["DSC00001.ARW"]), path = try #require(files[0].localPath), target = room.appending(path: "there/DSC00001.ARW"), content = Data("DSC00001.ARW".utf8)
        // No folder, then a file with this name.
        #expect(throws: (any Error).self) { try WaitingRoom.deliver(path, to: target) }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("another".utf8).write(to: target)
        #expect(throws: (any Error).self) { try WaitingRoom.deliver(path, to: target) }
        #expect(try Data(contentsOf: URL(filePath: path)) == content && Data(contentsOf: target) == Data("another".utf8))
        // A rest of an earlier attempt does not matter.
        try FileManager.default.removeItem(at: target)
        try Data("half".utf8).write(to: target.appendingPathExtension("part"))
        try WaitingRoom.deliver(path, to: target)
        #expect(try Data(contentsOf: target) == content && !FileManager.default.fileExists(atPath: path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["DSC00001.ARW"])
        #expect(WaitingRoom.hasSpace(in: room.appending(path: "a/b/c"), for: 1) && !WaitingRoom.hasSpace(in: room, for: .max))
    }

    /// Nobody may be told that a photo is safe if nobody knows.
    @Test func onlyWhatIsSafeIsCalledSafe() {
        func item(_ file: CapturedFile) -> SessionItem { SessionItem(kind: .photo, name: file.name, date: .now, detail: "", file: file, state: .failed("full")) }
        let card = item(CapturedFile(folder: "/", name: "IMG_1.CR3")), waits = item(CapturedFile(folder: "/", name: "A.ARW", localPath: "/tmp/A.ARW")), unsaved = item(CapturedFile(folder: "/", name: "B.RAF", isHandedOver: true))
        // The words for an R5 C are those from before.
        #expect(AppModel.whereabouts(of: [card]) == ("One photo is only on the card", "The originals are safe on the camera's card. Do not format it yet."))
        #expect(AppModel.whereabouts(of: [waits]).text.hasPrefix("It is safe in a waiting folder"))
        let text = AppModel.whereabouts(of: [unsaved]).text
        #expect(!text.contains("safe") && text.contains("look at its card"))
        let all = AppModel.whereabouts(of: [card, waits, unsaved])
        #expect(all.title == "3 photos are not in their folder yet" && all.text.contains("1 of them is safe") && all.text.contains("1 of them could not be saved") && all.text.contains("do not format"))
    }

    /// The app was ended too early, and the next start brings the photos. If it cannot, they stay and it says where.
    @Test func theNextStartFetchesWhatWaits() async throws {
        let (room, _) = try waiting(["DSC00001.ARW", "DSC00001.JPG", "DSC00002.ARW"]), base = try folder(isProtected: true)
        defer { try? protect(base, false) }
        let model = try AppModel(defaults: temporaryDefaults(), makeBackend: { _ in nil })
        model.waitingRoom = room
        model.session.folder = base.appending(path: "Shoot", directoryHint: .isDirectory)
        await model.fetchWaiting()
        #expect(model.notice?.title == "Photos are still waiting" && model.notice?.text.contains(room.lastPathComponent) == true && WaitingRoom.files(in: room).count == 3)
        try protect(base, false)
        model.notice = nil
        await model.fetchWaiting()
        #expect(model.notice?.title == "3 photos were still waiting" && WaitingRoom.files(in: room).isEmpty && model.session.items.count == 3 && model.session.items.allSatisfy { $0.url != nil })
        model.notice = nil
        await model.fetchWaiting()
        #expect(model.notice == nil)
        await model.shutdown()
    }

    /// The note belongs to the others. Somebody with an R5 C never sees it.
    @Test func onlyOtherBrandsAreExperimental() async throws {
        for (name, brand) in [("Canon EOS R5 C", nil), ("Canon EOS R5 Mark II", nil), ("Nikon Z6", CameraBrand.nikon), ("Fujifilm X-T3", .fujifilm)] as [(String, CameraBrand?)] {
            let model = try await connected(.studio, HandingCamera([], model: name))
            #expect(model.experimentalBrand == brand, "\(name)")
            await model.shutdown()
        }
    }

    /// It could take many minutes, while no photo can be taken.
    @Test func moviesOfOtherCamerasStayOnTheCard() async throws {
        let camera = PlainCamera(), model = try await connected(.studio, camera)
        await camera.recordOnBody()
        model.capture()
        try await eventually("both") { model.isIdle && model.waitingCopies == 0 && model.session.items.count == 2 }
        let movie = try #require(model.session.items.first { $0.kind == .movie })
        #expect(movie.state == .onCard && movie.name == "MVI_0007.MP4" && model.uncopied.isEmpty)
        #expect(!model.canCopy(movie))
        await model.shutdown()
    }

    // MARK: - Series

    @Test func oneDamagedPhotoDoesNotCostTheMovie() async throws {
        let model = try await connected(.timeLapse, PlainCamera())
        try await interval(model, 30)
        let series = try #require(model.session.items.first?.series), shots = model.session.shots(of: series)
        for index in [0, 15] { try Data().write(to: try #require(shots[index].lead.url)) }
        model.merge(series, .movie(MovieSettings(size: .hd), .interval))
        try await eventually("movie") { !model.isMerging }
        #expect(model.session.items.contains { $0.kind == .movie } && model.errorText == nil)
        #expect(model.notice?.text.contains("IMG_1.JPG, IMG_16.JPG") == true, "\(model.notice?.text ?? "")")
        await model.shutdown()
    }

    /// The brightness of each frame of the movie.
    private func levels(_ movie: URL) async throws -> [Int] {
        let asset = AVURLAsset(url: movie), track = try #require(try await asset.loadTracks(withMediaType: .video).first), reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        var result: [Int] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let image = CMSampleBufferGetImageBuffer(buffer) else { continue }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            result.append(Int(CVPixelBufferGetBaseAddress(image)!.advanced(by: CVPixelBufferGetBytesPerRow(image) * 90 + 640).assumingMemoryBound(to: UInt8.self).pointee))
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
        }
        return result
    }

    /// Ten photos from dark to bright. A gap shows its neighbor, never the other end, and a file that ends after its header counts as unreadable too.
    @Test(arguments: MovieSettings.Order.allCases, [0, 9]) func aGapShowsItsNeighbor(order: MovieSettings.Order, broken: Int) async throws {
        let place = try folder(isProtected: false)
        for length in [0, 200, 700] {
            let photos = try (0..<10).map { index in
                let url = place.appending(path: "\(length)-\(index).jpg")
                try PixelFrame(width: 320, height: 180, bgra: [UInt8](repeating: UInt8(20 + index * 20), count: 320 * 180 * 4)).write(to: url, as: .jpeg)
                if index == broken { try Data(contentsOf: url).prefix(length).write(to: url) }
                return url
            }
            let movie = place.appending(path: "\(length).mov"), missing = try await TimeLapse.write(photos, to: movie, settings: MovieSettings(size: .hd, order: order)), seen = try await levels(movie)
            #expect(missing == [photos[broken]] && seen.count == order.length(10) && zip(seen, seen.dropFirst()).allSatisfy { abs($0 - $1) < 60 }, "\(length): \(seen)")
        }
    }

    /// Mostly unreadable is no movie.
    @Test func aMovieNeedsPhotos() async throws {
        let place = try folder(isProtected: false), files = (0..<6).map { place.appending(path: "\($0).jpg") }
        for (index, file) in files.enumerated() { if index == 0 { try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: file, as: .jpeg) } else { try Data().write(to: file) } }
        await #expect(throws: (any Error).self) { try await TimeLapse.write(files, to: place.appending(path: "a.mov"), settings: MovieSettings(size: .hd)) }
        #expect(!FileManager.default.fileExists(atPath: place.appending(path: "a.mov").path))
    }

    @Test func aFullCardStillMakesTheMovie() async throws {
        let model = try await connected(.timeLapse, PlainCamera(limit: 8))
        try await interval(model, 50, makesMovie: true)
        try await eventually("movie") { !model.isMerging && model.session.items.contains { $0.kind == .movie } }
        #expect(model.errorText?.contains("full") == true && model.session.items.count { $0.kind == .photo } == 8)
        await model.shutdown()
    }

    @Test func quittingAsksDuringASeries() async throws {
        let model = try await connected(.timeLapse, PlainCamera())
        #expect(model.runningWork == nil)
        (model.plan.seriesFrames, model.plan.intervalSeconds, model.plan.delaySeconds) = (100, 30, 0)
        model.startInterval()
        try await eventually("waiting") { (model.progress?.completed ?? 0) >= 1 && model.waitingCopies == 0 }
        #expect(model.runningWork?.text.contains("1 of 100 photos") == true)
        await model.shutdown()
        #expect(model.runningWork == nil)
    }

    // MARK: - Files

    @Test func starsThatCannotBeSavedAreSaid() async throws {
        let place = try folder(isProtected: false)
        for index in 0..<3 { try PixelFrame(width: 96, height: 64, bgra: [UInt8](repeating: 90, count: 96 * 64 * 4)).write(to: place.appending(path: "IMG_\(index).JPG"), as: .jpeg) }
        try protect(place, true)
        defer { try? protect(place, false) }
        let model = try AppModel(defaults: temporaryDefaults())
        model.browse(place)
        await model.session.opened()
        for stars in [5, 4] {
            model.rate(Set(model.session.items.map(\.shot)), stars)
            model.session.saveRecords()
        }
        try await eventually("said") { model.notice != nil }
        #expect(model.notice?.title == "Stars and series cannot be saved here")
    }

    @Test func aLUTIsNotOverwritten() async throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.begin(.film)
        model.select(connection: .simulatedPhoto)
        try await eventually("live") { model.isLive }
        model.capture()
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.session.items.first?.url != nil }
        let photo = try #require(model.session.items.first?.url), lut = photo.deletingLastPathComponent().appending(path: photo.deletingPathExtension().lastPathComponent + "-Positive.cube")
        try Data("mine".utf8).write(to: lut)
        model.film.settings.writesLUT = true
        model.saveFilm([try #require(model.session.items.first?.shot)])
        try await eventually("saved") { !model.isMerging && model.session.items.count == 2 }
        #expect(try Data(contentsOf: lut) == Data("mine".utf8) && FileManager.default.fileExists(atPath: lut.path.replacing("-Positive.cube", with: "-Positive-2.cube")))
        await model.shutdown()
    }

    @Test func aStillFromAShortcutIsThere() async throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.begin(.liveMovie)
        model.select(connection: .simulatedPhoto)
        try await eventually("live") { model.isLive && model.canGrabStill }
        let answer = try await model.perform(.still)
        #expect(answer.hasPrefix("Saved Still_") && model.session.items.contains { $0.kind == .still && $0.url != nil })
        await model.shutdown()
    }

    /// Another input would start the picture again and end the recording.
    @Test func theSoundStaysDuringARecording() async throws {
        let model = try AppModel(defaults: temporaryDefaults())
        model.begin(.liveMovie)
        model.select(connection: .simulatedPhoto)
        try await eventually("live") { model.isLive }
        model.toggleMacRecording()
        try await eventually("recording") { model.isRecordingOnMac }
        #expect(model.runningWork != nil)
        model.select(audio: CaptureDeviceSource.Device(id: "none", name: "Microphone"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.audio == nil && model.isRecordingOnMac && model.notice != nil)
        await model.shutdown()
    }

    /// In a country with another calendar, the year would be 2569.
    @Test func namesUseTheYearEverybodyKnows() {
        #expect(AppModel.timestamp.hasPrefix(String(Calendar(identifier: .gregorian).component(.year, from: Date()))))
    }

    // MARK: - Keys

    /// macOS sends a shortcut again and again while its keys are held down.
    @Test func aHeldShortcutActsOnce() throws {
        var count = 0
        for index in 0..<5 {
            once(for: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: index > 0, keyCode: 15))) { count += 1 }
        }
        #expect(count == 1)
        // Clicks count each time, and so does a command that no event has caused.
        once(for: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))) { count += 1 }
        once(for: nil) { count += 1 }
        #expect(count == 3)
    }

    // MARK: - Numbers

    @Test func numbersAsPeopleTypeThem() {
        for (text, value) in ["2.5": 2.5, "2,5": 2.5, "0,5": 0.5, "0.125": 0.125, "0,125": 0.125, "1,000": 1000, " 30 ": 30, "−3": -3, "1.000": 1, "12,": 12] as [String: Double] { #expect(Double(typed: text) == value, "\(text)") }
        for text in ["", "NaN", "∞", "inf", "1e21", "9999999", "2,5,1", "3 s", "0x10"] { #expect(Double(typed: text) == nil, "\(text)") }
        for (text, value) in ["100": 100, "1.000": 1000, "1,000": 1000, "1 000": 1000, "12.500": 12_500, "-2": -2] as [String: Int] { #expect(Int(typed: text) == value, "\(text)") }
        for text in ["", "2,5", "2.5", "1.0000", "1000000000000", "1.00.000", "a"] { #expect(Int(typed: text) == nil, "\(text)") }
        #expect(1234.5.typed == "1234.5" && 1234.typed == "1234" && Double(typed: 1234.5.typed) == 1234.5)
    }

    private struct Field: View {
        final class Box { var value = 1.0 }
        let box: Box
        @State var value = 1.0
        var body: some View { NumberField(label: "Interval", value: $value).onChange(of: value) { box.value = value } }
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    /// The number pad of a German keyboard types a comma.
    @Test(arguments: [("2,5", 2.5), ("0,5", 0.5), ("∞", 1)])
    func theFieldTakesACommaToo(text: String, value: Double) async throws {
        _ = NSApplication.shared
        let box = Field.Box(), window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Field(box: box))
        window.orderBack(nil)
        defer { window.close() }
        func field() -> NSTextField? { window.contentView.flatMap { views($0).compactMap { $0 as? NSTextField }.first { $0.isEditable } } }
        try await eventually("field") { field() != nil }
        let input = try #require(field())
        #expect(window.makeFirstResponder(input))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        window.makeFirstResponder(nil)
        try await eventually("taken") { input.stringValue == value.typed && box.value == value }
    }

    @Test func oddNumbersFromBeforeDoNoHarm() async throws {
        let defaults = try temporaryDefaults(), model = try AppModel(defaults: defaults)
        model.plan.settleSeconds = 1e21
        #expect(model.focusStack.settle < .seconds(1e9))
        model.plan.settleSeconds = .nan
        #expect(model.focusStack.settle == .zero)
        model.plan.settleSeconds = 1
        #expect(MovieSettings.Order.allCases.allSatisfy { order in (0..<5).allSatisfy { order.length($0) == order.frames($0).count } } && MovieSettings.Order.thereAndBack.length(1_000_000_000_000) > 0)
        // What cannot be written does not remove what is saved.
        model.begin(.macro)
        model.keepChoices()
        let saved = defaults.data(forKey: "workflowSettings")
        model.workflowSettings.trailMinutes = .infinity
        #expect(saved != nil && defaults.data(forKey: "workflowSettings") != nil)
        for text in ["inf", "nan", "-inf", "1e300"] { for format in [ValueFormat.stops, .angle, .shutter, .duration, .aperture] { _ = format.text(text) } }
        await model.shutdown()
    }
}
