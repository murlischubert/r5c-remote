import CGPhoto2
import CameraCore
import Foundation
import Testing
@testable import GPhotoBridge
@testable import USBLink

/// The camera driver that ships with the app, against a USB port that answers like a Canon EOS: scripts/test-driver.sh
/// The answers are assumptions about a real camera. What the driver and the app make of them is not.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["R5C_DRIVER"] != nil))
struct DriverTests {
    private let bench = ProcessInfo.processInfo.environment["R5C_DRIVER"] ?? ""

    /// `scenario` are the words Tests/DriverBench/fakeusb.c knows.
    private func session(_ scenario: String, model: String = "Canon EOS R5 C", exposure: Double = 0.05, size: Int = 1000, stop: Int = 4_000_000_000) -> GPhotoSession {
        // The settings of libgphoto2 of whoever runs the test stay as they are.
        for (name, value) in ["CAMLIBS": bench + "/camlibs", "IOLIBS": bench + "/iolibs", "HOME": bench + "/home", "XDG_CONFIG_HOME": bench + "/home", "FAKE": scenario, "FAKE_LOG": bench + "/log.txt", "FAKE_EXPOSURE": "\(exposure)", "FAKE_OFF": "1", "FAKE_BUSY_UNTIL": "0", "FAKE_LATE": "0.2", "FAKE_SIZE": "\(size)", "FAKE_STOP": "\(stop)"] {
            setenv(name, value, 1)
        }
        try? FileManager.default.removeItem(atPath: bench + "/log.txt")
        try? FileManager.default.removeItem(at: waitingRoom)
        let session = GPhotoSession(waitingRoom: waitingRoom), reply = session.handle(.open(HelperCamera(model: model, port: "usb:001,001"))).reply
        #expect(reply == .done, "\(scenario): \(reply)")
        return session
    }

    private var waitingRoom: URL { URL(filePath: bench + "/waiting", directoryHint: .isDirectory) }

    /// How often the shutter of the camera has opened.
    private var photos: Int { ((try? String(contentsOfFile: bench + "/log.txt", encoding: .utf8)) ?? "").split(separator: "\n").count { $0.contains("PHOTO") } }

    private func names(_ reply: HelperReply) -> [String] { if case .files(let files, _) = reply { files.map(\.name) } else { [] } }

    private func timed(_ session: GPhotoSession, _ request: HelperRequest) -> (reply: HelperReply, seconds: Double) {
        let start = ContinuousClock.now, reply = session.handle(request).reply
        return (reply, (ContinuousClock.now - start) / .seconds(1))
    }

    @Test func everyWayMakesOnePhoto() {
        let session = session("plain")
        for (index, focus) in [HelperFocus.usual, .keep, .lock, .usual].enumerated() {
            #expect(names(session.handle(.capture(focus)).reply).count == 1 && photos == index + 1, "\(focus)")
        }
        session.close()
    }

    /// The driver sends a sign of life every ten seconds, also while it waits for the photo. The answer “busy” is no reason to release again.
    @Test func aSignOfLifeDuringTheExposure() {
        let session = session("keepbusy", exposure: 2)
        // Until the next sign of life is due, half a second after the release.
        usleep(9_300_000)
        var found = names(session.handle(.capture(.usual)).reply)
        sleep(3)
        found += names(session.handle(.newFiles(limit: 1)).reply)
        #expect(photos == 1 && found == ["IMG_0001.CR3"], "\(found)")
        // The next one works as if nothing had happened.
        #expect(names(session.handle(.capture(.usual)).reply) == ["IMG_0002.CR3"] && photos == 2)
        session.close()
    }

    // MARK: - Other brands

    /// The scenario, the name in the driver, and what the photos are called.
    static let brands: [(scenario: String, model: String, first: String, second: String)] = [
        ("nikon", "Nikon Z6", "DSC_0001.NEF", "DSC_0001.JPG"), ("sony", "Sony Alpha-A7 IV (PC Control)", "DSC00001.ARW", "DSC00001.JPG"), ("fuji", "Fuji Fujifilm X-T3", "DSCF0001.RAF", "DSCF0001.JPG"),
    ]
    private var journal: String { (try? String(contentsOfFile: bench + "/log.txt", encoding: .utf8)) ?? "" }

    private func captured(_ session: GPhotoSession, _ focus: HelperFocus = .usual) -> [CapturedFile] { if case .files(let files, _) = session.handle(.capture(focus)).reply { files } else { [] } }

    /// From the release to the finished file, and not a single command to delete anything.
    @Test(arguments: brands.indices) func otherBrandsTakeAndCopyAPhoto(_ index: Int) throws {
        let brand = Self.brands[index], session = session(brand.scenario, model: brand.model, size: 3_000_000), files = captured(session)
        #expect(files.map(\.name) == [brand.first] && photos == 1)
        let file = try #require(files.first), target = URL(filePath: bench + "/brand.part")
        try? FileManager.default.removeItem(at: target)
        // What the camera does not keep is on this Mac before anybody asks for it.
        #expect((file.localPath != nil) == (brand.scenario != "nikon"))
        if let path = file.localPath { try WaitingRoom.deliver(path, to: target) } else { #expect(session.handle(.download(file, path: target.path)).reply == .done) }
        let data = try Data(contentsOf: target)
        #expect(data.count == 3_000_000 && data.first == 1 && WaitingRoom.files(in: waitingRoom).isEmpty)
        #expect(!journal.contains("DELETE"))
        session.close()
    }

    @Test(arguments: brands.indices) func bothFilesOfAPhotoStayTogether(_ index: Int) {
        let brand = Self.brands[index], session = session(brand.scenario + " pair", model: brand.model)
        for number in 1...3 {
            let files = captured(session)
            #expect(files.count == 2 && Set(files.map(\.stem)).count == 1 && photos == number, "\(files.map(\.name))")
        }
        session.close()
    }

    /// A picture, the next one, a photo in the middle of it, and the picture again.
    @Test(arguments: brands.indices) func otherBrandsShowTheLiveView(_ index: Int) {
        let brand = Self.brands[index], session = session(brand.scenario, model: brand.model)
        func number() -> UInt8? {
            let (reply, data) = session.handle(.preview)
            return reply == .picture(focus: nil) && data.starts(with: [0xff, 0xd8]) && data.suffix(2) == Data([0xff, 0xd9]) ? data[data.startIndex + 2] : nil
        }
        let first = number(), second = number()
        #expect(first != nil && second == first.map { $0 + 1 })
        #expect(captured(session).map(\.name) == [brand.first] && photos == 1)
        let third = number()
        #expect(third != nil && third != second && !journal.contains("DELETE"))
        session.close()
    }

    /// The driver only remembers the last two photos of a Sony. A fast series is copied later, so none may depend on that.
    @Test(arguments: [1, 2]) func aFastSeriesLosesNothing(_ index: Int) throws {
        let brand = Self.brands[index], session = session(brand.scenario, model: brand.model, size: 200_000)
        let files = (0..<8).flatMap { _ in captured(session) }
        #expect(files.count == 8 && photos == 8)
        #expect(try files.map { try Data(contentsOf: URL(filePath: try #require($0.localPath))).first } == (1...8).map { UInt8($0) })
        session.close()
        #expect(WaitingRoom.files(in: waitingRoom).count == 8)
    }

    /// Without a name from the camera, the time makes one, and RAW and JPEG still belong together.
    @Test func photosWithoutANameGetOne() {
        let session = session("sony nameless pair", model: Self.brands[1].model), files = captured(session) + captured(session)
        #expect(files.count == 4 && files.allSatisfy { $0.name.hasPrefix("Sony_20") } && Set(files.map(\.stem)).count == 2, "\(files.map(\.name))")
        session.close()
    }

    /// One release, and a reason that helps.
    @Test(arguments: brands.indices) func otherBrandsWithoutFocusReleaseOnce(_ index: Int) {
        let brand = Self.brands[index], session = session(brand.scenario + " blur", model: brand.model)
        guard case .failure(let reason) = session.handle(.capture(.usual)).reply else { return #expect(Bool(false), "no error") }
        #expect(reason.contains("did not release a second time") && photos == 0, "\(reason)")
        session.close()
    }

    /// The driver says “On” as long as nobody has chosen, but releases without autofocus.
    @Test func aNikonFocusesUnlessTheFocusIsKept() {
        let session = session("nikon", model: Self.brands[0].model)
        _ = captured(session)
        #expect(journal.contains("to card, focuses") && !journal.contains("keeps focus"))
        _ = captured(session, .keep)
        #expect(journal.contains("to card, keeps focus") && photos == 2)
        _ = captured(session)
        #expect(journal.components(separatedBy: "to card, focuses").count == 3)
        session.close()
    }

    /// The waiting folder cannot be written. The photo is still named, and the app can fetch it to another place.
    @Test(arguments: [1, 2]) func aPhotoThatCannotWaitIsStillNamed(_ index: Int) throws {
        let brand = Self.brands[index], session = session(brand.scenario, model: brand.model, size: 50_000), target = URL(filePath: bench + "/rescued.part")
        try Data().write(to: URL(filePath: bench + "/waiting"))
        defer { try? FileManager.default.removeItem(at: waitingRoom) }
        let file = try #require(captured(session).first)
        #expect(file.isHandedOver && file.localPath == nil && photos == 1)
        try? FileManager.default.removeItem(at: target)
        #expect(session.handle(.download(file, path: target.path)).reply == .done)
        #expect(try Data(contentsOf: target).count == 50_000)
        session.close()
    }

    /// The Nikon saves to its card, and the Sony to its card as well as to the computer.
    @Test func otherBrandsKeepPhotosOnTheirCard() {
        var session = session("nikon", model: Self.brands[0].model)
        _ = captured(session)
        #expect(journal.contains("to card"))
        session.close()
        session = self.session("sony", model: Self.brands[1].model)
        #expect(journal.contains("set d222 to 11"))
        session.close()
    }

    /// The names and values of the app, from what the real driver makes of each camera.
    @Test(arguments: brands.indices) func theSettingsOfOtherBrandsAreUnderstood(_ index: Int) throws {
        let brand = Self.brands[index], session = session(brand.scenario, model: brand.model)
        guard case .settings(let raw, let features) = session.handle(.settings).reply else { return #expect(Bool(false), "no settings") }
        #expect(features == [.preview])
        var dialect = BrandDialect(brand: try #require(CameraBrand(model: brand.model)))
        let settings = dialect.settings(raw)
        func value(_ key: String) -> HelperSetting? { settings.first { $0.name == key } }
        #expect(value("autoexposuremode")?.value == "Manual" && value("autoexposuremode")?.isReadOnly == true)
        #expect(value("shutterspeed")?.value == "1/125" && value("iso")?.value == "400", "\(settings.map { "\($0.name)=\($0.value)" })")
        #expect(Double(value("aperture")?.value ?? "").map { [4, 5.6].contains($0) } == true)
        let speeds = try #require(value("shutterspeed")?.choices)
        #expect(speeds.count >= 4 && speeds.allSatisfy { ShutterSpeed.seconds($0) != nil } && speeds == speeds.sorted { ShutterSpeed.seconds($0)! > ShutterSpeed.seconds($1)! }, "\(speeds)")
        // Every value goes there and back.
        for (key, new) in [("iso", "800"), ("aperture", "8")] + speeds.map({ ("shutterspeed", $0) }) {
            let native = dialect.native(key, new)
            guard case .setting(let item) = session.handle(.set(name: native.name, value: native.value)).reply else { Issue.record("\(key) \(new) was refused"); continue }
            #expect(dialect.setting(item).value == new, "\(key): \(new) became \(dialect.setting(item).value)")
        }
        session.close()
    }

    // MARK: - Copying

    /// Takes a photo and copies it. How large the copy is, `nil` if there is none.
    private func copy(_ session: GPhotoSession) throws -> (reply: HelperReply, size: Int?) {
        guard case .files(let files, _) = session.handle(.capture(.usual)).reply, let file = files.first else { throw CameraError.busy }
        let path = bench + "/copy.part"
        try? FileManager.default.removeItem(atPath: path)
        let reply = session.handle(.download(file, path: path)).reply
        return (reply, try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int)
    }

    @Test(arguments: [1000, 1_048_576, 5_000_000]) func aPhotoArrivesWhole(size: Int) throws {
        let session = session("plain", size: size), copy = try copy(session)
        #expect(copy.reply == .done && copy.size == size)
        session.close()
    }

    /// The driver says that all is well when the camera sends nothing more in the middle of a file.
    @Test func halfAPhotoFromTheCameraIsNone() throws {
        let session = session("plain", size: 5_000_000, stop: 2_097_152), copy = try copy(session)
        guard case .failure(let reason) = copy.reply else { return #expect(Bool(false), "\(copy)") }
        #expect(copy.size == nil && reason.contains("Only a part"))
        // The connection goes on.
        #expect(names(session.handle(.capture(.usual)).reply).count == 1)
        session.close()
    }

    /// The disk takes no more after 3 MB: full, over quota, or a network drive that is gone for a moment. The driver says that all is well here too.
    @Test func halfAPhotoOnTheDiskIsNone() throws {
        let session = session("plain", size: 5_000_000)
        signal(SIGXFSZ, SIG_IGN)
        var old = rlimit()
        getrlimit(RLIMIT_FSIZE, &old)
        var limit = rlimit(rlim_cur: 3_000_000, rlim_max: old.rlim_max)
        setrlimit(RLIMIT_FSIZE, &limit)
        defer { setrlimit(RLIMIT_FSIZE, &old) }
        let copy = try copy(session)
        guard case .failure(let reason) = copy.reply else { return #expect(Bool(false), "\(copy)") }
        #expect(copy.size == nil && reason.contains("Only a part"))
        session.close()
    }

    @Test func lettingGoIsRefusedOnce() {
        let session = session("offbusy")
        #expect(names(session.handle(.capture(.usual)).reply) == ["IMG_0001.CR3"] && photos == 1 && session.releaseDeadline == nil)
        #expect(names(session.handle(.capture(.keep)).reply) == ["IMG_0002.CR3"] && photos == 2)
        session.close()
    }

    @Test func lettingGoIsRefusedForLong() {
        let session = session("offbusy")
        setenv("FAKE_OFF", "190", 1)
        #expect(names(session.handle(.capture(.lock)).reply) == ["IMG_0001.CR3"] && photos == 1)
        while let deadline = session.releaseDeadline { if deadline <= .now { session.releaseOverdue() } else { usleep(20_000) } }
        #expect(names(session.handle(.capture(.lock)).reply) == ["IMG_0002.CR3"] && photos == 2)
        session.close()
    }

    /// Bodies from before the EOS 60D have another command, which answers with a number.
    @Test func oldBodiesSayWhatIsWrong() {
        let session = session("old nofocus", model: "Canon EOS 1000D"), first = timed(session, .capture(.usual))
        guard case .failure(let text) = first.reply else { Issue.record("\(first.reply)"); return }
        #expect(text.contains("could not focus") && first.seconds < 5 && photos == 0, "\(text) \(first.seconds)")
        setenv("FAKE", "old", 1)
        #expect(names(session.handle(.capture(.usual)).reply) == ["IMG_0001.CR3"] && photos == 1)
        session.close()
        // Busy for a moment before anything is pressed: the app waits and then takes its photo.
        let second = self.session("old", model: "Canon EOS 1000D")
        setenv("FAKE_BUSY_UNTIL", "\(Date().timeIntervalSince1970 + 1)", 1)
        #expect(names(second.handle(.capture(.usual)).reply).count == 1 && photos == 1)
        #expect(names(second.handle(.capture(.usual)).reply).count == 1 && photos == 2)
        second.close()
    }

    @Test func noFocusIsExplained() {
        let session = session("blur"), first = timed(session, .capture(.usual))
        guard case .failure(let text) = first.reply else { Issue.record("\(first.reply)"); return }
        #expect(text.contains("could not focus") && photos == 0)
        #expect(names(session.handle(.capture(.lock)).reply).count == 1 && photos == 1)
        session.close()
        // This body reports on its focus although it was told not to focus. Then the button does it.
        let second = self.session("alwaysreports")
        for (index, focus) in [HelperFocus.keep, .lock, .lock].enumerated() { #expect(names(second.handle(.capture(focus)).reply).count == 1 && photos == index + 1, "\(focus)") }
        second.close()
    }

    /// The JPEG of the photo before comes while the shutter is open again.
    @Test func lateFilesBelongToTheirPhoto() {
        let session = session("pair")
        setenv("FAKE_LATE", "2.9", 1)
        var all: [String] = []
        for _ in 1...3 {
            all += names(session.handle(.capture(.usual)).reply)
            setenv("FAKE_EXPOSURE", "1", 1)
        }
        sleep(4)
        all += names(session.handle(.newFiles(limit: 1)).reply)
        #expect(photos == 3 && all.count == 6 && Set(all).count == 6, "\(all)")
        session.close()
    }

    /// A photo right after a burst, while the camera is still writing and announcing.
    @Test func nothingIsLostWhileABurstIsWritten() {
        for _ in 0..<3 {
            setenv("FAKE_FILES", "80", 1)
            let session = session("writing")
            _ = session.handle(.newFiles(limit: 0))
            setenv("FAKE_BUSY_UNTIL", "\(Date().timeIntervalSince1970 + 4.2)", 1)
            var all = Set(names(session.handle(.capture(.usual)).reply))
            for _ in 0..<4 { all.formUnion(names(session.handle(.newFiles(limit: 0.5)).reply)) }
            #expect(all.count { $0.hasPrefix("BST") } == 80 && all.count == 81 && photos == 1, "\(all.count)")
            session.close()
        }
    }

    /// The driver waits for 90 seconds. Afterwards, the camera has to be usable, also one that refuses to let go of what is not pressed.
    @Test func aPhotoThatIsNeverAnnounced() {
        let session = session("strict unannounced"), first = timed(session, .capture(.usual))
        guard case .failure(let text) = first.reply else { Issue.record("\(first.reply)"); return }
        #expect(text.contains("did not announce") && photos == 1 && first.seconds < 200, "\(text) \(first.seconds)")
        setenv("FAKE", "strict", 1)
        #expect(names(session.handle(.capture(.usual)).reply).count == 1 && photos == 2)
        session.close()
    }
}
