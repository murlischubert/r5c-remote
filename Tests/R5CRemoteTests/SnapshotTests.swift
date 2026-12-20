import AppKit
import CameraCore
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
    let model = try AppModel(defaults: temporaryDefaults())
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
    model.options.peaking = false
    model.bottomPanel = .browser
    model.tool = .automation
    model.bracketPlan = BracketPlan(frameCount: 7, step: 1)
    model.startBracket()
    try await eventually("bracket copied") { model.session.items.count == 7 && model.session.items.allSatisfy { $0.url != nil } && model.isIdle }
    model.show(model.session.items[2])
    try await eventually("photo shown") { model.viewing != .live }
    try await save("browser")
    model.showLive()
    model.bottomPanel = .scopes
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
    try await save("small")

    for (name, view) in [("guide-video", AnyView(ModeGuide(target: .video, model: model))), ("guide-photo", AnyView(ModeGuide(target: .photo, model: model))), ("network", AnyView(NetworkSheet(model: model)))] {
        try await panel(view).write(to: folder.appending(path: name + ".png"))
    }
    for (name, tool) in [("tool-cinema", AnyView(CinemaPanel(model: model))), ] {
        try await panel(AnyView(VStack(spacing: 0) { tool }.frame(width: 272).background(Theme.panel).preferredColorScheme(.dark))).write(to: folder.appending(path: name + ".png"))
    }
}

/// A view on its own, in its natural size.
@MainActor
private func panel(_ view: AnyView) async throws -> Data {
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
private func picture(of host: NSView, renderer: MonitorRenderer) throws -> Data {
    func find(_ view: NSView) -> MonitorMTKView? { view as? MonitorMTKView ?? view.subviews.lazy.compactMap(find).first }
    let root = try #require(host.superview), monitor = try #require(find(host))
    root.layoutSubtreeIfNeeded()
    let interface = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
    root.cacheDisplay(in: root.bounds, to: interface)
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
