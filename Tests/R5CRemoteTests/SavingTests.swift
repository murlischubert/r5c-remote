import AppKit
@testable import CameraCore
import CryptoKit
import Foundation
import os
import Testing
@testable import R5CRemote

private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests/\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func names(in folder: URL) -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: folder.filePath)) ?? []).filter { ($0 as NSString).pathExtension != "" && !$0.contains(".r5c-remote") }.sorted() }

// MARK: - Names

@Test func namesFollowThePattern() {
    let day = Date(timeIntervalSince1970: 1_798_600_000), zone = TimeZone(identifier: "Europe/Berlin")!
    func stem(_ template: FileNaming.Template, _ name: String) -> String { FileNaming(template: template, name: name).stem(camera: "IMG_0042", date: day, timeZone: zone) }
    #expect(stem(.camera, "Smith") == "IMG_0042" && stem(.nameNumber, "Smith") == "Smith" && stem(.dateNameNumber, "Smith") == "2026-12-30_Smith" && stem(.nameCamera, "Smith") == "Smith_IMG_0042" && stem(.dateCamera, "Smith") == "2026-12-30_IMG_0042")
    // Nothing typed yet.
    #expect(stem(.nameNumber, " ") == "Photo" && stem(.dateNameNumber, "") == "2026-12-30" && stem(.nameCamera, "") == "IMG_0042")
    // Nobody leaves the folder with a name, hides a file or breaks a path.
    #expect(FileNaming(name: "../../Müller & Co: Winter/Summer\n").cleanName == "-..-Müller & Co- Winter-Summer-")
    #expect(FileNaming(name: "...secret").cleanName == "secret" && FileNaming(name: String(repeating: "a", count: 300)).cleanName.count == 60)
    // Some characters take many bytes, and a file name has only 255.
    #expect(FileNaming(name: String(repeating: "👩‍🚀", count: 60)).cleanName.utf8.count <= 180)
    #expect(FileNaming.highest(of: "Smith", in: ["Smith_0007.CR3", "Smith_0007.JPG", "smith_0012-2.CR3", "Smith_IMG_0099.CR3", "Smithers_0100.CR3", "Smith_12.CR3", "notes.txt"]) == 12)
    #expect(FileNaming.numbered("Smith", 7) == "Smith_0007" && FileNaming.numbered("Smith", 12345) == "Smith_12345" && FileNaming(template: .nameNumber, name: "Smith").example() == "Smith_0001.CR3")
}

/// RAW and JPEG at once, or the same photo on two cards.
private actor PairCamera: CameraBackend {
    nonisolated let displayName = "Pair"
    private var count = 0
    private let folders: [String], types: [String]
    init(folders: [String] = ["/card"], types: [String] = ["CR3", "JPG"]) { (self.folders, self.types) = (folders, types) }
    func connect() async throws -> CameraInfo { CameraInfo(model: displayName, mode: .photo, capabilities: [.settings, .stillCapture, .fileTransfer]) }
    func disconnect() async {}
    func settings() async throws -> [CameraSetting] { [] }
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting { throw CameraError.unsupported(key.rawValue) }
    func capture(_ exposure: Exposure) async throws -> CaptureResult {
        count += 1
        return CaptureResult(files: folders.flatMap { folder in types.map { CapturedFile(folder: folder, name: "IMG_\(1000 + count).\($0)") } }, date: Date())
    }
    func download(_ file: CapturedFile, to destination: URL) async throws { try Data((file.folder + file.name).utf8).write(to: destination) }
    func setRecording(_ recording: Bool) async throws {}
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {}
}

@MainActor
@Suite(.serialized)
struct SavingTests {
    private func connected(_ camera: any CameraBackend, _ defaults: UserDefaults, freeSpace: (@Sendable (URL) -> Int64?)? = nil) async throws -> AppModel {
        let model = try AppModel(defaults: defaults, makeBackend: { $0 == .none ? nil : camera }, freeSpace: freeSpace)
        model.connectConfirmedUSB()
        try await eventually("connected") { model.info != nil }
        return model
    }

    private func shoot(_ model: AppModel, _ count: Int = 1) async throws {
        for _ in 0..<count {
            model.capture()
            try await eventually("photo") { model.isIdle && model.waitingCopies == 0 }
        }
    }

    @Test func filesOfOnePhotoShareTheirName() async throws {
        let defaults = try temporaryDefaults(), model = try await connected(PairCamera(), defaults), folder = model.session.folder
        model.session.naming = FileNaming(template: .nameNumber, name: "Smith")
        try await shoot(model, 3)
        #expect(names(in: folder).map { ($0 as NSString).lastPathComponent } == ["Smith_0001.CR3", "Smith_0001.JPG", "Smith_0002.CR3", "Smith_0002.JPG", "Smith_0003.CR3", "Smith_0003.JPG"])
        #expect(model.session.visibleShots.count == 3 && model.session.items.first?.name.hasPrefix("Smith_0003") == true)
        // The content is the right one, although the camera calls it something else.
        let day = try #require(model.session.items.first?.url?.deletingLastPathComponent())
        #expect(try String(contentsOf: day.appending(path: "Smith_0002.CR3"), encoding: .utf8) == "/cardIMG_1002.CR3")
        // Another client begins again, and coming back goes on where it was.
        model.session.naming.name = "Jones"
        try await shoot(model)
        model.session.naming.name = "Smith"
        try await shoot(model)
        #expect(names(in: day).contains("Jones_0001.CR3") && names(in: day).contains("Smith_0004.JPG"))
        await model.shutdown()
        // After a restart too, although somebody has deleted a photo in between.
        try FileManager.default.removeItem(at: day.appending(path: "Smith_0002.CR3"))
        let later = try await connected(PairCamera(), defaults)
        #expect(later.session.naming == FileNaming(template: .nameNumber, name: "Smith"))
        try await shoot(later)
        #expect(names(in: day).contains("Smith_0005.CR3") && !names(in: day).contains("Smith_0002.CR3"))
        await later.shutdown()
    }

    @Test func theSamePhotoFromTwoCardsKeepsItsNumber() async throws {
        let model = try await connected(PairCamera(folders: ["/one", "/two"], types: ["CR3"]), temporaryDefaults()), folder = model.session.folder
        model.session.naming = FileNaming(template: .nameNumber, name: "Smith")
        try await shoot(model, 2)
        #expect(names(in: folder).map { ($0 as NSString).lastPathComponent } == ["Smith_0001-2.CR3", "Smith_0001.CR3", "Smith_0002-2.CR3", "Smith_0002.CR3"])
        #expect(model.session.visibleShots.count == 2)
        await model.shutdown()
    }

    @Test func withoutAPatternNothingChanges() async throws {
        let model = try await connected(PairCamera(), temporaryDefaults()), folder = model.session.folder
        try await shoot(model)
        #expect(names(in: folder).map { ($0 as NSString).lastPathComponent } == ["IMG_1001.CR3", "IMG_1001.JPG"])
        await model.shutdown()
    }

    // MARK: - Second copies

    @Test func everyPhotoGetsASecondCopy() async throws {
        let model = try await connected(PairCamera(), temporaryDefaults()), second = try scratch()
        model.useSecondFolder(second)
        #expect(model.secondCopies.folder == second && model.errorText == nil)
        try await shoot(model, 3)
        try await eventually("copied") { model.secondCopies.done == 6 && model.secondCopies.waiting.isEmpty }
        // The same folders of the day, the same names, the same content, nothing left over.
        #expect(names(in: second) == names(in: model.session.folder) && names(in: second).count == 6)
        let one = names(in: second)[0]
        #expect(try Data(contentsOf: second.appending(path: one)) == Data(contentsOf: model.session.folder.appending(path: one)))
        await model.shutdown()
    }

    /// The drive is unplugged in the middle of a shoot. The photos wait, also over a restart, and none is forgotten.
    @Test func copiesWaitForTheDrive() async throws {
        let defaults = try temporaryDefaults(), model = try await connected(PairCamera(types: ["CR3"]), defaults), second = try scratch()
        model.useSecondFolder(second)
        try await shoot(model)
        try await eventually("first") { model.secondCopies.done == 1 }
        let away = second.deletingLastPathComponent().appending(path: "away-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: second, to: away)
        try await shoot(model, 2)
        try await eventually("noticed") { !model.secondCopies.isWorking && model.secondCopies.problem != nil }
        #expect(model.secondCopies.waiting.count == 2 && model.secondCopies.problem?.contains("not there") == true && !FileManager.default.fileExists(atPath: second.filePath))
        // Shooting goes on as if nothing had happened.
        #expect(model.errorText == nil && model.session.visibleShots.count == 3)
        await model.shutdown()
        try FileManager.default.moveItem(at: away, to: second)
        let later = try AppModel(defaults: defaults)
        #expect(later.secondCopies.waiting.count == 2)
        later.secondCopies.begin()
        try await eventually("caught up") { later.secondCopies.waiting.isEmpty && !later.secondCopies.isWorking }
        #expect(names(in: second).count == 3 && later.secondCopies.problem == nil)
        await later.shutdown()
    }

    /// Photos on one drive, copies on another, and the first one is not there yet when the app starts.
    @Test func copiesWaitForTheDiskWithThePhotosToo() async throws {
        let base = try scratch(), photos = base.appending(path: "A/Photos", directoryHint: .isDirectory), day = photos.appending(path: "2026-12-30", directoryHint: .isDirectory), second = base.appending(path: "B", directoryHint: .isDirectory)
        for folder in [day, second] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let files = (1...3).map { day.appending(path: "IMG_\($0).CR3") }, defaults = try temporaryDefaults()
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        defaults.set(second.filePath, forKey: "secondFolder")
        defaults.set(files.map(\.filePath), forKey: "secondCopiesWaiting")
        try FileManager.default.moveItem(at: base.appending(path: "A"), to: base.appending(path: "away"))
        let copies = SecondCopies(defaults: defaults, freeSpace: { _ in nil }) { photos }
        copies.retry()
        await copies.finish()
        #expect(copies.waiting.count == 3 && copies.problem?.contains("disk with the photos") == true)
        try FileManager.default.moveItem(at: base.appending(path: "away"), to: base.appending(path: "A"))
        // Somebody has deleted one of them. That one does not wait forever.
        try FileManager.default.removeItem(at: files[1])
        copies.retry()
        await copies.finish()
        #expect(copies.waiting.isEmpty && copies.problem == nil && names(in: second).map { ($0 as NSString).lastPathComponent } == ["IMG_1.CR3", "IMG_3.CR3"])
        // A whole day was deleted, but the disk is there.
        copies.add(files[0])
        try FileManager.default.removeItem(at: day)
        copies.retry()
        await copies.finish()
        copies.retry()
        await copies.finish()
        #expect(copies.waiting.isEmpty && copies.problem == nil)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try Data("again".utf8).write(to: files[0])
        #expect(!SecondCopies.isDiskThere(URL(filePath: "/Volumes/Not There/2026/IMG_1.CR3"), root: photos) && SecondCopies.isDiskThere(URL(filePath: "/Users/somebody/IMG_1.CR3"), root: photos))
        // The folder for the photos is moved to the second one. A photo is no copy of itself.
        copies.add(second.appending(path: names(in: second)[0]))
        try copies.use(base)
        copies.add(files[0])
        await copies.finish()
        let own = SecondCopies(defaults: try temporaryDefaults(), freeSpace: { _ in nil }) { URL(filePath: "/tmp/r5c-elsewhere") }
        try own.use(photos)
        own.add(files[0])
        await own.finish()
        #expect(own.done == 0 && own.waiting.count == 1 && own.problem != nil)
    }

    @Test func secondCopiesHaveTheirLimits() async throws {
        let space = OSAllocatedUnfairLock(initialState: Int64(100_000_000_000)), model = try await connected(PairCamera(types: ["CR3"]), temporaryDefaults(), freeSpace: { _ in space.withLock { $0 } }), second = try scratch()
        // Not inside the folder with the photos, and not where nothing can be written.
        try FileManager.default.createDirectory(at: model.session.folder.appending(path: "Backup"), withIntermediateDirectories: true)
        for folder in [model.session.folder, model.session.folder.appending(path: "Backup")] { #expect(throws: SecondCopies.Refusal.self) { try model.secondCopies.use(folder) } }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: second.filePath)
        #expect(throws: SecondCopies.Refusal.self) { try model.secondCopies.use(second) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: second.filePath)
        #expect(model.secondCopies.folder == nil)
        model.useSecondFolder(second)
        #expect(model.secondCopies.isOnTheSameDisk)
        // The second drive is full before the first one is.
        try await shoot(model)
        try await eventually("copied") { model.secondCopies.done == 1 }
        space.withLock { $0 = 500_000_000 }
        model.secondCopies.add(try #require(model.session.items.first?.url))
        try await eventually("full") { model.secondCopies.problem?.contains("space") == true && !model.secondCopies.isWorking }
        space.withLock { $0 = 100_000_000_000 }
        model.secondCopies.retry()
        try await eventually("done") { model.secondCopies.waiting.isEmpty && model.secondCopies.problem == nil }
        // The same file twice is one copy. A different one with the same name is never overwritten.
        #expect(names(in: second).count == 1)
        let source = try #require(model.session.items.first?.url), copy = second.appending(path: names(in: second)[0])
        try Data("edited".utf8).write(to: copy)
        try SecondCopies.copy(source, to: second, root: model.session.folder)
        #expect(names(in: second).count == 2)
        #expect(try String(contentsOf: copy, encoding: .utf8) == "edited")
        model.useSecondFolder(nil)
        #expect(model.secondCopies.folder == nil && names(in: second).count == 2)
        await model.shutdown()
    }

    // MARK: - Updates

    private static let digest = String(repeating: "ab", count: 32)

    private static func answer(_ tag: String = "v0.9.1", digest: String? = "sha256:" + digest, name: String = "R5C-Remote.dmg", size: Int = 7_000_000) -> Data {
        let mark = digest.map { "\"\($0)\"" } ?? "null"
        return Data(#"{"tag_name":"\#(tag)","draft":false,"prerelease":false,"assets":[{"name":"other.zip","digest":null,"size":1,"browser_download_url":"https://example.com/x"},{"name":"\#(name)","digest":\#(mark),"size":\#(size),"browser_download_url":"https://example.com/evil.dmg"}]}"#.utf8)
    }

    @Test func updatesComeOnlyFromTheRelease() throws {
        let image = try UpdateCheck.image(from: Self.answer())
        #expect(image.version.description == "0.9.1" && image.digest == Self.digest && image.address.absoluteString == "https://github.com/murlischubert/r5c-remote/releases/download/v0.9.1/R5C-Remote.dmg")
        // Without a checksum nothing is loaded, and neither is anything that is not a disk image of this app.
        for digest in [nil, "", "md5:abc", "sha256:xyz", "sha256:" + String(repeating: "g", count: 64)] { #expect(throws: UpdateCheck.Failure.unverified) { try UpdateCheck.image(from: Self.answer(digest: digest)) } }
        for data in [Self.answer(name: "Other.dmg"), Self.answer(size: 900_000_000), Self.answer("v0.9.1/../../../x"), Data()] { #expect(throws: UpdateCheck.Failure.unreadable) { try UpdateCheck.image(from: data) } }
        for (address, isFine) in [("https://github.com/a", true), ("https://release-assets.githubusercontent.com/x?y", true), ("http://github.com/a", false), ("https://github.com.example.com/a", false), ("https://evilgithubusercontent.com/", false), ("file:///etc/passwd", false)] {
            #expect(UpdateCheck.isTrusted(URL(string: address)) == isFine, "\(address)")
        }
        #expect(!UpdateCheck.isTrusted(nil))
    }

    @Test func aLoadedUpdateIsCheckedAndMarked() throws {
        let folder = try scratch(), loaded = folder.appending(path: "loaded"), target = folder.appending(path: "Downloads", directoryHint: .isDirectory)
        try Data("disk image".utf8).write(to: loaded)
        let digest = SHA256.hash(data: Data("disk image".utf8)).map { String(format: "%02x", $0) }.joined(), version = try #require(AppVersion("0.9.1"))
        let image = UpdateCheck.Image(version: version, address: try #require(URL(string: "https://github.com/x")), digest: digest)
        #expect(UpdateCheck.isGenuine(loaded, image) && !UpdateCheck.isGenuine(loaded, .init(version: version, address: image.address, digest: Self.digest)) && !UpdateCheck.isGenuine(folder.appending(path: "none"), image))
        let first = try UpdateCheck.place(loaded, for: image, folders: [target])
        #expect(first.lastPathComponent == "R5C-Remote-0.9.1.dmg")
        // macOS has to check it like any other download.
        #expect(try first.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties?[kLSQuarantineAgentNameKey as String] as? String == "R5C Remote")
        // Loaded twice, it is there once. Something else with this name stays as it is.
        #expect(try UpdateCheck.place(loaded, for: image, folders: [target]) == first && names(in: target).count == 1)
        try Data("something else".utf8).write(to: first)
        #expect(try UpdateCheck.place(loaded, for: image, folders: [target]).lastPathComponent == "R5C-Remote-0.9.1-2.dmg")
        #expect(try String(contentsOf: first, encoding: .utf8) == "something else")
        // Downloads may be forbidden.
        #expect(try UpdateCheck.place(loaded, for: image, folders: [URL(filePath: "/System/nothing"), target.appending(path: "Other")]).path().contains("Other"))
        #expect(throws: UpdateCheck.Failure.full) { try UpdateCheck.place(loaded, for: image, folders: [URL(filePath: "/System/nothing")]) }
    }

    @Test func oneClickLoadsTheUpdate() async throws {
        let model = try AppModel(defaults: temporaryDefaults()), opened = OSAllocatedUnfairLock(initialState: [URL]()), asked = OSAllocatedUnfairLock(initialState: 0)
        let update = AvailableUpdate(version: try #require(AppVersion("0.9.1")), running: try #require(AppVersion("0.9.0"))), file = URL(filePath: "/tmp/R5C-Remote-0.9.1.dmg")
        model.openExternally = { url in opened.withLock { $0.append(url) } }
        model.loadUpdate = { version, progress in
            asked.withLock { $0 += 1 }
            progress(0.5)
            try await Task.sleep(for: .milliseconds(80))
            return ReadyUpdate(version: version, file: file)
        }
        model.download(update)
        model.download(update)
        try await eventually("half") { model.updateProgress == 0.5 }
        try await eventually("ready") { model.updateProgress == nil }
        #expect(model.readyUpdate?.version == update.version && opened.withLock { $0 } == [file] && asked.withLock { $0 } == 1)
        model.readyUpdate = nil
        model.loadUpdate = { _, _ in throw UpdateCheck.Failure.damaged }
        model.download(update)
        try await eventually("explained") { model.notice != nil }
        #expect(model.notice?.text.contains("deleted") == true && model.readyUpdate == nil && model.updateProgress == nil && opened.withLock { $0.count } == 1)
        // Over another question, the window stays as it is.
        model.loadUpdate = { version, _ in ReadyUpdate(version: version, file: file) }
        model.download(update)
        try await eventually("opened") { opened.withLock { $0.count } == 2 }
        #expect(model.readyUpdate == nil && model.notice != nil && model.status.contains("0.9.1"))
    }

    // MARK: - Shortcuts

    @Test func shortcutsDoWhatTheButtonsDo() async throws {
        let camera = SimulatedCamera(mode: .photo, captureDuration: .milliseconds(10)), video = SimulatedCamera(mode: .video), model = try AppModel(defaults: temporaryDefaults(), makeBackend: { $0 == .none ? nil : $0 == .simulatedVideo ? video : camera })
        model.begin(.studio)
        func refuses(_ action: ShortcutAction) async -> Bool { do { _ = try await model.perform(action); return false } catch { return error is ShortcutProblem } }
        for action in [ShortcutAction.photo, .main, .stop, .clip(starts: true), .macRecording(starts: true), .still, .preset("x")] { #expect(await refuses(action), "\(action)") }
        #expect(try await model.perform(.macRecording(starts: false)).contains("not recording"))
        model.select(connection: .simulatedPhoto)
        try await eventually("connected") { model.info != nil && model.isLive }
        #expect(try await model.perform(.photo).contains("SIM_0001") && model.session.items.count == 1)
        #expect(try await model.perform(.main).contains("SIM_0002"))
        model.presets = [CameraPreset(name: "Room", values: ["iso": "800"], isPhoto: true)]
        _ = try await model.perform(.preset(" room "))
        #expect(model.setting(.iso)?.value == "800")
        #expect(await refuses(.preset("Studio")))
        #expect(await refuses(.clip(starts: true)))
        // A photo that fails is a failure for the shortcut too, and an old one is none.
        await camera.disconnect()
        #expect(await refuses(.photo))
        model.errorText = nil
        _ = try await camera.connect()
        #expect(try await model.perform(.photo).contains("SIM_"))
        // A time-lapse, begun and ended.
        model.begin(.timeLapse)
        (model.plan.seriesFrames, model.plan.intervalSeconds, model.plan.delaySeconds, model.plan.intervalMovie) = (50, 0.05, 0, false)
        #expect(try await model.perform(.main).contains("started"))
        #expect(await refuses(.photo))
        _ = try await model.perform(.stop)
        try await eventually("ended") { !model.isSequenceRunning }
        model.begin(.scene)
        model.select(connection: .simulatedVideo)
        try await eventually("video") { model.info?.mode == .video && model.isLive }
        #expect(try await model.perform(.clip(starts: true)).contains("running") && model.isRecording)
        #expect(try await model.perform(.clip(starts: true)).contains("already"))
        #expect(try await model.perform(.main).contains("stopped") && !model.isRecording)
        #expect(await refuses(.photo))
        await model.shutdown()
    }
}
