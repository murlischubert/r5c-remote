import AppKit
@testable import CameraCore
import FilmScan
import Monitoring
import Observation
import SwiftUI
import Testing
@testable import R5CRemote

/// Everything that clicks and types in windows. There is only one mouse and one keyboard, so these suites never run at the same time.
@Suite(.serialized) enum WindowEvents {}

/// Takes the keyboard although the test program is not in front.
private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

extension WindowEvents {
/// The real window, with typed keys and measured views.
@MainActor
@Suite(.serialized)
struct WindowTests {
    private let defaults: UserDefaults
    private let model: AppModel

    init() throws {
        _ = NSApplication.shared
        defaults = try temporaryDefaults()
        model = try AppModel(defaults: defaults)
    }

    private func open(_ view: some View, width: Double = 1440, height: Double = 900) -> NSWindow {
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderBack(nil)
        return window
    }

    /// SwiftUI keeps what a window has shown for a while. Its camera would go on and slow all later tests down.
    private func close(_ window: NSWindow) {
        window.close()
        model.select(connection: .none)
    }

    private func connect(_ workflow: Workflow) async throws {
        model.begin(workflow)
        model.select(connection: workflow.mode == .video ? .simulatedVideo : .simulatedPhoto)
        try await eventually("connected") { model.info?.mode == (workflow.mode ?? .photo) && model.isLive && model.scopes != nil }
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private func type(_ text: String, in window: NSWindow) async throws {
        for character in text {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                               characters: String(character), charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0)))
            }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    /// Whether a change touches anything that these values depend on.
    private func isTouched(_ read: () -> Void, by change: () async throws -> Void) async rethrows -> Bool {
        final class Flag: @unchecked Sendable { var isRaised = false }
        let flag = Flag()
        withObservationTracking(read) { flag.isRaised = true }
        try await change()
        return flag.isRaised
    }

    /// Whoever chooses no camera any more has a Mac that rests, also with the window still open.
    @Test func nothingRunsWithoutACamera() async throws {
        try await connect(.scene)
        let window = open(ContentView(model: model))
        #expect(model.keepsAwake)
        close(window)
        try await eventually("rest") { !model.isLive && !model.keepsAwake && model.info == nil }
    }

    // MARK: - Typing

    @Test func aColorTemperatureCanBeTyped() async throws {
        #expect(KelvinChoice.value(of: "4300") == 4300 && KelvinChoice.value(of: "4") == 2000 && KelvinChoice.value(of: "99999999999999999999999") == 15000 && KelvinChoice.value(of: "5600 K") == 5600 && KelvinChoice.value(of: "5.600") == 5600)
        #expect(KelvinChoice.value(of: "") == nil && KelvinChoice.value(of: "warm") == nil)
        model.begin(.scene)
        model.openStep = .plan
        let window = open(ContentView(model: model))
        defer { close(window) }
        func field() -> NSTextField? { window.contentView.flatMap { views($0).compactMap { $0 as? NSTextField }.first { $0.isEditable && $0.stringValue == "5600" } } }
        try await eventually("field") { field() != nil }
        let kelvin = try #require(field())
        #expect(window.makeFirstResponder(kelvin))
        (window.firstResponder as? NSTextView)?.selectAll(nil)
        try await type("4300", in: window)
        // Nothing half finished reaches the project, and nobody corrects the number while it is typed.
        #expect(model.project.kelvin == 5600 && (window.firstResponder as? NSTextView)?.string == "4300")
        window.makeFirstResponder(nil)
        try await eventually("taken over") { model.project.kelvin == 4300 }
        // A busy app sees somebody come, type and leave all at once.
        #expect(window.makeFirstResponder(kelvin))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("3200", replacementRange: editor.selectedRange())
        window.makeFirstResponder(nil)
        try await eventually("taken over at once", within: .seconds(5)) { model.project.kelvin == 3200 }
        #expect(kelvin.stringValue == "3200")
    }

    @Test func anOpenedPhotoTakesTheKeys() async throws {
        try await connect(.studio)
        for index in 0..<3 {
            model.capture()
            try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.session.items.count == index + 1 }
        }
        model.begin(.review)
        model.showsFilmstrip = false
        let window = open(ContentView(model: model))
        defer { close(window) }
        try await Task.sleep(for: .milliseconds(300))
        let shots = model.session.visibleShots
        model.open(shots[1])
        try await eventually("open") { model.viewing == .item(shots[1].lead.id) }
        try await Task.sleep(for: .milliseconds(300))
        try await type("4", in: window)
        #expect(model.session.visibleShots.map(\.rating) == [0, 4, 0])
        // While the live picture is shown, the same keys must not reach a photo that nobody sees.
        model.showLive()
        try await Task.sleep(for: .milliseconds(200))
        try await type("x", in: window)
        #expect(model.session.visibleShots.map(\.rating) == [0, 4, 0])
    }

    /// Real arrow keys come with the function key, which stars and letters do not have.
    @Test func arrowsStepThroughThePhotos() async throws {
        try await connect(.studio)
        for index in 0..<3 {
            model.capture()
            try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.session.items.count == index + 1 }
        }
        model.begin(.review)
        model.showsFilmstrip = false
        let window = open(ContentView(model: model))
        defer { close(window) }
        try await Task.sleep(for: .milliseconds(300))
        let shots = model.session.visibleShots
        model.open(shots[0])
        try await eventually("open") { model.viewing == .item(shots[0].lead.id) }
        try await Task.sleep(for: .milliseconds(300))
        func press(_ key: Int, _ code: UInt16) throws {
            let text = String(try #require(UnicodeScalar(key)))
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                               characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
            }
        }
        try press(NSRightArrowFunctionKey, 124)
        try await eventually("next") { model.viewing == .item(shots[1].lead.id) }
        try press(NSLeftArrowFunctionKey, 123)
        try await eventually("back") { model.viewing == .item(shots[0].lead.id) }
        // A photo that is only on the card can be marked, but not seen. X must not reject it by accident.
        _ = model.session.add(.photo, name: "CARD.CR3", detail: "", state: .onCard)
        model.selection = model.session.items.first { $0.name == "CARD.CR3" }?.shot
        try await Task.sleep(for: .milliseconds(200))
        try await type("x", in: window)
        #expect(model.session.items.allSatisfy { $0.rating == 0 })
    }

    // MARK: - Room

    /// The bar calculates what fits instead of building every version, so the calculation has to be right.
    @Test func theBarFitsEveryWindow() async throws {
        defer { model.select(connection: .none) }
        func check(_ place: String) {
            let bar = TransportBar(model: model)
            for fit in TransportBar.Fit.allCases {
                let real = NSHostingView(rootView: bar.bar(fit).fixedSize(horizontal: true, vertical: false)).fittingSize.width, room = bar.needed(fit)
                #expect(real <= room && room < real + 60, "\(place), \(fit): takes \(real), calculated \(room)")
            }
            // The smallest window is 1180 points wide, less the tools.
            #expect(bar.needed(.narrow) <= 1180 - 289, "\(place): \(bar.needed(.narrow))")
            #expect(bar.fit(5000) == .everything && bar.fit(100) == .narrow)
        }
        for workflow in Workflow.allCases {
            model.begin(workflow)
            check("\(workflow), not connected")
        }
        try await connect(.studio)
        for workflow in Workflow.photo + Workflow.both {
            model.begin(workflow)
            check("\(workflow), PHOTO")
        }
        // A series that waits for its next photo.
        model.begin(.timeLapse)
        (model.plan.seriesFrames, model.plan.intervalSeconds, model.plan.delaySeconds) = (100, 60, 0)
        model.startInterval()
        try await eventually("waiting") { (model.progress?.completed ?? 0) >= 1 }
        try await Task.sleep(for: .milliseconds(300))
        check("series")
        model.cancelSequence()
        try await eventually("stopped") { !model.isSequenceRunning }
        for aid in [Aid.zebra, .skin, .peaking, .falseColor] { model.binding(aid).wrappedValue = true }
        model.spot = CGPoint(x: 0.5, y: 0.5)
        check("everything on")
        try await connect(.scene)
        for workflow in Workflow.video + Workflow.both {
            model.begin(workflow)
            check("\(workflow), VIDEO")
        }
        model.toggleRecording()
        try await eventually("recording") { model.isRecording }
        check("recording")
        model.toggleRecording()
        try await eventually("stopped") { !model.isRecording }
    }

    /// Scopes that were made tall in a large window used to push the picture and the status bar out of a small one.
    @Test func tallScopesLeaveRoomForThePicture() async throws {
        try await connect(.everything)
        (model.showsFilmstrip, model.showsScopes, model.bottomHeight) = (true, true, 460)
        let window = open(ContentView(model: model), width: 1180, height: 700)
        defer { close(window) }
        func picture() -> NSView? { window.contentView.flatMap { views($0).first { $0 is MonitorMTKView } } }
        try await eventually("picture") { (picture()?.bounds.height ?? 0) >= 150 }
        let content = try #require(window.contentView), frame = try #require(picture().map { $0.convert($0.bounds, to: content) })
        #expect(content.bounds.height == 700 && content.bounds.contains(frame), "\(frame)")
        // The wish is kept for a larger window.
        #expect(model.bottomHeight == 460)
    }

    // MARK: - Numbers that run

    @Test func theTimecodeRunsAlone() async throws {
        defer { model.select(connection: .none) }
        try await connect(.scene)
        model.toggleRecording()
        try await eventually("recording") { model.isRecording }
        try await Task.sleep(for: .milliseconds(400))
        let first = try #require(model.timecode)
        // The bar, the guide and the cards do not depend on it.
        let isTouched = await isTouched({ _ = (model.cameraStatus, model.primaryCaption, Workflow.scene.steps.map(model.state)) }) { try? await Task.sleep(for: .milliseconds(1500)) }
        #expect(!isTouched && model.timecode != first)
        model.toggleRecording()
        try await eventually("stopped") { !model.isRecording }
        #expect(model.takes.takes.first?.endTimecode != nil && model.cameraStatus?.recording == .standby)
    }

    /// One clock made with `TimelineView` kept the main thread busy for a fifth of the time, although it only changes once per second.
    @Test func clocksTickWithoutKeepingTheWindowBusy() async throws {
        final class Count { var ticks = 0 }
        let count = Count(), start = Date(timeIntervalSinceNow: -3600.3)
        let window = open(Ticker(from: start, every: 0.2) { now in
            let _ = count.ticks += 1
            Text("\(now.timeIntervalSince(start))")
        }, width: 200, height: 40)
        try await Task.sleep(for: .milliseconds(1100))
        #expect((4...16).contains(count.ticks), "\(count.ticks)")
        window.close()
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/R5CRemote").standardizedFileURL
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            #expect(!(try String(contentsOf: file, encoding: .utf8).contains("TimelineView(")), "\(file.lastPathComponent)")
        }
    }

    @Test func aMovieIsNotMeasured() async throws {
        defer { model.select(connection: .none) }
        try await connect(.liveMovie)
        model.toggleMacRecording()
        try await Task.sleep(for: .milliseconds(1200))
        model.toggleMacRecording()
        try await eventually("movie") { model.session.items.first?.kind == .movie }
        model.spot = CGPoint(x: 0.5, y: 0.5)
        try await eventually("spot") { model.spotReading != nil }
        let movie = try #require(model.session.items.first), count = model.session.items.count
        // Stepping to it only shows it, a double-click plays.
        model.show(movie)
        try await eventually("shown") { model.isShowingMovie }
        #expect(model.player?.rate == 0 && model.spotReading == nil && model.scopes == nil && !model.canGrabStill && !model.isAvailable(.still) && !model.isAvailable(.spot))
        model.grabStill()
        model.spot = CGPoint(x: 0.2, y: 0.2)
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.session.items.count == count && model.referenceName == nil && model.spotReading == nil)
        model.show(movie, isExplicit: true)
        try await eventually("playing") { (model.player?.rate ?? 0) > 0 }
        model.showLive()
        try await eventually("measured again") { model.spotReading != nil && model.scopes != nil }
    }

    // MARK: - Many photos

    @Test func starsAreTheSameWithoutSortingAgain() {
        var series = model.session.begin(.burst)
        for index in 0..<60 {
            if index % 9 == 0 { series = model.session.begin(.burst) }
            let shot = index % 4 == 1 ? model.session.items.first?.shot : nil
            _ = model.session.add(.photo, name: "IMG_\(index).\(shot == nil ? "CR3" : "JPG")", detail: "", shot: shot, series: index % 5 == 0 ? nil : series, state: .onCard)
        }
        let ids = model.session.groups.flatMap(\.shots).map(\.id)
        for (round, marked) in [Set(ids.prefix(1)), Set(ids.filter { $0.uuidString.first?.isNumber == true }), Set(ids)].enumerated() {
            model.rate(marked, round + 2)
            let quick = (model.session.groups, model.session.sections)
            // Another filter and back builds the list from the beginning.
            model.session.filter = .stars(5)
            _ = model.session.groups
            model.session.filter = .all
            #expect(quick.0 == model.session.groups && quick.1 == model.session.sections, "round \(round)")
        }
        // With a filter, a star does change what is shown.
        model.session.filter = .stars(5)
        #expect(model.session.groups.isEmpty)
        model.rate([ids[0]], 5)
        #expect(model.session.groups.flatMap(\.shots).map(\.id) == [ids[0]])
        model.session.filter = .all
    }

    // MARK: - Finding the way

    @Test func openedFoldersAreSeen() {
        model.showPhotos()
        #expect(!model.showsHome && model.workflow == .review && model.workspace == .grid)
        model.begin(.scene)
        (model.workspace, model.showsFilmstrip) = (.viewer, false)
        model.showPhotos()
        #expect(model.workflow == .scene && model.workspace == .grid)
        (model.workspace, model.showsFilmstrip) = (.viewer, true)
        model.showPhotos()
        #expect(model.workspace == .viewer)
    }

    @Test func theSameHelpCanBeAskedForTwice() {
        let first = model.helpRequest
        model.helpTopic = .liveView
        model.helpTopic = .liveView
        #expect(model.helpRequest == first + 2)
    }

    @Test func theSearchKnowsTheMenus() async throws {
        defer { model.select(connection: .none) }
        try await connect(.studio)
        let items = model.paletteItems { _ in }
        for word in ["delete", "rotate", "disconnect", "reload", "suggested", "develop as film", "save positive", "updates", "stop series", "compare", "tools"] { #expect(items.contains { $0.rank(word) != nil }, "\(word)") }
        try #require(items.first { $0.title == "Disconnect" }).run()
        try await eventually("off") { model.info == nil && model.connection == .none }
    }

    @Test func theCleanOutputTurnsFilmAroundToo() {
        model.begin(.film)
        model.film.settings.roll.isMirrored = true
        #expect(model.isLiveMirrored && model.isPictureMirrored)
        model.viewer.mirrored = true
        #expect(!model.isLiveMirrored && !model.isPictureMirrored)
        model.begin(.studio)
        #expect(model.isLiveMirrored && model.isPictureMirrored)
    }

    @Test func theLastFrameIsReadyWithoutTheOverlay() async throws {
        defer { model.select(connection: .none) }
        try await connect(.stopMotion)
        model.capture()
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.hasOverlay }
        model.showsOverlay = false
        model.rate([try #require(model.session.items.first?.shot)], -1)
        // The only frame was rejected, so there is no last one, although nobody sees the overlay.
        try await eventually("gone") { !model.hasOverlay }
    }
}
}
