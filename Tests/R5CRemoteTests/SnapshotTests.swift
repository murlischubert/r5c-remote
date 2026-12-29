import AppKit
import CameraCore
import FilmScan
import Merging
import MetalKit
import SwiftUI
import Testing
@testable import R5CRemote

/// Renders the window to PNG files for review and documentation:
/// R5C_SNAPSHOT=/some/folder swift test --filter snapshots
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_SNAPSHOT"] != nil))
func snapshots() async throws {
    _ = NSApplication.shared
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["R5C_SNAPSHOT"]))
    let defaults = try temporaryDefaults(), root = URL(filePath: try #require(defaults.string(forKey: "folder"))).deletingLastPathComponent().appending(path: "R5C Remote", directoryHint: .isDirectory)
    defaults.set(root.path(percentEncoded: false), forKey: "folder")
    let model = try AppModel(defaults: defaults)
    model.begin(.everything)
    let host = NSHostingView(rootView: ContentView(model: model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    // The monitor picture is drawn underneath, so nothing may cover it.
    window.isOpaque = false
    window.backgroundColor = .clear
    window.titleVisibility = .hidden
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }

    func save(_ name: String) async throws {
        // Let SwiftUI apply the last change and the scopes catch up.
        try await Task.sleep(for: .milliseconds(400))
        try picture(of: host, renderer: model.renderer).write(to: folder.appending(path: name + ".png"))
    }

    try await save("start")
    model.select(connection: .simulatedPhoto)
    try await eventually("photo") { model.info?.mode == .photo && model.scopes != nil }
    for _ in 0..<3 { model.driveFocus(.far, .medium) }
    model.options.peaking = true
    try await save("photo")
    // The note about a new version, for checking its look; it is no picture for the project page.
    defaults.set(true, forKey: "checksForUpdates")
    model.runningVersion = AppVersion("0.6.1")
    model.fetchLatestVersion = { AppVersion("0.7.0")! }
    model.checkForUpdates(manually: false)
    try await eventually("note") { model.availableUpdate != nil }
    try await save("update")
    model.skip(try #require(model.availableUpdate))
    // Filming in PHOTO: the live view recorded on the Mac.
    model.begin(.liveMovie)
    model.openStep = .shoot
    model.toggleMacRecording()
    try await eventually("recording on the Mac") { model.isRecordingOnMac }
    try await Task.sleep(for: .seconds(1))
    try await save("maclive")
    model.toggleMacRecording()
    try await eventually("saved") { !model.isRecordingOnMac && model.session.items.first?.kind == .movie }
    model.begin(.everything)
    model.options.peaking = false
    model.showsScopes = false
    // Switches are drawn with the state they had when they appeared.
    (model.plan.mergesExposures, model.plan.mergesFocus) = (true, true)
    model.tool = .shooting

    // A single photo, then an exposure bracket that is merged.
    model.capture()
    try await eventually("captured") { model.isIdle && model.session.items.first?.url != nil }
    model.plan.bracketFrames = 7
    model.plan.bracketThirds = 3
    model.startBracket()
    try await eventually("bracket merged") { model.session.items.first?.kind == .merged && model.isIdle && model.waitingCopies == 0 }
    model.show(model.session.items[0])
    try await eventually("result shown") { model.viewing != .live }
    try await save("bracket")
    model.workspace = .series
    try await save("series")

    // A focus bracket over a marked range.
    model.workspace = .viewer
    model.showLive()
    for (name, value) in [(SettingKey.aperture, "2.8"), (.iso, "200")] { model.set(try #require(model.setting(name)), to: value) }
    try await eventually("set") { model.setting(.iso)?.value == "200" && model.setting(.aperture)?.value == "2.8" && model.status.contains(":") }
    func drive(_ count: Int) async throws {
        let goal = model.focusMarks.position + count
        for _ in 0..<abs(count) { model.driveFocus(count > 0 ? .far : .near, .small) }
        try await eventually("focus moved") { model.focusMarks.position == goal }
    }
    // The medium moves from before do not count, so this is the distance of the front spheres.
    try await drive(-16)
    model.markFocus(.near)
    try await drive(18)
    model.markFocus(.far)
    model.plan.focusFrames = 10
    model.plan.settleSeconds = 0
    model.startFocusStack()
    try await eventually("stack merged") { model.session.items.first?.kind == .merged && model.isIdle && model.waitingCopies == 0 && model.session.items.first?.detail.hasPrefix("Focus") == true }
    let stack = try #require(model.session.items.first)
    model.show(stack)
    try await eventually("stack shown") { model.viewing == .item(stack.id) }
    try await save("focus")

    // A burst, some ratings, and the contact sheet.
    model.plan.burstMode = "Super high speed continuous shooting"
    model.beginBurst()
    try await eventually("burst") { model.burstCount >= 8 }
    model.endBurst()
    try await eventually("burst copied") { model.isIdle && model.status.hasPrefix("Burst finished") && model.waitingCopies == 0 }
    for (index, shot) in model.session.groups.flatMap(\.shots).enumerated() { model.session.rate(shot: shot.id, [0, 3, 0, 4, 0, 0, 2, 0, 5, 0, -1][index % 11]) }
    // Earlier days, with the same photos.
    model.session.saveRecords()
    let today = try #require(model.session.items.first?.url).deletingLastPathComponent()
    for days in [1, 2, 5, 9, 16] {
        let name = Date(timeIntervalSinceNow: -86_400 * Double(days)).formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()), copy = root.appending(path: name)
        try FileManager.default.copyItem(at: today, to: copy)
        for file in try FileManager.default.contentsOfDirectory(atPath: copy.path).filter({ !$0.hasPrefix(".") }).sorted().suffix(days) { try FileManager.default.removeItem(at: copy.appending(path: file)) }
    }
    model.session.refresh()
    await model.session.opened()
    model.thumbnailWidth = 190
    model.workspace = .grid
    let first = model.session.groups.flatMap(\.shots)
    model.click(first[2])
    model.click(first[4], modifiers: .shift)
    try await save("grid")
    model.workspace = .viewer
    model.showLive()
    for _ in 0..<2 { model.driveFocus(.far, .small) }
    model.set(try #require(model.setting(.aperture)), to: "4")
    model.showsScopes = true
    model.showsFilmstrip = false
    model.grabStill()
    try await eventually("still") { model.referenceName != nil }
    model.set(try #require(model.setting(.iso)), to: "800")
    model.isComparing = true
    model.tool = .look
    try await save("compare")
    model.isComparing = false
    model.select(connection: .simulatedVideo)
    try await eventually("video") { model.info?.mode == .video && model.scopes != nil }
    model.toggleRecording()
    model.tool = .exposure
    model.options.falseColor = true
    try await save("cinema")
    model.options.falseColor = false
    model.tool = .cinema
    model.project.production = "Night Market"
    model.project.frameRate = "24.00"
    model.project.light = .mains50
    model.set(try #require(model.setting(.iso)), to: "1250")
    try await eventually("take running") { model.isRecording && model.setting(.iso)?.value == "1250" && model.status.hasPrefix("ISO") }
    try await save("studio")
    model.project.done = [.format, .picture, .power]
    model.toggleRecording()
    try await eventually("take ended") { !model.isRecording }
    model.tool = .camera
    try await save("video")
    model.tool = .framing
    model.viewer.guide = .scope
    model.viewer.safeAreas = true
    try await save("framing")

    // The smallest window has to hold everything too.
    window.setContentSize(NSSize(width: 1180, height: 700))
    model.tool = .cinema
    model.showsFilmstrip = true
    try await save("small")

    let photoModel = try AppModel(defaults: temporaryDefaults())
    photoModel.select(connection: .simulatedPhoto)
    try await eventually("second model") { photoModel.info != nil }
    photoModel.plan.intervalMovie = true
    let series = try #require(photoModel.session.groups.first(where: { $0.series != nil })?.series ?? model.session.groups.first(where: { $0.series != nil })?.series)
    let request = AppModel.MovieRequest(series: series.id, kind: .focus, photos: 24, settings: MovieSettings(framesPerSecond: 24, format: .prores, size: .uhd, order: .thereAndBack))
    try await panel(AnyView(MovieSheet(model: model, request: request).background(Theme.panel))).write(to: folder.appending(path: "movie-sheet.png"))
    for (name, view) in [("guide-video", AnyView(ModeGuide(target: .video, model: model))), ("guide-photo", AnyView(ModeGuide(target: .photo, model: model))), ("network", AnyView(NetworkSheet(model: model)))] {
        try await panel(view).write(to: folder.appending(path: name + ".png"))
    }
    photoModel.set(try #require(photoModel.setting(.exposureMode)), to: "AV")
    try await eventually("Av") { photoModel.setting(.shutterSpeed)?.isReadOnly == true }
    for (name, tool) in [("tool-cinema", AnyView(CinemaPanel(model: model))), ("tool-shooting", AnyView(ShootingPanel(model: photoModel))), ("tool-camera", AnyView(CameraPanel(model: photoModel)))] {
        try await panel(AnyView(VStack(spacing: 0) { tool }.frame(width: 272).background(Theme.panel).preferredColorScheme(.dark))).write(to: folder.appending(path: name + ".png"))
    }
}

/// The pictures of film scanning: R5C_SNAPSHOT=/some/folder swift test --filter filmPictures
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_SNAPSHOT"] != nil))
func filmPictures() async throws {
    _ = NSApplication.shared
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["R5C_SNAPSHOT"]))
    let defaults = try temporaryDefaults(), root = URL(filePath: try #require(defaults.string(forKey: "folder"))).deletingLastPathComponent().appending(path: "R5C Remote", directoryHint: .isDirectory)
    defaults.set(root.path(percentEncoded: false), forKey: "folder")
    let model = try AppModel(defaults: defaults)
    model.showsHome = false
    let host = NSHostingView(rootView: ContentView(model: model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.isOpaque = false
    window.backgroundColor = .clear
    window.titleVisibility = .hidden
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func save(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(900))
        try picture(of: host, renderer: model.renderer).write(to: folder.appending(path: name + ".png"))
    }

    model.showsScopes = false
    model.film.settings.roll = FilmRecipe(kind: .colorNegative, stock: "Kodak Portra 400")
    model.film.settings.isOn = true
    model.tool = .film
    model.select(connection: .simulatedPhoto)
    try await eventually("live") { model.isLive && model.film.liveAnalysis != nil }
    model.film.showsOriginal = true
    try await save("film-original")
    model.film.showsOriginal = false
    try await save("film-live")
    for (index, stops) in [0, 2, -2, 1, 0].enumerated() {
        model.set(try #require(model.setting(.shutterSpeed)), to: ["1/125", "1/100", "1/160", "1/125", "1/125"][index])
        model.capture()
        try await eventually("photo") { model.isIdle && model.waitingCopies == 0 && model.session.items.count { $0.kind == .photo && $0.url != nil } == index + 1 }
        let shot = model.session.items[0].shot
        model.show(model.session.items[0])
        try await eventually("developed") { model.filmShot == shot && model.filmRecipe.analysis != nil }
        model.changeFilm { $0.exposure = Double(stops) / 3; $0.contrast = 10; if index == 2 { $0.saturation = -100 } }
    }
    model.showsFilmstrip = true
    let shots = model.session.groups.flatMap(\.shots)
    model.click(shots[3])
    try await eventually("shown") { model.filmShot == shots[3].id }
    try await save("film-photo")
    model.film.isFraming = true
    try await save("film-crop")
    model.film.isFraming = false
    model.workspace = .grid
    model.thumbnailWidth = 260
    try await save("film-grid")
    model.workspace = .viewer
    try await panel(AnyView(VStack(spacing: 0) { FilmPanel(model: model) }.frame(width: 272).background(Theme.panel).preferredColorScheme(.dark))).write(to: folder.appending(path: "tool-film.png"))
}

/// A view on its own, in its natural size.
@MainActor
func panel(_ view: AnyView) async throws -> Data {
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))
    let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: image)
    return try #require(image.representation(using: .png, properties: [:]))
}

/// `cacheDisplay` leaves Metal content out, so the monitor picture is drawn underneath at its exact position.
@MainActor
func picture(of host: NSView, renderer: MonitorRenderer) throws -> Data {
    func find(_ view: NSView) -> MonitorMTKView? { view as? MonitorMTKView ?? view.subviews.lazy.compactMap(find).first }
    let root = try #require(host.superview)
    root.layoutSubtreeIfNeeded()
    let interface = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
    root.cacheDisplay(in: root.bounds, to: interface)
    // The grid and the series view come without it.
    guard let monitor = find(host) else { return try #require(interface.representation(using: .png, properties: [:])) }
    let scale = Double(interface.pixelsWide) / root.bounds.width
    var area = monitor.convert(monitor.bounds, to: root)
    if root.isFlipped { area.origin.y = root.bounds.height - area.maxY }

    let width = Int(area.width * scale), height = Int(area.height * scale)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = monitor.clearColor
    let commands = try #require(renderer.encode(pass, viewSize: monitor.bounds.size, backingScale: scale, look: monitor.look))
    commands.commit()
    commands.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    let space = try #require(interface.colorSpace.cgColorSpace)
    let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let canvas = try #require(CGContext(data: nil, width: interface.pixelsWide, height: interface.pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    canvas.draw(image, in: CGRect(x: area.minX * scale, y: area.minY * scale, width: Double(width), height: Double(height)))
    canvas.draw(try #require(interface.cgImage), in: CGRect(x: 0, y: 0, width: interface.pixelsWide, height: interface.pixelsHigh))
    let composed = NSBitmapImageRep(cgImage: try #require(canvas.makeImage()))
    return try #require(composed.representation(using: .png, properties: [:]))
}
