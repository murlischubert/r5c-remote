import CameraCore
import Metal
import Monitoring
import Testing
@testable import R5CRemote

/// Draws into a square target and returns the BGRA value at a point.
@MainActor
private func draw(_ renderer: MonitorRenderer, look: ViewLook = ViewLook()) throws -> (Int, Int) -> [UInt8] {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 160, height: 160, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    let commands = try #require(renderer.encode(pass, viewSize: CGSize(width: 80, height: 80), backingScale: 2, look: look))
    commands.commit()
    commands.waitUntilCompleted()
    let bytes = PixelFrame(target).bgra
    return { x, y in Array(bytes[(y * 160 + x) * 4 ..< (y * 160 + x) * 4 + 4]) }
}

private let red: [UInt8] = [0, 0, 255, 255], blue: [UInt8] = [255, 0, 0, 255], green: [UInt8] = [0, 255, 0, 255], black: [UInt8] = [0, 0, 0, 255]

private func picture(_ color: (Int, Int) -> [UInt8]) -> PixelFrame {
    PixelFrame(width: 160, height: 90, bgra: (0..<90).flatMap { y in (0..<160).flatMap { x in color(x, y) } })
}

@MainActor
@Test func pictureIsUprightAndLetterboxed() throws {
    let processor = try MonitorProcessor(), renderer = try MonitorRenderer(processor: processor)
    let frame = try VideoFrame(picture { _, y in y < 45 ? red : blue })
    renderer.show(monitor: try processor.process(frame, options: AnalysisOptions()).texture)
    let pixel = try draw(renderer)
    #expect(pixel(80, 10) == black && pixel(80, 150) == black)
    #expect(pixel(80, 50) == red && pixel(80, 110) == blue)
}

@MainActor
@Test func pictureCanBeMirroredAndTurned() throws {
    let processor = try MonitorProcessor(), renderer = try MonitorRenderer(processor: processor)
    let frame = try VideoFrame(picture { x, y in x < 80 ? (y < 45 ? red : green) : blue })
    renderer.show(monitor: try processor.process(frame, options: AnalysisOptions()).texture)
    #expect(try draw(renderer, look: ViewLook(settings: ViewerSettings(mirrored: true)))(120, 50) == red)
    #expect(try draw(renderer, look: ViewLook(settings: ViewerSettings(upsideDown: true)))(40, 110) == red)
}

@MainActor
@Test func overlaysShineThroughAndStayInPlace() throws {
    let processor = try MonitorProcessor(), renderer = try MonitorRenderer(processor: processor)
    renderer.show(monitor: try processor.process(VideoFrame(picture { _, _ in blue }), options: AnalysisOptions()).texture)
    // The left half is transparent, the right half is red.
    renderer.setOverlay(try picture { x, _ in x < 80 ? [0, 0, 0, 0] : red }.makeTexture(device: renderer.device))
    let half = try draw(renderer, look: ViewLook(overlay: 0.5))
    #expect(half(40, 80) == blue)
    let mixed = half(120, 80)
    #expect(abs(Int(mixed[0]) - 128) <= 1 && mixed[1] == 0 && abs(Int(mixed[2]) - 128) <= 1)
    #expect(try draw(renderer, look: ViewLook(overlay: 1))(120, 80) == red && draw(renderer)(120, 80) == blue)
    // A photo of another shape gets the width of the live picture, so the same things are in the same place. An upright one is fitted in.
    let wide = CGRect(x: 0, y: 17.5, width: 80, height: 45)
    let photo = try PixelFrame(width: 6, height: 4, bgra: Array(repeating: red, count: 24).flatMap(\.self)).makeTexture(device: renderer.device)
    let upright = try PixelFrame(width: 4, height: 6, bgra: Array(repeating: red, count: 24).flatMap(\.self)).makeTexture(device: renderer.device)
    let cover = MonitorRenderer.cover(photo, over: wide)
    #expect(cover.width == 80 && abs(cover.midY - 40) < 1e-9 && abs(cover.height - 80 / 1.5) < 1e-9)
    #expect(MonitorRenderer.cover(upright, over: wide).height <= 45.001)
}

@MainActor
@Test func referenceCoversTheLeftPart() throws {
    let processor = try MonitorProcessor(), renderer = try MonitorRenderer(processor: processor)
    renderer.show(monitor: try processor.process(VideoFrame(picture { _, _ in blue }), options: AnalysisOptions()).texture)
    renderer.setReference(try picture { _, _ in green }.makeTexture(device: renderer.device))
    let pixel = try draw(renderer, look: ViewLook(wipe: 0.25))
    #expect(pixel(20, 80) == green && pixel(60, 80) == blue)
    #expect(try draw(renderer, look: ViewLook(wipe: 0))(20, 80) == blue)
    #expect(try draw(renderer)(20, 80) == blue)
}
