// Draws the app icon. Usage: swift scripts/make-icon.swift <icon.iconset folder> <web icon.png>
import AppKit

func draw(_ pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let unit = Double(pixels) / 1024
    context.scaleBy(x: unit, y: unit)
    context.saveGState()
    context.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
    context.clip()
    let colors = [CGColor(gray: 0.25, alpha: 1), CGColor(gray: 0.09, alpha: 1)] as CFArray
    context.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors, locations: [0, 1])!, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    context.restoreGState()

    let center = CGPoint(x: 512, y: 512), outer = 280.0, inner = 128.0
    func corner(_ i: Int) -> CGPoint {
        let angle = Double(i) * .pi / 3 + .pi / 12
        return CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner)
    }
    context.setFillColor(red: 0.96, green: 0.62, blue: 0.18, alpha: 1)
    context.addLines(between: (0..<6).map(corner))
    context.fillPath()
    context.setStrokeColor(gray: 0.9, alpha: 1)
    context.setLineWidth(30)
    context.setLineCap(.round)
    context.strokeEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
    for i in 0..<6 {
        // Extend each side of the hexagon until it meets the ring.
        let a = corner(i), b = corner(i + 1), dx = (b.x - a.x) / inner, dy = (b.y - a.y) / inner
        let px = a.x - center.x, py = a.y - center.y, p = px * dx + py * dy
        let reach = -p + (p * p - (px * px + py * py - outer * outer)).squareRoot()
        context.move(to: a)
        context.addLine(to: CGPoint(x: a.x + dx * reach, y: a.y + dy * reach))
    }
    context.strokePath()
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appending(path: "icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appending(path: "icon_\(size)x\(size)@2x.png"))
}
try draw(256).write(to: URL(filePath: CommandLine.arguments[2]))
