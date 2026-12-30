import AppKit
import CameraCore
import FilmScan
import Merging
@testable import Monitoring
import SwiftUI
import Testing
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

    /// It could take many minutes, while no photo can be taken.
    @Test func moviesOfOtherCamerasStayOnTheCard() async throws {
        let camera = PlainCamera(), model = try await connected(.studio, camera)
        await camera.recordOnBody()
        model.capture()
        try await eventually("both") { model.isIdle && model.waitingCopies == 0 && model.session.items.count == 2 }
        let movie = try #require(model.session.items.first { $0.kind == .movie })
        #expect(movie.state == .onCard && movie.name == "MVI_0007.MP4" && model.uncopied.isEmpty)
        model.copyToMac(movie)
        try await eventually("copied") { model.session.items.first { $0.kind == .movie }?.url != nil }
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
