import CoreGraphics
import Testing
@testable import R5CRemote

private let hd = CGSize(width: 1920, height: 1080)

@Test func fitKeepsAspectRatio() {
    let settings = ViewerSettings()
    #expect(settings.imageRect(image: hd, view: CGSize(width: 960, height: 960), backingScale: 2, pan: .zero) == CGRect(x: 0, y: 210, width: 960, height: 540))
    #expect(settings.imageRect(image: hd, view: CGSize(width: 1920, height: 540), backingScale: 2, pan: .zero) == CGRect(x: 480, y: 0, width: 960, height: 540))
}

@Test func desqueezeWidensThePicture() {
    let settings = ViewerSettings(desqueeze: 2)
    #expect(settings.imageRect(image: hd, view: CGSize(width: 1920, height: 1080), backingScale: 1, pan: .zero) == CGRect(x: 0, y: 270, width: 1920, height: 540))
}

@Test func oneToOneUsesDevicePixelsAndLimitsPan() {
    let settings = ViewerSettings(zoom: .full), view = CGSize(width: 400, height: 400)
    #expect(settings.imageRect(image: hd, view: view, backingScale: 2, pan: .zero) == CGRect(x: -280, y: -70, width: 960, height: 540))
    let panned = settings.imageRect(image: hd, view: view, backingScale: 2, pan: CGSize(width: 5000, height: -5000))
    #expect(panned.minX == 0)
    #expect(panned.maxY == 400)
}

@Test func guidesFitInsideThePicture() throws {
    let picture = CGRect(x: 0, y: 100, width: 1600, height: 900)
    let wide = try #require(ViewerSettings(guide: .scope).guideRect(in: picture))
    #expect(wide.width == 1600)
    #expect(abs(wide.width / wide.height - 2.39) < 0.001)
    let tall = try #require(ViewerSettings(guide: .vertical).guideRect(in: picture))
    #expect(tall.height == 900)
    #expect(tall.midX == picture.midX)
    #expect(ViewerSettings().guideRect(in: picture) == nil)
}
