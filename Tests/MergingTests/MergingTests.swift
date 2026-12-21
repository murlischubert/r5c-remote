import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CameraCore
@testable import Merging

// MARK: - Helpers

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "r5c-merging-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Photos of the simulator's studio set, saved like the camera would.
private func photos(_ looks: [(look: StudioScene.Look, seconds: Double)], in folder: URL, width: Int = 960, height: Int = 640) throws -> [URL] {
    let scene = StudioScene(width: width, height: height)
    return try looks.enumerated().map { index, shot in
        let url = folder.appending(path: "IMG_\(index).png")
        try scene.frame(shot.look).write(to: url, as: .png, properties: [kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifExposureTime: shot.seconds, kCGImagePropertyExifFNumber: Double(shot.look.aperture), kCGImagePropertyExifISOSpeedRatings: [Int(shot.look.iso)],
        ]])
        return url
    }
}

/// Average difference between neighbouring pixels inside a region, as a measure of sharpness.
private func detail(_ frame: PixelFrame, x: Range<Double>, y: Range<Double>) -> Double {
    var sum = 0, count = 0
    for row in Int(Double(frame.height) * y.lowerBound)..<Int(Double(frame.height) * y.upperBound) {
        for column in Int(Double(frame.width) * x.lowerBound)..<Int(Double(frame.width) * x.upperBound) {
            let i = (row * frame.width + column) * 4 + 1
            sum += abs(Int(frame.bgra[i + 4]) - Int(frame.bgra[i]))
            count += 1
        }
    }
    return Double(sum) / Double(count)
}

private func share(_ frame: PixelFrame, _ matches: (UInt8) -> Bool) -> Double {
    Double(stride(from: 1, to: frame.bgra.count, by: 4).count { matches(frame.bgra[$0]) }) / Double(frame.width * frame.height)
}

/// Root mean square difference in code values from 0 to 255.
private func difference(_ a: PixelFrame, _ b: PixelFrame, margin: Int = 0) -> Double {
    var sum = 0.0, count = 0
    for y in margin..<a.height - margin { for x in margin..<a.width - margin {
        let i = (y * a.width + x) * 4 + 1, d = Double(a.bgra[i]) - Double(b.bgra[i])
        sum += d * d
        count += 1
    } }
    return (sum / Double(count)).squareRoot()
}

private func load(_ url: URL) throws -> PixelFrame { try #require(PixelFrame.load(url, maxPixelSize: 8000)) }

private let chart = (x: 0.53..<0.66, y: 0.34..<0.54)

// MARK: - Finding movements

private func texture(_ width: Int, _ height: Int, _ motion: Similarity = Similarity(), gain: Float = 1) -> GrayImage {
    let side = Double(max(width, height))
    var pixels = [Float](repeating: 0, count: width * height)
    for y in 0..<height { for x in 0..<width {
        let p = motion((Double(x) - Double(width - 1) / 2) / side, (Double(y) - Double(height - 1) / 2) / side)
        var value = 0.5
        for (fx, fy, phase) in [(31.0, 7.0, 0.3), (-11.0, 23.0, 1.1), (53.0, 41.0, 2.0), (5.0, -3.0, 0.7), (-67.0, 19.0, 2.9)] { value += 0.08 * sin(2 * .pi * (fx * p.x + fy * p.y) + phase) }
        pixels[y * width + x] = Float(value) * gain
    } }
    return GrayImage(width: width, height: height, pixels: pixels)
}

@Test(arguments: [Similarity(x: 0.004, y: -0.003), Similarity(a: 1.03, b: 0, x: 0.002, y: 0.001), Similarity(a: 0.97 * cos(0.01), b: 0.97 * sin(0.01), x: -0.006, y: 0.008)])
func movementsAreFound(truth: Similarity) throws {
    // `moving` shows at `truth(p)` what the reference shows at `p`.
    let reference = texture(900, 600), moving = texture(900, 600, truth.inverse, gain: 0.6)
    let found = try #require(Registration.similarity(of: moving, to: reference))
    #expect(found.after(truth.inverse).largestShift(width: 900, height: 600) < 0.1)
}

@Test func similaritiesCombine() {
    let first = Similarity(a: 1.02, b: 0.03, x: 0.1, y: -0.2), second = Similarity(a: 0.9, b: -0.1, x: 0.05, y: 0.3)
    let p = first(0.3, -0.4), q = second(p.x, p.y), combined = second.after(first)(0.3, -0.4)
    #expect(abs(q.x - combined.x) < 1e-12 && abs(q.y - combined.y) < 1e-12)
    #expect(first.after(first.inverse).largestShift(width: 1000, height: 1000) < 1e-9)
}

@Test func unrelatedPicturesAreNotForcedTogether() {
    var noise = SystemRandomNumberGenerator()
    let a = GrayImage(width: 300, height: 200, pixels: (0..<60_000).map { _ in Float.random(in: 0...1, using: &noise) })
    let b = GrayImage(width: 300, height: 200, pixels: (0..<60_000).map { _ in Float.random(in: 0...1, using: &noise) })
    let motion = Registration.similarity(of: a, to: b)
    #expect(motion.map { $0.largestShift(width: 300, height: 200) < 40 } ?? true)
}

// MARK: - Exposure

@Test func exposureBracketKeepsHighlightsAndShadows() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let stops = [-4.0, -2, 0, 2, 4]
    // In no particular order: the files say how they were exposed.
    let files = try photos([2, 0, 4, 1, 3].map { i in (StudioScene.Look(gain: SIMD3(repeating: Float(exp2(stops[i] + 1))), focus: 18, aperture: 11, iso: 100), exp2(stops[i]) / 8) }, in: folder)
    let output = folder.appending(path: "HDR.tif"), light = folder.appending(path: "HDR.exr")
    let summary = try PhotoMerger().merge(MergeJob(kind: .exposure, frames: files, output: output, lightOutput: light))
    #expect(summary == MergeSummary(width: 960, height: 640, frames: 5, unaligned: 0))
    let merged = try load(output), middle = try load(files[0])
    // The bracket must not lose anything, although the middle frame does.
    #expect(share(middle) { $0 >= 254 } + share(middle) { $0 <= 4 } > 0.01)
    let clipped = (before: share(middle) { $0 >= 254 }, after: share(merged) { $0 >= 254 })
    #expect(clipped.after < clipped.before / 10, "\(clipped)")
    #expect(share(merged) { $0 <= 4 } < 0.001)
    // Brighter places stay brighter: the glow around the lamp gets darker from the inside to the outside, without a ring.
    let row = 320 * 258 / 826, glow = stride(from: 200, through: 330, by: 10).map { x in (row - 2...row + 2).reduce(0) { $0 + Int(merged.bgra[($1 * 960 + x) * 4 + 1]) } }
    #expect(zip(glow, glow.dropFirst()).allSatisfy { $0 >= $1 - 8 }, "\(glow)")
    let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil)), properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyDepth] as? Int == 16)
    let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
    #expect(exif[kCGImagePropertyExifExposureTime] as? Double == 1.0 / 8)
    #expect(FileManager.default.fileExists(atPath: light.path))
}

@Test func mergingEqualPhotosChangesNothing() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = try photos([(StudioScene.Look(focus: 18, aperture: 8, iso: 100), 1.0 / 125)], in: folder)[0]
    #expect(throws: MergeError.exposures) { try PhotoMerger().merge(MergeJob(kind: .exposure, frames: [file, file], output: folder.appending(path: "x.tif"))) }
    for kind in [MergeKind.focus, .lightest] {
        let output = folder.appending(path: "\(kind).tif")
        _ = try PhotoMerger().merge(MergeJob(kind: kind, frames: [file, file, file], output: output))
        #expect(difference(try load(output), try load(file)) < 0.6, "\(kind)")
    }
}

/// Values in the EXR file are proportional to the light, whatever was clipped in single frames.
@Test func lightFileIsLinear() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let width = 512, height = 64, light = (0..<width).map { exp2(Double($0) / Double(width) * 10 - 7) }
    let files = try [-3.0, 0, 3].map { stops in
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let v = min(1, light[x] * exp2(stops)), code = UInt8(((v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) * 255).rounded())
            for c in 0..<3 { bytes[(y * width + x) * 4 + c] = code }
        } }
        let url = folder.appending(path: "ramp\(stops).png")
        try PixelFrame(width: width, height: height, bgra: bytes).write(to: url, as: .png, properties: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifExposureTime: exp2(stops)]])
        return url
    }
    let exr = folder.appending(path: "ramp.exr")
    _ = try PhotoMerger().merge(MergeJob(kind: .exposure, frames: files, output: folder.appending(path: "ramp.tif"), lightOutput: exr, aligns: false))
    let source = try #require(CGImageSourceCreateWithURL(exr as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldAllowFloat: true] as CFDictionary))
    var values = [Float](repeating: 0, count: width * height * 4)
    try values.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 32, bytesPerRow: width * 16, space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | CGBitmapInfo.floatComponents.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    for x in stride(from: 40, to: width - 8, by: 12) {
        let value = Double(values[(32 * width + x) * 4 + 1])
        #expect(abs(log2(value / light[x])) < 0.06, "\(x): \(value) instead of \(light[x])")
    }
    // Far beyond what one frame could hold.
    #expect(values[(32 * width + width - 10) * 4 + 1] > 6)
}

// MARK: - Focus

@Test func focusBracketIsSharpEverywhere() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let distances: [Float] = Array(stride(from: 9, through: 27, by: 2))
    let files = try photos(distances.enumerated().map { (StudioScene.Look(focus: $1, aperture: 2.8, iso: 200, seed: $0 * 977 + 3), 1.0 / 125) }, in: folder)
    let output = folder.appending(path: "Stack.tif")
    let summary = try PhotoMerger().merge(MergeJob(kind: .focus, frames: files, output: output))
    #expect(summary.unaligned == 0)
    let merged = try load(output), frames = try files.map(load), scene = StudioScene(width: 960, height: 640)
    let clean = distances.map { scene.frame(StudioScene.Look(focus: $0, aperture: 2.8, iso: 1)) }
    // Every part is about as sharp as in the frame that shows it best, and no frame is sharp everywhere.
    let parts: [(x: Range<Double>, y: Range<Double>)] = [chart, (0.2..<0.45, 0.45..<0.8), (0.7..<0.95, 0.4..<0.8)]
    for part in parts {
        let best = try #require(clean.map { detail($0, x: part.x, y: part.y) }.max())
        #expect(detail(merged, x: part.x, y: part.y) > best * 0.97, "\(part)")
    }
    // The edges are as good as the middle: the floor at the bottom is sharp in the nearest frames.
    for y in [0.94..<0.97, 0.97..<1] {
        let best = try #require(clean.map { detail($0, x: 0.02..<0.98, y: y) }.max())
        #expect(detail(merged, x: 0.02..<0.98, y: y) > best * 0.95, "\(y)")
    }
    // Where nothing has detail, the frames are averaged, which takes away noise.
    let wall = (x: 0.05..<0.2, y: 0.05..<0.2)
    #expect(detail(merged, x: wall.x, y: wall.y) < detail(frames[0], x: wall.x, y: wall.y) * 0.7)
}

/// Most lenses change the angle of view while focusing.
@Test func breathingLensesAreCorrected() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let scene = StudioScene(width: 1200, height: 800)
    let files = try (0..<7).map { index in
        let image = try #require(scene.frame(StudioScene.Look(focus: 9 + Float(index) * 3, aperture: 2.8, iso: 100, seed: index)).cgImage)
        // Crops a little more of each frame, like a lens that gets longer.
        let scale = 1 + Double(index - 3) * 0.008
        let context = try #require(CGContext(data: nil, width: 1000, height: 660, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 500 - 600 * scale, y: 330 - 400 * scale, width: 1200 * scale, height: 800 * scale))
        let url = folder.appending(path: "B\(index).png")
        let cropped = try #require(context.makeImage())
        try #require(PixelFrame(cropped)).write(to: url, as: .png)
        return url
    }
    let merger = try PhotoMerger(), aligned = folder.appending(path: "aligned.tif"), plain = folder.appending(path: "plain.tif")
    #expect(try merger.merge(MergeJob(kind: .focus, frames: files, output: aligned)).unaligned == 0)
    _ = try merger.merge(MergeJob(kind: .focus, frames: files, output: plain, aligns: false))
    let image = try #require(scene.frame(StudioScene.Look(focus: 18, aperture: 64, iso: 25)).cgImage?.cropping(to: CGRect(x: 100, y: 70, width: 1000, height: 660)))
    let truth = try #require(PixelFrame(image))
    let good = difference(try load(aligned), truth, margin: 30), bad = difference(try load(plain), truth, margin: 30)
    #expect(good < bad * 0.8, "\(good) against \(bad)")
}

// MARK: - Turned cameras

/// After turning the camera, the EOS R5 C still writes the old orientation into the first photo.
private let staleTags = [[1, 6, 6, 6], [6, 1, 1, 1], [6, 8, 8, 8], [3, 1, 1, 1], [1, 6]]

@Test(arguments: staleTags) func staleOrientationDoesNotStopTheMerge(tags: [Int]) async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let scene = StudioScene(width: 480, height: 320)
    func write(_ tags: [Int], _ name: String) throws -> [URL] {
        try tags.enumerated().map { index, tag in
            let url = folder.appending(path: "\(name)\(index).tif")
            try scene.frame(StudioScene.Look(focus: 9 + Float(index) * 5, aperture: 2.8, iso: 100, seed: index)).write(to: url, as: .tiff, properties: [kCGImagePropertyOrientation: tag])
            return url
        }
    }
    let right = tags.last!, stale = try write(tags, "stale"), truth = try write(tags.map { _ in right }, "truth")
    let output = folder.appending(path: "stale-Focus.tif"), expected = folder.appending(path: "truth-Focus.tif")
    let summary = try PhotoMerger().merge(MergeJob(kind: .focus, frames: stale, output: output))
    _ = try PhotoMerger().merge(MergeJob(kind: .focus, frames: truth, output: expected))
    #expect(summary.unaligned == 0 && (summary.width < summary.height) == (right >= 5))
    let a = try load(output), b = try load(expected)
    try #require(a.width == b.width && a.height == b.height)
    #expect(difference(a, b) < 0.5)

    // Movies take their shape from the first photo.
    let movie = folder.appending(path: "movie.mov")
    try await TimeLapse.write(stale, to: movie, settings: MovieSettings(framesPerSecond: 24))
    let track = try #require(try await AVURLAsset(url: movie).loadTracks(withMediaType: .video).first), size = try await track.load(.naturalSize)
    #expect((size.width < size.height) == (right >= 5))
}

/// Photos that were turned in the app on purpose are merged the way they are shown.
@Test func chosenTurnsAreKept() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = try photos((0..<3).map { (StudioScene.Look(focus: 9 + Float($0) * 5, aperture: 2.8, iso: 100, seed: $0), 1.0 / 60) }, in: folder, width: 480, height: 320)
    let output = folder.appending(path: "turned.tif"), plain = folder.appending(path: "plain.tif")
    _ = try PhotoMerger().merge(MergeJob(kind: .focus, frames: files, output: plain))
    let summary = try PhotoMerger().merge(MergeJob(kind: .focus, frames: files, turns: [1, 1, 1], output: output))
    #expect(summary.width == 320 && summary.height == 480)
    // One quarter turn clockwise: the top left corner is now at the top right.
    let a = try load(plain), b = try load(output)
    for (x, y) in [(20, 30), (400, 100), (250, 290)] { #expect(abs(Int(a.bgra[(y * 480 + x) * 4 + 1]) - Int(b.bgra[(x * 320 + 319 - y) * 4 + 1])) <= 6) }
}

@Test func orientationsCombineLikeTurns() {
    #expect((0...4).map { CGImagePropertyOrientation.up.turned($0) } == [.up, .right, .down, .left, .up])
    #expect(CGImagePropertyOrientation.left.turned(-1) == .down)
    #expect(CGImagePropertyOrientation.upMirrored.turned(1) == nil)
    #expect(CGImagePropertyOrientation.up.turns(to: .left) == 3 && CGImagePropertyOrientation.right.turns(to: .right) == 0)
}

// MARK: - Series

@Test func starTrailsKeepTheBrightestPixels() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = try (0..<4).map { index in
        var bytes = [UInt8](repeating: 20, count: 64 * 32 * 4)
        for c in 0..<3 { bytes[(10 * 64 + 5 + index * 12) * 4 + c] = 230 }
        let url = folder.appending(path: "S\(index).png")
        try PixelFrame(width: 64, height: 32, bgra: bytes).write(to: url, as: .png)
        return url
    }
    let output = folder.appending(path: "Trails.jpg"), tiff = folder.appending(path: "Trails.tif")
    _ = try PhotoMerger().merge(MergeJob(kind: .lightest, frames: files, output: output))
    _ = try PhotoMerger().merge(MergeJob(kind: .lightest, frames: files, output: tiff))
    #expect(FileManager.default.fileExists(atPath: output.path))
    let merged = try load(tiff)
    // Also checks that the picture is not upside down or mirrored.
    for index in 0..<4 { #expect(abs(Int(merged.bgra[(10 * 64 + 5 + index * 12) * 4]) - 230) <= 1) }
    #expect((merged.bgra.count { $0 == 230 || $0 == 229 || $0 == 231 }) == 12)
}

@Test func badInputIsExplained() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let one = try photos([(StudioScene.Look(), 1.0)], in: folder, width: 64, height: 64)[0]
    let text = folder.appending(path: "text.CR3"), other = folder.appending(path: "other.png")
    try Data("not a photo".utf8).write(to: text)
    try PixelFrame(width: 32, height: 64, bgra: [UInt8](repeating: 9, count: 32 * 64 * 4)).write(to: other, as: .png)
    let merger = try PhotoMerger(), output = folder.appending(path: "x.tif")
    #expect(throws: MergeError.tooFew) { try merger.merge(MergeJob(kind: .focus, frames: [one], output: output)) }
    #expect(throws: MergeError.unreadable("text.CR3")) { try merger.merge(MergeJob(kind: .focus, frames: [one, text], output: output)) }
    #expect(throws: MergeError.sizes) { try merger.merge(MergeJob(kind: .focus, frames: [one, other], output: output)) }
    #expect(!FileManager.default.fileExists(atPath: output.path))
}

@Test func timeLapseHasAllFrames() async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = try photos((0..<12).map { (StudioScene.Look(focus: 14 + Float($0) / 2, iso: 100, seed: $0), 1.0 / 60) }, in: folder, width: 641, height: 427)
    let url = folder.appending(path: "movie.mov")
    try await TimeLapse.write(files, to: url, settings: MovieSettings(framesPerSecond: 24))
    let asset = AVURLAsset(url: url), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    #expect(abs(try await asset.load(.duration).seconds - 0.5) < 0.001)
    #expect(try await track.load(.naturalSize) == CGSize(width: 640, height: 426))
    #expect(try await track.load(.nominalFrameRate) == 24)
}

@Test(arguments: [MovieSettings(framesPerSecond: 12, format: .prores, size: .hd, order: .thereAndBack), MovieSettings(framesPerSecond: 6, format: .proresHQ, size: .hd, order: .reversed),
                  MovieSettings(framesPerSecond: 30, format: .hevc, size: .hd)])
func moviesFromSeriesHaveTheirSettings(settings: MovieSettings) async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = try photos((0..<6).map { (StudioScene.Look(focus: 10 + Float($0) * 3, iso: 100, seed: $0), 1.0 / 60) }, in: folder, width: 2400, height: 1600)
    let url = folder.appending(path: "movie.mov")
    try await TimeLapse.write(files, to: url, settings: settings)
    let asset = AVURLAsset(url: url), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let frames = settings.order.frames(6).count
    #expect(abs(try await asset.load(.duration).seconds - Double(frames) / Double(settings.framesPerSecond)) < 0.001)
    #expect(try await track.load(.naturalSize) == CGSize(width: 1620, height: 1080))
    let codec = try #require(try await track.load(.formatDescriptions).first).mediaSubType
    #expect(codec == (settings.format == .hevc ? .hevc : settings.format == .prores ? .proRes422 : .proRes422HQ), "\(codec)")
    // The estimate leaves room.
    #expect(settings.estimatedBytes(frames: 6, photo: (2400, 1600)) > (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0)
}

@Test func moviesKeepTheShapeOfThePhotos() {
    #expect(MovieSettings(size: .uhd).dimensions(photo: (8192, 5464)) == (3238, 2160))
    #expect(MovieSettings(size: .uhd).dimensions(photo: (5464, 8192)) == (2160, 3238))
    #expect(MovieSettings(size: .eightK).dimensions(photo: (1200, 800)) == (1200, 800))
    #expect(MovieSettings.Order.thereAndBack.frames(4) == [0, 1, 2, 3, 2, 1] && MovieSettings.Order.reversed.frames(3) == [2, 1, 0])
    // A negative number of photos, typed into the interval series, must not crash.
    #expect(MovieSettings.Order.allCases.allSatisfy { $0.frames(-3).isEmpty && $0.frames(0).isEmpty })
}

// MARK: - RAW

/// A DNG file with a Bayer sensor, linear values and the usual metadata. `light` gives the brightness from 0 to 1 at a place, before clipping.
private func writeDNG(_ url: URL, width: Int, height: Int, seconds: (UInt32, UInt32), orientation: UInt16 = 1, light: (Int, Int) -> Double) throws {
    var data = Data([0x49, 0x49, 42, 0, 0, 0, 0, 0])
    func append(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let pixels = data.count
    for y in 0..<height { for x in 0..<width { append(UInt16((512 + min(1, light(x, y)) * 15871).rounded())) } }
    /// Entries: tag, type, count and the raw bytes.
    func directory(_ entries: [(UInt16, UInt16, UInt32, [UInt8])]) -> Int {
        var offsets: [Int?] = []
        for entry in entries {
            if entry.3.count > 4 {
                if data.count % 2 == 1 { data.append(0) }
                offsets.append(data.count)
                data.append(contentsOf: entry.3)
            } else { offsets.append(nil) }
        }
        if data.count % 2 == 1 { data.append(0) }
        let start = data.count
        append(UInt16(entries.count))
        for (entry, offset) in zip(entries, offsets) {
            append(entry.0)
            append(entry.1)
            append(entry.2)
            if let offset { append(UInt32(offset)) } else { data.append(contentsOf: entry.3 + [UInt8](repeating: 0, count: 4 - entry.3.count)) }
        }
        append(UInt32(0))
        return start
    }
    func bytes(_ values: [some FixedWidthInteger]) -> [UInt8] { values.flatMap { value in withUnsafeBytes(of: value.littleEndian) { Array($0) } } }
    func short(_ tag: UInt16, _ values: UInt16...) -> (UInt16, UInt16, UInt32, [UInt8]) { (tag, 3, UInt32(values.count), bytes(values)) }
    func long(_ tag: UInt16, _ value: Int) -> (UInt16, UInt16, UInt32, [UInt8]) { (tag, 4, 1, bytes([UInt32(value)])) }
    func text(_ tag: UInt16, _ value: String) -> (UInt16, UInt16, UInt32, [UInt8]) { (tag, 2, UInt32(value.utf8.count + 1), Array(value.utf8) + [0]) }
    let exif = directory([(33434, 5, 1, bytes([seconds.0, seconds.1])), (33437, 5, 1, bytes([UInt32(8), 1])), short(34855, 100)])
    // Colors of the sensor are sRGB, to keep the numbers simple.
    let matrix: [Int32] = [32406, -15372, -4986, -9689, 18758, 415, 557, -2040, 10570]
    let main = directory([
        long(254, 0), long(256, width), long(257, height), short(258, 16), short(259, 1), short(262, 32803), text(271, "Test"), text(272, "Test DNG"), long(273, pixels), short(274, orientation), short(277, 1), long(278, height),
        long(279, width * height * 2), short(284, 1), short(33421, 2, 2), (33422, 1, 4, [0, 1, 1, 2]), long(34665, exif), (50706, 1, 4, [1, 4, 0, 0]), (50707, 1, 4, [1, 1, 0, 0]), text(50708, "Test DNG"),
        short(50714, 512), short(50717, 16383), (50721, 10, 9, bytes(matrix.flatMap { [$0, 10000] })), (50728, 5, 3, bytes([UInt32(1), 1, 1, 1, 1, 1])), short(50778, 21),
    ])
    data.replaceSubrange(4..<8, with: bytes([UInt32(main)]))
    try data.write(to: url)
}

@Test(arguments: [UInt16(1), 6, 8, 3]) func staleOrientationOfRawPhotos(right: UInt16) throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let stale: UInt16 = right == 1 ? 8 : 1
    func write(_ name: String, _ tags: [UInt16]) throws -> [URL] {
        try tags.enumerated().map { index, tag in
            let url = folder.appending(path: "\(name)\(index).dng")
            try writeDNG(url, width: 320, height: 208, seconds: (1, 60), orientation: tag) { x, y in 0.1 + 0.5 * Double(x) / 320 + 0.2 * Double(y) / 208 + (x / 8 % 2 == y / 8 % 2 ? 0.05 : 0) }
            return url
        }
    }
    let output = folder.appending(path: "a.tif"), expected = folder.appending(path: "b.tif")
    let summary = try PhotoMerger().merge(MergeJob(kind: .focus, frames: try write("stale", [stale, right, right]), output: output))
    _ = try PhotoMerger().merge(MergeJob(kind: .focus, frames: try write("truth", [right, right, right]), output: expected))
    #expect((summary.width < summary.height) == (right >= 5))
    #expect(difference(try load(output), try load(expected)) < 1)
}

/// The way RAW photos of the camera take, with files that can be calculated.
@Test func rawBracketIsMeasuredCorrectly() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let width = 640, height = 416
    // Steps of one stop, over eleven stops.
    func scene(_ x: Int) -> Double { exp2(Double(x * 11 / width) - 8) }
    let exposures: [(Double, (UInt32, UInt32))] = [(-3, (1, 1000)), (0, (1, 125)), (3, (1, 15))]
    let files = try exposures.map { stops, seconds in
        let url = folder.appending(path: "RAW\(stops).dng")
        try writeDNG(url, width: width, height: height, seconds: seconds) { x, y in scene(x) * exp2(stops) * (y / 24 % 2 == 0 ? 1 : 0.8) }
        return url
    }
    let photos = try files.map { try PhotoFile($0) }
    #expect(photos.allSatisfy { $0.isRAW })
    #expect(zip(photos, photos.dropFirst()).allSatisfy { abs(($1.stops ?? 0) - ($0.stops ?? 0) - 3) < 0.01 })
    let output = folder.appending(path: "RAW.tif"), exr = folder.appending(path: "RAW.exr")
    let summary = try PhotoMerger().merge(MergeJob(kind: .exposure, frames: files.reversed(), output: output, lightOutput: exr))
    #expect(summary.unaligned == 0 && summary.width == width && summary.height == height)

    let source = try #require(CGImageSourceCreateWithURL(exr as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldAllowFloat: true] as CFDictionary))
    var values = [Float](repeating: 0, count: width * height * 4)
    try values.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 32, bytesPerRow: width * 16, space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | CGBitmapInfo.floatComponents.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    // Each step is twice as bright as the one before, also where the middle frame was clipped (the last two) or almost black.
    let steps = (0..<11).map { step in Double(values[((height / 2 + 12) * width + step * width / 11 + width / 22) * 4 + 1]) }
    for (a, b) in zip(steps.dropFirst(2), steps.dropFirst(3)) { #expect(abs(log2(b / a) - 1) < 0.12, "\(steps)") }

    // The finished picture shows every step brighter than the one before, and none of them is clipped away.
    let merged = try load(output), tones = (0..<11).map { step in Int(merged.bgra[((height / 2 + 12) * width + step * width / 11 + width / 22) * 4 + 1]) }
    #expect(zip(tones, tones.dropFirst()).allSatisfy { $0 < $1 }, "\(tones)")
}

/// Strong detail in the middle must not decide which frame is used along the bottom edge.
@Test func bottomEdgeIsJudgedByItsOwnDetail() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let width = 512, height = 384
    var noise = SeededNoise(state: 7)
    let middle = (0..<width * height).map { _ in UInt8.random(in: 0...255, using: &noise) }
    // Stripes at the bottom are sharp in the first photo and grey in the second. The middle is the other way round.
    let files = try (0..<2).map { index in
        var bytes = [UInt8](repeating: 128, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let isBottom = y >= height - 40, stripe: UInt8 = x / 3 % 2 == 0 ? 90 : 166
            let value: UInt8 = isBottom ? (index == 0 ? stripe : 128) : y > 60 && y < height - 90 && index == 1 ? middle[y * width + x] : 128
            for c in 0..<3 { bytes[(y * width + x) * 4 + c] = value }
        } }
        let url = folder.appending(path: "E\(index).png")
        try PixelFrame(width: width, height: height, bgra: bytes).write(to: url, as: .png)
        return url
    }
    let output = folder.appending(path: "edge.tif")
    _ = try PhotoMerger().merge(MergeJob(kind: .focus, frames: files, output: output, aligns: false))
    let merged = try load(output), first = try load(files[0])
    var worst = 0
    for y in height - 24..<height { for x in 16..<width - 16 { worst = max(worst, abs(Int(merged.bgra[(y * width + x) * 4]) - Int(first.bgra[(y * width + x) * 4]))) } }
    #expect(worst < 14, "\(worst)")
}

private struct SeededNoise: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (state ^ (state >> 29)) &* 0xBF58476D1CE4E5B9
    }
}
