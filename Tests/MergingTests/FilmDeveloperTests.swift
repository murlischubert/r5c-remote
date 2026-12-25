import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import CameraCore
@testable import FilmScan
@testable import Merging

/// A colorful scene on Portra 400, photographed as a 16 bit linear-light TIFF. Returns the scene as it should look, for comparison.
private func negative(in folder: URL, width: Int = 600, height: Int = 400) throws -> (url: URL, image: FilmImage) {
    let film = FilmStock.find("Kodak Portra 400", kind: .colorNegative), table = SIMD3<Double>(0.8, 0.85, 0.8)
    var words = [UInt16](repeating: 65535, count: width * height * 4), pixels: [SIMD3<Float>] = []
    for y in 0..<height { for x in 0..<width {
        // Bright at the top left, with one red corner, so that turns and mirroring show.
        let light = 0.6 * exp2(-4 * Double(x) / Double(width) - 1.5 * Double(y) / Double(height)), isRed = x > width * 3 / 4 && y < height / 4
        let scene = isRed ? SIMD3(light * 2, light * 0.5, light * 0.5) : SIMD3(repeating: light)
        let through = SIMD3<Double>((0..<3).map { table[$0] * pow(10, -film.layers[$0].density(log10(scene[$0]) - 1.2)) })
        for c in 0..<3 { words[(y * width + x) * 4 + c] = UInt16(through[c] * 65535) }
        pixels.append(SIMD3<Float>(through))
    } }
    let url = folder.appending(path: "NEG_0001.tif"), data = words.withUnsafeBytes { Data($0) }
    let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8, space: CGColorSpace(name: CGColorSpace.linearITUR_2020)!,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue), provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 8.0]] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return (url, FilmImage(width: width, height: height, pixels: pixels))
}

private func recipe() -> FilmRecipe {
    let film = FilmStock.find("Kodak Portra 400", kind: .colorNegative)
    var result = FilmRecipe(kind: .colorNegative, stock: film.id)
    result.base = zip([0.8, 0.85, 0.8], film.layers).map { $0 * pow(10, -$1.base) }
    result.analysis = FilmAnalysis(black: -3.2, white: -1.2)
    return result
}

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "r5c-film-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Largest and average difference in code values from 0 to 255.
private func difference(_ a: PixelFrame, _ b: PixelFrame, margin: Int = 3) -> (most: Int, mean: Double) {
    var most = 0, sum = 0, count = 0
    for y in margin..<a.height - margin { for x in margin..<a.width - margin { for c in 0..<3 {
        let i = (y * a.width + x) * 4 + c, d = abs(Int(a.bgra[i]) - Int(b.bgra[i]))
        (most, sum, count) = (max(most, d), sum + d, count + 1)
    } } }
    return (most, Double(sum) / Double(count))
}

@Test func filmIsReadInProportionToTheLight() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (url, truth) = try negative(in: folder), read = try FilmDeveloper().load(url, maxPixelSize: 4000)
    #expect(read.width == 600 && read.height == 400)
    for i in stride(from: 0, to: truth.pixels.count, by: 997) { for c in 0..<3 { #expect(abs(read.pixels[i][c] - truth.pixels[i][c]) < 0.002, "\(i): \(read.pixels[i]) instead of \(truth.pixels[i])") } }
    #expect(try FilmDeveloper().load(url, maxPixelSize: 300).width == 300)
}

@Test(arguments: [FilmExport(format: .tiff), FilmExport(format: .jpeg), FilmExport(format: .tiff, space: .displayP3), FilmExport(format: .tiff, space: .adobeRGB)])
func savedPictureLooksLikeTheViewer(settings: FilmExport) throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (url, _) = try negative(in: folder), developer = FilmDeveloper(), output = folder.appending(path: "out.\(settings.format.fileExtension)"), before = try Data(contentsOf: url)
    for (frame, mirrored) in [(FilmFrame.full, false), (FilmFrame(x: 0.1, y: 0.2, width: 0.7, height: 0.5), true), (FilmFrame(x: 0.1, y: 0.1, width: 0.8, height: 0.8, angle: 3), false)] {
        var recipe = recipe()
        (recipe.frame, recipe.isMirrored) = (frame, mirrored)
        try developer.develop(url, recipe, to: output, settings)
        let shown = try developer.load(url, maxPixelSize: 4000).framed(frame, mirrored: mirrored).developed(FilmModel(recipe)), saved = try #require(PixelFrame.load(output, maxPixelSize: 4000))
        #expect(saved.width == shown.width && saved.height == shown.height)
        let apart = difference(shown, saved)
        // The edge of the red corner is interpolated a little differently.
        #expect(apart.mean < (settings.format == .jpeg ? 1.5 : 1), "\(settings) \(frame) \(apart)")
        if frame.angle == 0, settings.format == .tiff { #expect(apart.most <= 6, "\(settings) \(apart)") }
    }
    let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil)), properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyDepth] as? Int == (settings.format == .tiff ? 16 : 8))
    #expect((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifFNumber] as? Double == 8)
    #expect(try Data(contentsOf: url) == before)
}

@Test func developedNegativeShowsTheScene() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (url, _) = try negative(in: folder), picture = try FilmDeveloper().load(url, maxPixelSize: 4000).developed(FilmModel(recipe()))
    func color(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) { let i = (y * picture.width + x) * 4; return (Int(picture.bgra[i + 2]), Int(picture.bgra[i + 1]), Int(picture.bgra[i])) }
    let bright = color(20, 20), dark = color(400, 380), red = color(560, 40)
    #expect(bright.g > dark.g + 60)
    for gray in [bright, dark] { #expect(max(gray.r, gray.g, gray.b) - min(gray.r, gray.g, gray.b) <= 4, "\(gray)") }
    #expect(red.r > red.g + 50 && red.r > red.b + 50, "\(red)")
}

@Test func sharpeningKeepsTheSize() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (url, _) = try negative(in: folder), output = folder.appending(path: "sharp.tif")
    try FilmDeveloper().develop(url, recipe(), to: output, FilmExport(format: .tiff, sharpening: 60))
    let saved = try #require(PixelFrame.load(output, maxPixelSize: 4000)), plain = try FilmDeveloper().load(url, maxPixelSize: 4000).developed(FilmModel(recipe()))
    #expect(saved.width == 600 && saved.height == 400 && difference(saved, plain).mean < 3)
}

/// A small RAW file with known sensor values: steps of one stop from left to right, the same for all three colors.
private func rawSteps(in folder: URL) throws -> URL {
    let width = 512, height = 384, white = 15000.0
    var file = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0]), extra = Data(), entries: [(tag: UInt16, type: UInt16, count: UInt32, value: Data)] = []
    func little<Value: FixedWidthInteger>(_ values: [Value]) -> Data { values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } } }
    func add(_ tag: UInt16, _ type: UInt16, _ count: Int, _ value: Data) { entries.append((tag, type, UInt32(count), value)) }
    func short(_ tag: UInt16, _ values: UInt16...) { add(tag, 3, values.count, little(values)) }
    func long(_ tag: UInt16, _ value: Int) { add(tag, 4, 1, little([UInt32(value)])) }
    long(254, 0); long(256, width); long(257, height); short(258, 16); short(259, 1); short(262, 32803)
    add(271, 2, 5, Data("Test\0".utf8)); add(272, 2, 5, Data("Test\0".utf8))
    long(273, 0); short(274, 1); short(277, 1); long(278, height); long(279, width * height * 2); short(284, 1)
    short(33421, 2, 2); add(33422, 1, 4, Data([0, 1, 1, 2])); add(50706, 1, 4, Data([1, 4, 0, 0])); add(50708, 2, 5, Data("Test\0".utf8))
    short(50714, 0); long(50717, 16383)
    // Camera colors are those of linear sRGB, seen from XYZ in daylight.
    add(50721, 10, 9, little([32405, -15371, -4985, -9693, 18760, 416, 556, -2040, 10572].flatMap { [Int32($0), 10000] }))
    add(50728, 5, 3, little([UInt32](repeating: 1, count: 6))); short(50778, 21)
    let start = 8 + 2 + entries.count * 12 + 4
    file.append(little([UInt16(entries.count)]))
    var table = Data()
    let dataSize = entries.reduce(0) { $0 + ($1.value.count > 4 ? $1.value.count + $1.value.count % 2 : 0) }
    for entry in entries {
        table.append(little([entry.tag, entry.type]) + little([entry.count]))
        if entry.tag == 273 { table.append(little([UInt32(start + dataSize)])) } else if entry.value.count > 4 {
            table.append(little([UInt32(start + extra.count)]))
            extra.append(entry.value + Data(count: entry.value.count % 2))
        } else { table.append(entry.value + Data(count: 4 - entry.value.count)) }
    }
    file.append(table + little([UInt32(0)]) + extra)
    file.append(little((0..<width * height).map { UInt16(white * exp2(-Double($0 % width / 64))) }))
    let url = folder.appending(path: "RAW_0001.dng")
    try file.write(to: url)
    return url
}

/// Any tone curve of the RAW converter would bend the densities of the film, and with them its colors.
@Test func rawFilesAreReadInProportionToTheLight() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = try FilmDeveloper().load(try rawSteps(in: folder), maxPixelSize: 4000)
    #expect(image.width > 480 && image.height > 350)
    // The converter may trim a few pixels at the edges, so measure in the middle of each step.
    let steps = (0..<8).map { step in image.average(x: (Double(step) + 0.5) / 8, y: 0.5) }
    for step in 0..<7 { for c in 0..<3 {
        let stops = log2(Double(steps[step][c] / steps[step + 1][c]))
        #expect(abs(stops - 1) < 0.01, "step \(step), channel \(c): \(stops) stops")
    } }
    // Bright film stays below the limit instead of being pressed against it.
    #expect(steps[0].max() < 1.6 && steps[0].min() > 0.3)
}
