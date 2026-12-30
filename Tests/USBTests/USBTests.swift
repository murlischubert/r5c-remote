import CameraCore
import CGPhoto2
import CoreGraphics
import Foundation
import ImageIO
import os
import Testing
@testable import GPhotoBridge
@testable import USBLink

// MARK: - Widgets

private func widget(_ type: CameraWidgetType, _ name: String, in parent: OpaquePointer? = nil) -> OpaquePointer {
    var new: OpaquePointer?
    gp_widget_new(type, name.capitalized, &new)
    gp_widget_set_name(new, name)
    if let parent { gp_widget_append(parent, new) }
    return new!
}

@Test func readsAllWidgetTypes() throws {
    let root = widget(GP_WIDGET_WINDOW, "main")
    defer { gp_widget_free(root) }
    let image = widget(GP_WIDGET_SECTION, "imgsettings", in: root)
    let iso = widget(GP_WIDGET_RADIO, "iso", in: image)
    for choice in ["Auto", "100", "200"] { gp_widget_add_choice(iso, choice) }
    try Widgets.write("200", to: iso)
    let settings = widget(GP_WIDGET_SECTION, "settings", in: root)
    try Widgets.write("Test Artist", to: widget(GP_WIDGET_TEXT, "artist", in: settings))
    try Widgets.write("On", to: widget(GP_WIDGET_TOGGLE, "silent", in: settings))
    let range = widget(GP_WIDGET_RANGE, "shift", in: settings)
    gp_widget_set_range(range, -2, 2, 1)
    try Widgets.write("-1", to: range)
    let battery = widget(GP_WIDGET_TEXT, "batterylevel", in: widget(GP_WIDGET_SECTION, "status", in: root))
    gp_widget_set_readonly(battery, 1)
    _ = widget(GP_WIDGET_RADIO, "manualfocusdrive", in: widget(GP_WIDGET_SECTION, "actions", in: root))

    let all = try Widgets.settings(in: root)
    #expect(all.map(\.name) == ["iso", "artist", "silent", "shift", "batterylevel"])
    #expect(all[0] == HelperSetting(name: "iso", label: "Iso", value: "200", choices: ["Auto", "100", "200"], isReadOnly: false))
    #expect(all[1].value == "Test Artist" && all[1].choices.isEmpty)
    #expect(all[2].value == "On")
    #expect(all[3].value == "-1" && all[3].choices == ["-2", "-1", "0", "1", "2"])
    #expect(all[4].isReadOnly)
    #expect(Widgets.contains("manualfocusdrive", in: root))
    #expect(!Widgets.contains("zoom", in: root))
}

@Test func requestsWithoutCameraFailCleanly() {
    let session = GPhotoSession()
    for request in [HelperRequest.settings, .capture(.usual), .capture(.keep), .capture(.lock), .press(.burst, limit: 1), .press(.bulb, limit: 1), .newFiles(limit: 0), .download(CapturedFile(folder: "/", name: "a"), path: "/nonexistent/a"), .preview, .focus("Near 1"), .set(name: "iso", value: "100")] {
        guard case .failure = session.handle(request).reply else { Issue.record("\(request) should fail"); continue }
    }
    session.close()
}

@Test func interruptedConnectionsAreRecognised() {
    #expect(GPhotoSession.reply(for: GP_ERROR_IO_USB_FIND) == .lost)
    #expect(GPhotoSession.reply(for: GP_ERROR_IO_READ) == .lost)
    #expect(GPhotoSession.reply(for: GP_ERROR_IO_USB_CLAIM) == .inUse)
    #expect(GPhotoSession.reply(for: GP_ERROR_CAMERA_BUSY) == .busy)
}

// MARK: - Helper process

/// The helper is built next to the test bundle.
private func helperURL() -> URL { Bundle(for: FakeHelper.self).bundleURL.deletingLastPathComponent().appending(path: "r5c-usb-helper") }

/// Talks to the real helper. Detection only looks at USB identifiers, so this is safe with a camera attached.
@Test func realHelperAnswers() async throws {
    let helper = try HelperProcess(executable: helperURL())
    guard case .cameras = try await helper.send(.detect, timeout: .seconds(20)).reply else { Issue.record("expected a camera list"); return }
    guard case .failure = try await helper.send(.settings, timeout: .seconds(5)).reply else { Issue.record("expected a failure"); return }
    await helper.finish()
}

@Test func unresponsiveHelperIsStopped() async throws {
    let helper = try HelperProcess(executable: URL(filePath: "/bin/sleep"), arguments: ["60"])
    let clock = ContinuousClock(), start = clock.now
    await #expect(throws: CameraError.connectionLost("The camera stopped responding.")) { try await helper.send(.detect, timeout: .milliseconds(200)) }
    #expect(clock.now - start < .seconds(5))
    await #expect(throws: CameraError.self) { try await helper.send(.detect, timeout: .seconds(1)) }
}

/// A long movie takes longer than any limit. Only a file that no longer grows means that the camera is gone.
@Test func aGrowingFileIsNoTimeout() async throws {
    let path = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests-\(UUID().uuidString)").path(percentEncoded: false)
    defer { try? FileManager.default.removeItem(atPath: path) }
    // Writes for about 1.5 seconds, and then nothing more, without ever answering.
    let helper = try HelperProcess(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do echo 0123456789 >> '\(path)'; sleep 0.1; done; exec sleep 60"])
    let start = ContinuousClock.now
    await #expect(throws: CameraError.connectionLost("The camera stopped responding.")) { try await helper.send(.download(CapturedFile(folder: "/", name: "MVI_0001.MP4"), path: path), timeout: .milliseconds(500)) }
    #expect(ContinuousClock.now - start > .milliseconds(1500))
    await helper.finish()
}

@Test func helperThatQuitsIsReported() async throws {
    let helper = try HelperProcess(executable: URL(filePath: "/usr/bin/true"))
    await #expect(throws: CameraError.connectionLost("The USB helper quit unexpectedly.")) { try await helper.send(.detect, timeout: .seconds(5)) }
}

// MARK: - Camera

/// Plays the helper's part and records what was asked.
private final class FakeHelper: HelperTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [HelperRequest] = []
    private let answer: @Sendable (HelperRequest) -> (HelperReply, Data)
    init(_ answer: @escaping @Sendable (HelperRequest) -> (HelperReply, Data)) { self.answer = answer }
    var requests: [HelperRequest] { lock.withLock { log } }
    func send(_ request: HelperRequest, timeout: Duration) async throws -> (reply: HelperReply, payload: Data) {
        lock.withLock { log.append(request) }
        return answer(request)
    }
    func finish() async { lock.withLock { finished = true } }
    private var finished = false
    var isFinished: Bool { lock.withLock { finished } }
}

private let r5c = HelperCamera(model: "Canon EOS R5 C", port: "usb:001,007")

private func cameraHelper(jpeg: Data = Data()) -> FakeHelper {
    FakeHelper { request in
        switch request {
        case .detect: (.cameras([HelperCamera(model: "Mass Storage Camera", port: "disk:/"), r5c]), Data())
        case .settings:
            (.settings([
                HelperSetting(name: "serialnumber", label: "Serial Number", value: "123", choices: [], isReadOnly: true),
                HelperSetting(name: "strangething", label: "Strange Thing", value: "a", choices: ["a", "b"], isReadOnly: false),
                HelperSetting(name: "iso", label: "ISO Speed", value: "400", choices: ["400", "800"], isReadOnly: false),
            ], features: [.focusDrive, .release, .bulb]), Data())
        case .set(let name, let value): (.setting(HelperSetting(name: name, label: "", value: value, choices: ["400", "800"], isReadOnly: false)), Data())
        case .capture: (.files([CapturedFile(folder: "/card/DCIM", name: "IMG_0001.CR3"), CapturedFile(folder: "/card/DCIM", name: "IMG_0001.JPG")], missed: 0), Data())
        case .preview: (.picture(focus: nil), jpeg)
        default: (.done, Data())
        }
    }
}

@Test func connectsToTheCanonAndSortsSettings() async throws {
    let helper = cameraHelper(), camera = USBCamera { helper }
    let info = try await camera.connect()
    #expect(info.model == "Canon EOS R5 C")
    #expect(info.capabilities.contains([.stillCapture, .focusDrive]))
    #expect(!info.capabilities.contains(.movieRecording))
    #expect(helper.requests == [.detect, .open(r5c), .settings])
    let settings = try await camera.settings()
    #expect(settings.map(\.label) == ["ISO", "Strange Thing"])
    #expect(settings.map(\.group) == ["Exposure", "More"])
    #expect(try await camera.set(.iso, to: "800").value == "800")
    let shot = try await camera.capture()
    #expect(shot.fileName == "IMG_0001.CR3 + IMG_0001.JPG")
    try await camera.download(shot.files[0], to: URL(filePath: "/tmp/a b.CR3"))
    #expect(helper.requests.last == .download(shot.files[0], path: "/tmp/a b.CR3"))
    try await camera.driveFocus(.far, .large)
    #expect(helper.requests.last == .focus("Far 3"))
}

@Test func missingCameraIsExplained() async {
    let camera = USBCamera { FakeHelper { _ in (.cameras([]), Data()) } }
    await #expect(throws: CameraError.notFound) { try await camera.connect() }
    await #expect(throws: CameraError.notConnected) { try await camera.capture() }
}

@Test func cameraErrorsArePassedOn() async throws {
    let camera = USBCamera { FakeHelper { $0 == .detect ? (.cameras([r5c]), Data()) : (.failure("The camera is busy."), Data()) } }
    await #expect(throws: CameraError.deviceFailure("The camera is busy.")) { try await camera.connect() }
}

@Test func failedConnectionReleasesTheCamera() async {
    let helper = FakeHelper { request in
        switch request {
        case .detect: (.cameras([r5c]), Data())
        default: (.inUse, Data())
        }
    }
    await #expect(throws: CameraError.inUse) { try await USBCamera(claimPause: .milliseconds(1)) { helper }.connect() }
    #expect(helper.isFinished)
}

@Test func finishedHelperQuitsByItself() async throws {
    let helper = try HelperProcess(executable: helperURL())
    guard case .cameras = try await helper.send(.detect, timeout: .seconds(20)).reply else { Issue.record("expected a camera list"); return }
    await helper.finish()
    await #expect(throws: CameraError.notConnected) { try await helper.send(.detect, timeout: .seconds(1)) }
}

@Test func hangingHelperDoesNotHoldUpTheApp() async throws {
    let helper = try HelperProcess(executable: URL(filePath: "/bin/sleep"), arguments: ["60"], grace: .milliseconds(100), captureGrace: .milliseconds(600))
    let pending = Task { try await helper.send(.capture(.usual), timeout: .seconds(150)) }
    try await Task.sleep(for: .milliseconds(50))
    let clock = ContinuousClock(), start = clock.now
    await helper.finish()
    // An exposure gets more time than other commands, because cutting it off can block the camera.
    #expect(clock.now - start > .milliseconds(500))
    #expect(clock.now - start < .seconds(3))
    await #expect(throws: CameraError.self) { try await pending.value }
}

@Test func pulledCableEndsTheConnection() async throws {
    let helper = FakeHelper { request in
        switch request {
        case .detect: (.cameras([r5c]), Data())
        case .open: (.done, Data())
        case .settings: (.settings([], features: []), Data())
        default: (.lost, Data())
        }
    }
    let camera = USBCamera { helper }
    _ = try await camera.connect()
    await #expect { try await camera.capture() } throws: { if case CameraError.connectionLost = $0 { true } else { false } }
    #expect(helper.isFinished)
    await #expect(throws: CameraError.notConnected) { try await camera.settings() }
}

// MARK: - Holding the release

/// A helper with a shutter: photos are announced after the release, the JPEG a little later than the RAW.
private final class ShutterHelper: HelperTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [HelperRequest] = [], opened: ContinuousClock.Instant?, announced: [[CapturedFile]]
    private(set) var exposure: Duration?
    private let pressFails: Bool, earlier: [CapturedFile]
    private var failingReleases: Int
    init(announces: [[CapturedFile]] = [], earlier: [CapturedFile] = [], pressFails: Bool = false, failingReleases: Int = 0) {
        announced = announces
        self.earlier = earlier
        self.pressFails = pressFails
        self.failingReleases = failingReleases
    }
    var requests: [HelperRequest] { lock.withLock { log } }
    func finish() async {}
    func send(_ request: HelperRequest, timeout: Duration) async throws -> (reply: HelperReply, payload: Data) {
        let reply: HelperReply = lock.withLock {
            log.append(request)
            switch request {
            case .detect: return .cameras([r5c])
            case .settings: return .settings([], features: [.release, .bulb])
            case .press:
                opened = .now
                return pressFails ? .failure("The camera is busy.") : .files(earlier, missed: 0)
            case .release:
                if failingReleases > 0 {
                    failingReleases -= 1
                    return .failure("The camera does not react.")
                }
                exposure = opened.map { .now - $0 }
                opened = nil
                return .done
            case .newFiles: return .files(opened == nil && !announced.isEmpty ? announced.removeFirst() : [], missed: 0)
            case .download, .open: return .done
            default: return .failure("unexpected")
            }
        }
        // Like the real helper, which completes a request even if nobody waits for it any more.
        if case .newFiles(let limit) = request { await Task.detached { try? await Task.sleep(for: .seconds(min(limit, 0.02))) }.value }
        return (reply, Data())
    }
}

private func file(_ name: String) -> CapturedFile { CapturedFile(folder: "/card/DCIM", name: name) }

@Test func longExposureWaitsForItsPhoto() async throws {
    let helper = ShutterHelper(announces: [[], [file("IMG_7.CR3")], [file("IMG_7.JPG"), file("IMG_6.JPG")]]), camera = USBCamera { helper }
    let info = try await camera.connect()
    #expect(info.capabilities.contains([.burst, .bulb]))
    let shot = try await camera.capture(.bulb(.milliseconds(300)))
    #expect(shot.files == [file("IMG_7.CR3"), file("IMG_7.JPG")])
    let exposure = try #require(helper.exposure)
    #expect(exposure >= .milliseconds(300) && exposure < .milliseconds(450))
    // Nothing gets lost: the file of another photo is handed over with the next question.
    #expect(try await camera.newFiles(within: .zero) == [file("IMG_6.JPG")])
}

/// The camera does not answer the question for new files. What it has announced before is still handed over later.
@Test func filesSurviveAnUnansweredQuestion() async throws {
    let questions = OSAllocatedUnfairLock(initialState: 0)
    let helper = FakeHelper { request in
        switch request {
        case .detect: (.cameras([r5c]), Data())
        case .settings: (.settings([], features: [.release, .bulb]), Data())
        case .press: (.files([file("IMG_1.CR3")], missed: 0), Data())
        case .newFiles where questions.withLock({ $0 += 1; return $0 }) == 1: (.failure("The camera is busy."), Data())
        case .newFiles: (.files([file("IMG_2.CR3")], missed: 0), Data())
        default: (.done, Data())
        }
    }
    let camera = USBCamera { helper }
    _ = try await camera.connect()
    try await camera.startBurst()
    try await camera.endBurst()
    await #expect(throws: (any Error).self) { try await camera.newFiles(within: .zero) }
    #expect(try await camera.newFiles(within: .zero) == [file("IMG_1.CR3"), file("IMG_2.CR3")])
}

/// A photo taken with the button on the camera just before must not be taken for the long exposure.
@Test func earlierFilesAreNotTheLongExposure() async throws {
    let helper = ShutterHelper(announces: [[], [file("IMG_9.CR3")]], earlier: [file("IMG_8.CR3")]), camera = USBCamera { helper }
    _ = try await camera.connect()
    #expect(try await camera.capture(.bulb(.milliseconds(50))).files == [file("IMG_9.CR3")])
    #expect(try await camera.newFiles(within: .zero) == [file("IMG_8.CR3")])
}

@Test func lettingGoIsTriedAgain() async throws {
    let helper = ShutterHelper(failingReleases: 1), camera = USBCamera { helper }
    _ = try await camera.connect()
    try await camera.startBurst()
    try await camera.endBurst()
    #expect(helper.requests.count { $0 == .release } == 2)
    let stuck = USBCamera { ShutterHelper(failingReleases: 9) }
    _ = try await stuck.connect()
    try await stuck.startBurst()
    await #expect(throws: CameraError.deviceFailure("The camera does not react.")) { try await stuck.endBurst() }
    // The helper goes on by itself. The app must not be blocked by it.
    _ = try await stuck.settings()
}

@Test func focusIsHandledAsTheSeriesNeeds() async throws {
    let helper = cameraHelper(), camera = USBCamera { helper }
    _ = try await camera.connect()
    for (exposure, focus) in [(Exposure.standard, HelperFocus.usual), (.keepingFocus, .keep), (.lockedFocus, .lock)] {
        _ = try await camera.capture(exposure)
        #expect(helper.requests.last == .capture(focus))
    }
}

/// Other requests would delay closing the shutter, for example a copy of 50 MB.
@Test func nothingIsSentWhileTheShutterIsOpen() async throws {
    let helper = ShutterHelper(announces: [[file("IMG_1.CR3")]]), camera = USBCamera { helper }
    _ = try await camera.connect()
    async let shot = camera.capture(.bulb(.milliseconds(250)))
    try await Task.sleep(for: .milliseconds(60))
    async let copy: Void = camera.download(file("IMG_0.CR3"), to: URL(filePath: "/tmp/x"))
    async let settings = camera.settings()
    _ = try await (shot, copy, settings)
    let requests = helper.requests, press = try #require(requests.firstIndex { if case .press = $0 { true } else { false } })
    #expect(requests[press + 1] == .release)
    #expect(requests.contains { if case .download = $0 { true } else { false } })
}

@Test func cancellingClosesTheShutterAndKeepsThePhoto() async throws {
    let helper = ShutterHelper(announces: [[file("IMG_1.CR3")]]), camera = USBCamera { helper }
    _ = try await camera.connect()
    let start = ContinuousClock.now, task = Task { try await camera.capture(.bulb(.seconds(30))) }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    #expect(try await task.value.files == [file("IMG_1.CR3")])
    #expect(ContinuousClock.now - start < .seconds(5))
    #expect(helper.requests.contains(.release))
}

@Test func burstIsReleasedAndOtherRequestsWait() async throws {
    let helper = ShutterHelper(), camera = USBCamera { helper }
    _ = try await camera.connect()
    try await camera.startBurst()
    async let copy: Void = camera.download(file("IMG_0.CR3"), to: URL(filePath: "/tmp/x"))
    _ = try await camera.newFiles(within: .milliseconds(20))
    try await camera.endBurst()
    try await copy
    let requests = helper.requests
    #expect(try #require(requests.firstIndex(of: .release)) < #require(requests.firstIndex { if case .download = $0 { true } else { false } }))
    // A failed press must not leave everything waiting.
    let busy = USBCamera { ShutterHelper(pressFails: true) }
    _ = try await busy.connect()
    await #expect(throws: CameraError.self) { try await busy.startBurst() }
    #expect(try await busy.settings().isEmpty)
}

/// macOS opens a new camera itself for a moment.
@Test func takenCameraIsTriedAgain() async throws {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let helper = FakeHelper { request in
        switch request {
        case .detect: return (.cameras([r5c]), Data())
        case .open: return (attempts.withLock { $0 += 1; return $0 } < 3 ? .inUse : .done, Data())
        default: return (.settings([], features: []), Data())
        }
    }
    _ = try await USBCamera(claimPause: .milliseconds(5)) { helper }.connect()
    #expect(attempts.withLock { $0 } == 3)
}

@Test func reportNamesSettingsButNothingPersonal() async throws {
    let log = ConnectionLog(), helper = cameraHelper(), camera = USBCamera(log: log) { helper }
    _ = try await camera.connect()
    _ = try await camera.capture()
    _ = try await camera.set(SettingKey(rawValue: "artist"), to: "Jane Doe")
    try await camera.download(file("IMG_0001.CR3"), to: URL(filePath: "/Users/jane/IMG_0001.CR3"))
    let report = log.report()
    for text in ["iso = 400", "400 | 800", "Offers: bulb, focusDrive, release", "capture → IMG_0001.CR3, IMG_0001.JPG", "copy IMG_0001.CR3 → ok"] { #expect(report.contains(text), "\(text)") }
    for text in ["123", "Jane", "jane"] { #expect(!report.contains(text), "\(text)") }
}

/// Letting go must never be forgotten, whatever the camera answers.
@Test func failedReleaseStaysNotedUntilItWorks() throws {
    let session = GPhotoSession()
    var answers: [Int32] = [], written: [String] = []
    session.writer = { name, value in
        written.append("\(name)=\(value)")
        if let code = answers.isEmpty ? nil : answers.removeFirst() { throw GPhotoError(code: code) }
    }
    // A few errors are covered by one request.
    session.held = (.burst, true, .now + .seconds(60), true)
    answers = [GP_ERROR, GP_ERROR_CAMERA_BUSY, GP_ERROR]
    guard case .done = session.handle(.release).reply else { Issue.record("should have worked in the end"); return }
    #expect(written == Array(repeating: "eosremoterelease=Release", count: 4) && session.releaseDeadline == nil)

    // If it keeps failing, the helper has to come back to it soon.
    written = []
    session.held = (.bulb, false, .now, true)
    answers = Array(repeating: GP_ERROR, count: 10_000)
    session.releaseOverdue(within: .milliseconds(120))
    #expect(try #require(session.releaseDeadline) - .now <= .seconds(1))
    #expect(written.first == "bulb=Off" && written.count >= 2)
    answers = []
    session.held?.deadline = .now
    session.releaseOverdue()
    #expect(session.releaseDeadline == nil)

    // Without a connection there is nothing left to hold.
    session.held = (.burst, true, .now + .seconds(60), true)
    answers = [GP_ERROR_IO_USB_FIND]
    #expect(session.handle(.release).reply == .lost)
    #expect(session.releaseDeadline == nil)
}

/// The helper process itself lets go of the release when the app no longer answers. Without a camera there is nothing to hold.
@Test func sessionHoldsNothingWithoutCamera() {
    let session = GPhotoSession()
    _ = session.handle(.press(.burst, limit: 60))
    #expect(session.releaseDeadline == nil)
    guard case .done = session.handle(.release).reply else { Issue.record("releasing must always be possible"); return }
}

@Test func liveViewJPEGIsDecoded() async throws {
    let context = try #require(CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    let jpeg = data as Data, camera = USBCamera { cameraHelper(jpeg: jpeg) }
    _ = try await camera.connect()
    let frame = try await camera.liveViewFrame()
    #expect(frame.width == 64 && frame.height == 32)
    #expect(frame.bgra[0] < 12 && frame.bgra[1] < 12 && frame.bgra[2] > 243)
}

// MARK: - What the Camera tool shows

/// Entries as libgphoto2 lists them for EOS R bodies, after the lists of the EOS R, R5, R6 Mark III and R7 in its project.
private let eosEntries = [
    HelperSetting(name: "autoexposuremode", label: "Canon Auto Exposure Mode", value: "AV", choices: ["P", "TV", "AV", "Manual", "Bulb", "A_DEP", "DEP", "Custom", "Lock", "Green", "Night Portrait", "Sports", "Portrait", "Fv", "Food"], isReadOnly: false),
    HelperSetting(name: "customfuncex", label: "Custom Functions Ex", value: "38,1,1,2c,3,101", choices: [], isReadOnly: false),
    HelperSetting(name: "focusarea", label: "Focus Area", value: "2987425663", choices: [], isReadOnly: false),
    HelperSetting(name: "remotemode", label: "Remote Mode", value: "0", choices: [], isReadOnly: false),
    HelperSetting(name: "strobofiring", label: "Strobo Firing", value: "1", choices: ["1"], isReadOnly: true),
    HelperSetting(name: "Battery Level", label: "Battery Level", value: "50%", choices: [], isReadOnly: true),
    HelperSetting(name: "bracketmode", label: "Bracket Mode", value: "Unknown value 0000", choices: ["Unknown value 0000"], isReadOnly: false),
    HelperSetting(name: "aspectratio", label: "Aspect Ratio", value: "3:2", choices: ["3:2", "Unknown value 000d", "1:1"], isReadOnly: false),
    HelperSetting(name: "batterylevel", label: "Battery Level", value: "50%", choices: [], isReadOnly: true),
]

@Test func onlyUsefulSettingsAreShown() {
    let shown = SettingCatalog.settings(eosEntries, model: "Canon EOS R6m2").map(\.key.rawValue)
    #expect(shown == ["autoexposuremode", "aspectratio", "batterylevel"])
}

@Test func theR5COffersTheModesOfItsManual() {
    func modes(_ model: String, current: String = "AV") -> [String] {
        let entry = HelperSetting(name: "autoexposuremode", label: "", value: current, choices: eosEntries[0].choices, isReadOnly: false)
        return SettingCatalog.settings([entry], model: model)[0].choices
    }
    #expect(modes("Canon EOS R5 C") == ["P", "TV", "AV", "Manual", "Bulb", "Custom", "Green", "Fv"])
    #expect(modes("Canon EOS R5C", current: "Sports").contains("Sports") && !modes("Canon EOS R5C").contains("Portrait"))
    // Other cameras keep the list of the driver.
    #expect(modes("Canon EOS R6m2").count == 15)
}

/// Only a shutter that is certainly closed may be asked again. The texts are those of libgphoto2.
@Test func errorsSayWhetherTheShutterHasOpened() {
    let pressing = "'camera_trigger_canon_eos_capture (camera, context)' failed: 'I/O in progress' (-110)", waiting = "'camera_keep_device_on (camera)' failed: 'I/O in progress' (-110)"
    func shutter(_ code: Int32, _ messages: String..., log: [String] = []) -> GPhotoSession.Shutter { GPhotoSession.shutter(after: code, messages: messages, log: log) }
    // Busy without a message can be before the press or long after it. Only the log knows, and if it says nothing, nobody releases again.
    #expect(shutter(GP_ERROR_CAMERA_BUSY, log: [pressing]) == .closed && shutter(GP_ERROR_CAMERA_BUSY, log: [waiting]) == .unknown && shutter(GP_ERROR_CAMERA_BUSY) == .unknown && shutter(GP_ERROR, log: [pressing]) == .unknown)
    #expect(shutter(GP_ERROR_CAMERA_BUSY, "Canon EOS Half-Press failed (0x2019: PTP Device Busy)") == .closed && shutter(GP_ERROR_CAMERA_BUSY, "Canon EOS Full-Press failed (0x2019: PTP Device Busy)") == .closed)
    #expect(shutter(GP_ERROR, "Canon EOS Auto-Focus failed, could not capture.") == .unfocused)
    // Older bodies answer with a number, and the EOS M with the state of its button.
    #expect(shutter(GP_ERROR, "Canon EOS Capture failed to release: Perhaps no focus?") == .unfocused && shutter(GP_ERROR, "Canon EOS M Capture failed: Perhaps no focus?") == .unfocused)
    #expect(shutter(GP_ERROR_NO_MEMORY, "Canon EOS Capture failed to release: Card read-only?") == .closed && shutter(GP_ERROR_CAMERA_BUSY, "Canon EOS Capture failed (0x2019: PTP Device Busy)") == .closed)
    // Letting go comes after the full press. Busy or not, the photo may have been taken.
    for text in ["Canon EOS Full-Release failed (0x2019: PTP Device Busy)", "Canon EOS Half-Release failed (0x2019: PTP Device Busy)", "Canon EOS Get Changes failed (0x2019: PTP Device Busy)"] {
        #expect(shutter(GP_ERROR_CAMERA_BUSY, text) == .unknown && shutter(GP_ERROR_CAMERA_BUSY, "Canon EOS Full-Press failed (0x2019: PTP Device Busy)", text) == .unknown, "\(text)")
    }
    // No photo after 90 seconds, or something nobody has thought of.
    #expect(shutter(GP_ERROR) == .unknown && shutter(GP_ERROR_IO) == .unknown && shutter(GP_ERROR_CAMERA_BUSY, "Something else") == .unknown)
}

/// The source of the driver the app is built with, once scripts/build-libs.sh has run.
private let driverSource: URL? = {
    let builds = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: ".build/libs/build")
    return try? FileManager.default.contentsOfDirectory(at: builds, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("libgphoto2-") }
}()

/// The driver still says what the app listens for. What the app makes of it is tested by scripts/test-driver.sh.
@Test(.enabled(if: driverSource != nil, "Run scripts/build-libs.sh first")) func theDriverStillSaysTheseWords() throws {
    let folder = try #require(driverSource)
    let library = try String(contentsOf: folder.appending(path: "camlibs/ptp2/library.c"), encoding: .utf8), config = try String(contentsOf: folder.appending(path: "camlibs/ptp2/config.c"), encoding: .utf8)
    for text in ["Canon EOS Half-Press failed", "Canon EOS Full-Press failed", "Canon EOS Full-Release failed", "Canon EOS Half-Release failed", "Canon EOS Get Changes failed", "Canon EOS Auto-Focus failed, could not capture.", "Canon EOS Capture failed to release: Perhaps no focus?", "Canon EOS M Capture failed: Perhaps no focus?"] { #expect(library.contains("_(\"\(text)\")"), "\(text)") }
    #expect(library.contains("CR (camera_trigger_canon_eos_capture (camera, context));") && library.contains("CR (camera_keep_device_on (camera));"))
    for name in ["autofocus", "eosafframes", "eostouchafposition", "eosremoterelease", "subjectdetection", "eyedetection", "shuttertype", "focusbracketing", "focusbracketingshots", "focusbracketingincrement"] { #expect(config.contains("\"\(name)\""), "\(name)") }
}

/// A picture in the shape of a whole photo, or of a crop.
private func jpeg(_ width: Int, _ height: Int) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-tests-\(UUID().uuidString).jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    try PixelFrame(width: width, height: height, bgra: [UInt8](repeating: 120, count: width * height * 4)).write(to: url, as: .jpeg)
    return try Data(contentsOf: url)
}

/// The driver gives sensor pixels, the app draws parts of the picture, and a click goes the same way back.
@Test func focusFramesAndClicksFitThePicture() async throws {
    let whole = try jpeg(960, 640), cropped = try jpeg(640, 640), shape = OSAllocatedUnfairLock(initialState: whole), text = OSAllocatedUnfairLock<String?>(initialState: "2048,1366,1024,683,17,3;4096,2732,819,546,20,1")
    let crop = OSAllocatedUnfairLock(initialState: "3:2")
    func helper(_ model: String, _ features: Set<HelperFeature>) -> FakeHelper {
        FakeHelper { request in
            switch request {
            case .detect: (.cameras([HelperCamera(model: model, port: "usb:")]), Data())
            case .settings: (.settings([HelperSetting(name: "aspectratio", label: "", value: crop.withLock { $0 }, choices: ["3:2", "1.6x"], isReadOnly: false)], features: features), Data())
            case .preview: (.picture(focus: text.withLock { $0 }), shape.withLock { $0 })
            default: (.done, Data())
            }
        }
    }
    let one = helper("Canon EOS R5 C", [.focusFrames, .touchFocus]), camera = USBCamera { one }
    let info = try await camera.connect()
    #expect(info.capabilities.contains([.focusFrames, .touchFocus]))
    #expect(await camera.focusFrames().isEmpty)
    _ = try await camera.liveViewFrame()
    let frames = await camera.focusFrames()
    #expect(frames.map(\.state) == [.focused, .tracked] && abs(frames[0].rect.minX - 0.25) < 0.001 && abs(frames[0].rect.minY - 0.25) < 0.001 && abs(frames[0].rect.width - 0.125) < 0.001 && abs(frames[1].rect.midX - 0.55) < 0.001)
    // Not asked this time: the last frames stay. An empty list: the camera sees nothing.
    text.withLock { $0 = nil }
    _ = try await camera.liveViewFrame()
    #expect(await camera.focusFrames() == frames)
    text.withLock { $0 = "" }
    _ = try await camera.liveViewFrame()
    #expect(await camera.focusFrames().isEmpty)
    // Nobody knows which part of the sensor a crop shows.
    text.withLock { $0 = "2048,1366,1024,683,17,3" }
    shape.withLock { $0 = cropped }
    _ = try await camera.liveViewFrame()
    #expect(await camera.focusFrames().isEmpty)
    // So a click would land in the wrong place too.
    await #expect(throws: CameraError.self) { try await camera.focus(at: CGPoint(x: 0.5, y: 0.25)) }
    shape.withLock { $0 = whole }
    _ = try await camera.liveViewFrame()
    #expect(await camera.focusFrames().count == 1)
    try await camera.focus(at: CGPoint(x: 0.5, y: 0.25))
    // What was sharp before says nothing about the new place.
    #expect(await camera.focusFrames().isEmpty)
    try await camera.focus(at: CGPoint(x: 1.2, y: -1))
    #expect(one.requests.suffix(2) == [.touchFocus(x: 4096, y: 1366), .touchFocus(x: 8191, y: 0)])
    // A crop of 1.6 has the shape of the whole.
    crop.withLock { $0 = "1.6x" }
    _ = try await camera.settings()
    _ = try await camera.liveViewFrame()
    #expect(await camera.focusFrames().isEmpty)
    await #expect(throws: CameraError.self) { try await camera.focus(at: .zero) }
    await camera.disconnect()
    #expect(await camera.focusFrames().isEmpty)
    // A camera whose sensor nobody has looked up gets no frames rather than wrong ones, and its name as it is written on the body.
    let other = helper("Canon EOS 90D", [.focusFrames, .touchFocus]), old = USBCamera { other }
    #expect(try await !old.connect().capabilities.contains(.touchFocus))
    await #expect(throws: CameraError.self) { try await old.focus(at: .zero) }
    let second = helper("Canon EOS 5Rm2", [.touchFocus]), newer = USBCamera { second }
    let name = try await newer.connect()
    #expect(name.model == "Canon EOS R5 Mark II" && name.capabilities.contains(.touchFocus) && second.requests.contains(.open(HelperCamera(model: "Canon EOS 5Rm2", port: "usb:"))))
}

/// What newer drivers add to the settings of an EOS R camera.
@Test func newSettingsHaveTheirPlace() {
    func raw(_ name: String, _ value: String, _ choices: [String]) -> HelperSetting { HelperSetting(name: name, label: name, value: value, choices: choices, isReadOnly: false) }
    let settings = SettingCatalog.settings([
        raw("shuttertype", "Unknown value 0002", ["Electronic 1st curtain", "Unknown value 0002", "Electronic"]), raw("subjectdetection", "People", ["None", "People"]), raw("eyedetection", "Enable", ["Disable", "Enable"]),
        raw("focusbracketing", "Off", ["Off", "On"]), raw("focusbracketingshots", "100", []), raw("autofocus", "On", ["On", "Off"]), raw("eosafframes", "", []), raw("eosafframe", "0,0,0,0", []), raw("eosviewfinderhistogram", "", []),
    ])
    #expect(settings.map(\.key.rawValue).sorted() == ["eyedetection", "focusbracketing", "focusbracketingshots", "shuttertype", "subjectdetection"])
    let shutter = settings.first { $0.key == ShutterType.key }
    #expect(shutter?.displayValue == "Mechanical" && shutter?.choices.map { shutter!.format.text($0) } == ["Electronic 1st curtain", "Mechanical", "Electronic"])
}

/// 998 values are too many for a list, but the number can be typed.
@Test func longRangesAreTyped() throws {
    let shots = widget(GP_WIDGET_RANGE, "focusbracketingshots"), other = widget(GP_WIDGET_RANGE, "something")
    defer { for item in [shots, other] { gp_widget_free(item) } }
    for item in [shots, other] { gp_widget_set_range(item, 2, 999, 1) }
    try Widgets.write("120", to: shots)
    let setting = try #require(try Widgets.setting(shots))
    #expect(setting.value == "120" && setting.choices.isEmpty && !setting.isReadOnly)
    #expect(try Widgets.setting(other)?.isReadOnly == true)
}

@Test func everySettingWithANameIsExplained() {
    let missing = SettingCatalog.named.filter { SettingHelp.text(for: SettingKey(rawValue: $0)) == nil }
    #expect(missing.isEmpty, "\(missing)")
}

/// One click is one photo. Whatever the camera says and whatever is known about it, the app releases once, or not at all.
@Test func theReleaseIsNeverPressedTwice() throws {
    let file = CapturedFile(folder: "/", name: "IMG_0001.CR3")
    // Newer drivers leave out the autofocus themselves. Then there is only this one way, whatever comes of it.
    for focus in [HelperFocus.keep, .lock] {
        for works in [true, false] {
            var known: Bool?, ways: [String] = []
            let photo = try? GPhotoSession.release(focus, keepsFocus: &known, withoutFocusing: { ways.append("without"); if works { return file } else { throw CameraError.busy } },
                                                   button: { ways.append("button"); return .refused }, usual: { ways.append("usual"); return file })
            #expect(ways == ["without"] && (photo != nil) == works)
        }
        // The driver stopped before the shutter could open, so the button may try, once, and still nothing focuses.
        var known: Bool?, ways: [String] = []
        let photo = try GPhotoSession.release(focus, keepsFocus: &known, withoutFocusing: { ways.append("without"); return nil }, button: { ways.append("button"); return .photo(file) }, usual: { ways.append("usual"); return file })
        #expect(photo == file && ways == ["without", "button"])
    }
    var untouched: Bool?
    #expect(try GPhotoSession.release(.usual, keepsFocus: &untouched, withoutFocusing: { throw CameraError.busy }, button: { .refused }, usual: { file }) == file)
    for focus in [HelperFocus.usual, .keep, .lock] {
        for before in [nil, true, false] as [Bool?] {
            for result in [GPhotoSession.ButtonResult.photo(file), .refused, .silence(isGarbled: true), .silence(isGarbled: false)] {
                var known = before, pressed = 0, usual = 0
                let photo = try? GPhotoSession.release(focus, keepsFocus: &known, withoutFocusing: nil) { pressed += 1; return result } usual: { usual += 1; return file }
                // A refused button has not moved the shutter. Everything else that was pressed counts.
                let releases = (result == .refused ? 0 : pressed) + usual, situation = "\(focus), \(String(describing: before)), \(result)"
                #expect(releases <= 1 && pressed <= 1 && usual <= 1, "\(situation)")
                #expect((photo != nil) == (releases == 1 && (usual == 1 || result == .photo(file))), "\(situation)")
                // With its focus locked, a photo is never taken in a way that focuses.
                #expect(focus != .lock || usual == 0, "\(situation)")
                #expect(focus != .usual || pressed == 0 && known == before, "\(situation)")
            }
        }
    }
    func known(_ result: GPhotoSession.ButtonResult, _ before: Bool?) -> Bool? { GPhotoSession.keepsFocus(after: result, before: before) }
    for before in [nil, true, false] as [Bool?] {
        // Something came that could not be read: probably the photo. That says nothing against the button.
        #expect(known(.photo(file), before) == true && known(.silence(isGarbled: true), before) == before)
    }
    // A camera that does not react at all gets the usual release for the next photo, but not one that has done it before.
    #expect(known(.silence(isGarbled: false), nil) == false && known(.silence(isGarbled: false), true) == true && known(.refused, nil) == false && known(.refused, true) == true)
}
