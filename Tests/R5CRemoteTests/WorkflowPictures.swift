import AppKit
import CameraCore
import FilmScan
import SwiftUI
import Testing
@testable import R5CRemote

/// The home page and every workflow with its guide: R5C_SNAPSHOT=/some/folder swift test --filter workflowPictures
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_SNAPSHOT"] != nil))
func workflowPictures() async throws {
    _ = NSApplication.shared
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["R5C_SNAPSHOT"]))
    let defaults = try temporaryDefaults(), root = URL(filePath: try #require(defaults.string(forKey: "folder"))).deletingLastPathComponent().appending(path: "R5C Remote", directoryHint: .isDirectory)
    defaults.set(root.path(percentEncoded: false), forKey: "folder")
    let model = try AppModel(defaults: defaults), host = NSHostingView(rootView: ContentView(model: model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    (window.titlebarAppearsTransparent, window.isOpaque, window.backgroundColor, window.titleVisibility) = (true, false, .clear, .hidden)
    // The pictures show the live view, also in the studio.
    model.session.showsNewPhotos = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func save(_ name: String, wait: Int = 500) async throws {
        try await Task.sleep(for: .milliseconds(wait))
        try picture(of: host, renderer: model.renderer).write(to: folder.appending(path: name + ".png"))
    }
    func begin(_ workflow: Workflow, _ side: CameraMode) async throws {
        model.begin(workflow)
        if model.mode != side { model.select(connection: side == .photo ? .simulatedPhoto : .simulatedVideo) }
        try await eventually("connected") { model.info?.mode == side && model.isLive && model.scopes != nil }
    }
    func set(_ key: SettingKey, _ value: String) async throws {
        model.set(try #require(model.setting(key)), to: value)
        try await eventually("set") { model.setting(key)?.value == value && model.status.contains(":") }
    }

    try await save("home")
    model.begin(.studio)
    try await save("w-connect")
    try await begin(.studio, .photo)
    model.openStep = .settings
    try await save("w-studio-settings")
    model.applyChecks()
    try await eventually("suggestions") { model.status == "All suggestions set" }
    try await set(.aperture, "4")
    try await set(.iso, "400")
    for _ in 0..<4 {
        model.capture()
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.session.items.first?.url != nil }
    }
    (model.overlaySource, model.showsOverlay) = (.lastPhoto, false)
    model.viewer.guide = .portrait
    model.openStep = .frame
    model.spot = CGPoint(x: 0.35, y: 0.42)
    try await save("w-studio-frame")
    model.viewer.guide = .off
    model.spot = nil
    model.openStep = .focus
    model.focusesByClick = true
    model.focus(at: CGPoint(x: 0.36, y: 0.42))
    try await eventually("focused") { model.focusTarget == nil && model.focusFrames.first?.state == .focused }
    try await save("w-studio-focus")
    model.focusesByClick = false
    model.openStep = .choose
    for (index, shot) in model.session.groups.flatMap(\.shots).enumerated() { model.session.rate(shot: shot.id, [4, 0, -1, 5][index]) }
    model.workspace = .grid
    try await save("w-studio-choose")
    model.workspace = .viewer

    try await begin(.action, .photo)
    model.openStep = .settings
    try await save("w-action-settings")
    model.openStep = .shoot
    model.beginBurst()
    try await eventually("burst") { model.burstCount >= 7 }
    try await save("w-action")
    model.endBurst()
    try await eventually("burst copied") { model.isIdle && model.status.hasPrefix("Burst finished") && model.waitingCopies == 0 }

    try await begin(.hdr, .photo)
    model.openStep = .plan
    model.plan.bracketFrames = 5
    model.startPrimary()
    try await eventually("merged") { model.session.items.first?.kind == .merged && model.isIdle }
    model.showLive()
    try await save("w-hdr")

    try await begin(.macro, .photo)
    try await set(.aperture, "5.6")
    for _ in 0..<12 { model.driveFocus(.near, .small) }
    try await eventually("moved") { model.focusMarks.position == -12 }
    model.markFocus(.near)
    for _ in 0..<20 { model.driveFocus(.far, .small) }
    try await eventually("moved") { model.focusMarks.position == 8 }
    model.markFocus(.far)
    model.openStep = .plan
    try await save("w-macro")
    model.plan.stacksInCamera = true
    try await save("w-macro-camera")
    model.plan.stacksInCamera = false

    model.workflowSettings.timeLapse = TimeLapsePlan(eventMinutes: 45, movieSeconds: 10)
    model.workflowSettings.timeLapse.followsLight = true
    try await begin(.timeLapse, .photo)
    model.openStep = .plan
    try await save("w-timelapse-plan")
    model.openStep = .settings
    try await save("w-timelapse-settings")

    try await begin(.night, .photo)
    try await save("w-night")

    try await begin(.stopMotion, .photo)
    model.openStep = .shoot
    for index in 0..<3 {
        model.driveFocus(.near, .medium)
        model.startPrimary()
        try await eventually("frame") { model.isIdle && model.waitingCopies == 0 && model.animationFrames == index + 1 }
    }
    for _ in 0..<4 { model.driveFocus(.near, .medium) }
    try await save("w-stopmotion", wait: 1200)

    model.film.settings.roll = FilmRecipe(kind: .colorNegative, stock: "Kodak Portra 400")
    try await begin(.film, .photo)
    try await eventually("film") { model.film.liveAnalysis != nil }
    model.openStep = .plan
    try await save("w-film", wait: 1200)

    try await begin(.liveMovie, .photo)
    model.openStep = .shoot
    try await save("w-livemovie")

    try await begin(.scene, .video)
    try await eventually("LUT") { model.activeLUT != nil }
    model.openStep = .plan
    try await save("w-scene-plan")
    model.openStep = .settings
    model.project.light = .mains50
    model.project.frameRate = "24.00"
    try await save("w-scene-settings")
    model.openStep = .shoot
    model.toggleRecording()
    try await eventually("recording") { model.isRecording }
    try await save("w-scene-record")
    model.toggleRecording()
    try await eventually("stopped") { !model.isRecording }

    model.project.frameRate = "25.00"
    model.project.light = .steady
    try await begin(.interview, .video)
    model.openStep = .measure
    model.spot = CGPoint(x: 0.33, y: 0.45)
    model.measuring.vectorZoom = 2
    try await save("w-interview", wait: 900)
    model.options.falseColor = true
    model.options.falseColorInStops = true
    model.scopeSettings.scale = .stops
    try await save("w-interview-stops")
    model.options.falseColor = false
    model.spot = nil

    try await begin(.slowMotion, .video)
    model.openStep = .plan
    try await save("w-slowmotion")
    for pace in ShootProject.Pace.allCases.dropFirst() {
        model.project.choose(pace)
        try await save("w-pace-\(pace.rawValue.lowercased().replacing(" ", with: "-"))")
    }
    model.project.choose(.slow)
    model.openStep = .body
    try await save("w-slowmotion-body")
    // The camera is in another mode than the plan.
    await (model.camera as? SimulatedCamera)?.setOnBody(frameRate: 25, curve: .canonLog3, space: .cinemaGamut)
    model.openStep = .shoot
    try await save("w-slowmotion-mismatch", wait: 1200)
    model.project.choose(ShootProject.Pace?.none)

    try await begin(.event, .video)
    model.openStep = .body
    try await save("w-event")

    model.project.picture = .init(curve: .pq, space: .bt2020)
    model.begin(.monitor)
    model.openStep = .measure
    model.scopeSettings.scale = .nits
    model.scopeSettings.showsExtent = true
    model.spot = CGPoint(x: 0.27, y: 0.24)
    try await eventually("PQ") { model.activeLUT?.builtIn?.curve == .pq }
    try await save("w-monitor-pq", wait: 900)
    // The scopes alone are cut out of this one, see scripts/make-screenshots.sh.
    model.bottomHeight = 320
    try await save("w-monitor-scopes", wait: 900)
    model.bottomHeight = 200
    model.project.picture = .init(curve: .hlg, space: .bt2020)
    model.measuring.vectorZoom = 1
    try await save("w-monitor-hlg", wait: 900)
    model.spot = nil
    model.scopeSettings.scale = .percent
    model.project.picture = .init(curve: .canonLog3, space: .cinemaGamut)

    model.begin(.review)
    try await save("w-review")
    model.begin(.everything)
    model.workspace = .viewer
    try await save("w-everything")
    try await begin(.everything, .photo)
    model.tool = .session
    model.session.naming = FileNaming(template: .dateNameNumber, name: "Smith")
    let second = root.deletingLastPathComponent().appending(path: "Backup Drive/Photos", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    model.useSecondFolder(second)
    for _ in 0..<2 {
        model.capture()
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 }
    }
    try await eventually("second copies") { model.secondCopies.waiting.isEmpty }
    try await save("w-session")
    model.useSecondFolder(nil)
    model.session.naming = FileNaming()
    try await begin(.everything, .video)
    model.tool = .cinema
    model.showsPalette = true
    try await save("w-palette")
    model.showsPalette = false
    model.goHome()
    try await save("home-connected")
    window.setContentSize(NSSize(width: 1180, height: 700))
    try await save("home-small")
    model.begin(.interview)
    try await save("w-small")
}
