import CameraCore
import CGPhoto2
import CoreGraphics
import Foundation
import ImageIO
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
    for request in [HelperRequest.settings, .capture, .download(CapturedFile(folder: "/", name: "a"), path: "/nonexistent/a"), .preview, .focus("Near 1"), .set(name: "iso", value: "100")] {
        guard case .failure = session.handle(request).reply else { Issue.record("\(request) should fail"); continue }
    }
    session.close()
}

@Test func interruptedConnectionsAreRecognised() {
    #expect(GPhotoSession.reply(for: GP_ERROR_IO_USB_FIND) == .lost)
    #expect(GPhotoSession.reply(for: GP_ERROR_IO_READ) == .lost)
    #expect(GPhotoSession.reply(for: GP_ERROR_IO_USB_CLAIM) == .inUse)
    #expect(GPhotoSession.reply(for: GP_ERROR_CAMERA_BUSY) == .failure("The camera is busy."))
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
            ], canDriveFocus: true), Data())
        case .set(let name, let value): (.setting(HelperSetting(name: name, label: "", value: value, choices: ["400", "800"], isReadOnly: false)), Data())
        case .capture: (.files([CapturedFile(folder: "/card/DCIM", name: "IMG_0001.CR3"), CapturedFile(folder: "/card/DCIM", name: "IMG_0001.JPG")]), Data())
        case .preview: (.picture, jpeg)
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
    await #expect(throws: CameraError.inUse) { try await USBCamera { helper }.connect() }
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
    let pending = Task { try await helper.send(.capture, timeout: .seconds(150)) }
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
        case .settings: (.settings([], canDriveFocus: false), Data())
        default: (.lost, Data())
        }
    }
    let camera = USBCamera { helper }
    _ = try await camera.connect()
    await #expect { try await camera.capture() } throws: { if case CameraError.connectionLost = $0 { true } else { false } }
    #expect(helper.isFinished)
    await #expect(throws: CameraError.notConnected) { try await camera.settings() }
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
