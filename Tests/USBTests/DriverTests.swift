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
        let session = GPhotoSession(), reply = session.handle(.open(HelperCamera(model: model, port: "usb:001,001"))).reply
        #expect(reply == .done, "\(scenario): \(reply)")
        return session
    }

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
