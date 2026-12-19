// Draws the window background of the disk image. Usage: swift scripts/make-dmg-background.swift <background.tiff>
import AppKit

// Medium grey: Finder writes the file names in black or white, depending on the appearance of the Mac.
// Higher than the window, in case the title bar is lower on another macOS version.
let size = NSSize(width: 640, height: 512)

func draw(scale: Int) -> NSBitmapImageRep {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    image.size = size
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    NSGradient(starting: NSColor(white: 0.56, alpha: 1), ending: NSColor(white: 0.48, alpha: 1))!.draw(in: NSRect(origin: .zero, size: size), angle: -90)

    let arrow = NSBezierPath()
    arrow.lineWidth = 7
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 272, y: 362))
    arrow.line(to: NSPoint(x: 366, y: 362))
    arrow.move(to: NSPoint(x: 342, y: 386))
    arrow.line(to: NSPoint(x: 366, y: 362))
    arrow.line(to: NSPoint(x: 342, y: 338))
    NSColor(red: 1, green: 0.74, blue: 0.32, alpha: 1).setStroke()
    arrow.stroke()

    func write(_ text: String, size points: Double, weight: NSFont.Weight, y: Double) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        (text as NSString).draw(in: NSRect(x: 0, y: y, width: size.width, height: points * 1.5),
                                withAttributes: [.font: NSFont.systemFont(ofSize: points, weight: weight), .foregroundColor: NSColor.white, .paragraphStyle: style])
    }
    write("Drag R5C Remote into Applications", size: 20, weight: .semibold, y: 457)
    write("First start: System Settings › Privacy & Security › Open Anyway", size: 12.5, weight: .medium, y: 85)
    return image
}

try NSBitmapImageRep.representationOfImageReps(in: [draw(scale: 1), draw(scale: 2)], using: .tiff, properties: [:])!
    .write(to: URL(filePath: CommandLine.arguments[1]))
