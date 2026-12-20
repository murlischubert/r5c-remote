import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

public enum MergeKind: String, Sendable {
    /// Exposure bracket: gives bright parts of the picture less exposure and dark ones more.
    case exposure
    /// Focus bracket: takes every part of the picture from the frames that show it sharpest.
    case focus
    /// Star trails: keeps the brightest value of each pixel.
    case lightest
}

public struct MergeJob: Sendable {
    public let kind: MergeKind
    public let frames: [URL]
    /// Quarter turns clockwise for each frame, in addition to what the files say. Empty for none.
    public let turns: [Int]
    /// `.tif` for 16 bits, or `.jpg`. Must not exist yet.
    public let output: URL
    /// OpenEXR file with the measured light of an exposure bracket, for grading or compositing.
    public let lightOutput: URL?
    public let aligns: Bool

    public init(kind: MergeKind, frames: [URL], turns: [Int] = [], output: URL, lightOutput: URL? = nil, aligns: Bool = true) {
        self.kind = kind
        self.frames = frames
        self.turns = turns
        self.output = output
        self.lightOutput = lightOutput
        self.aligns = aligns
    }
}

public struct MergeSummary: Equatable, Sendable {
    public let width: Int, height: Int, frames: Int
    /// Frames whose position could not be found out. They were used without moving them.
    public let unaligned: Int
}

/// Merges series on the GPU. Only one photo is in memory at a time, however long the series is.
public final class PhotoMerger {
    private struct Placement { var a: Float = 1, b: Float = 0, x: Float = 0, y: Float = 0 }
    private struct Tone { var high: Float, low: Float }
    private struct Step { var below: Float, own: Float, above: Float }
    private struct Light { var scale: Float, trust: Float, isDarkest: Float, isBrightest: Float }

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipelines: [String: any MTLComputePipelineState]
    private let context: CIContext
    private static let space = CGColorSpace(name: CGColorSpace.displayP3)!
    private static let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    /// Enough to find movements of a fraction of a pixel at full size.
    private static let registrationSize = 2100

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw MergeError.memory }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: MergeShaders.source, options: nil)
        pipelines = try Dictionary(uniqueKeysWithValues: library.functionNames.map { ($0, try device.makeComputePipelineState(function: library.makeFunction(name: $0)!)) })
        context = CIContext(mtlCommandQueue: queue, options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "merge"])
    }

    /// Blocks until the result is saved, so do not call it on the main thread. Stops if the surrounding task is cancelled.
    public func merge(_ job: MergeJob, progress: (Double) -> Void = { _ in }) throws -> MergeSummary {
        guard job.frames.count >= 2 else { throw MergeError.tooFew }
        var photos = try PhotoFile.series(job.frames, turns: job.turns)
        if job.kind == .exposure {
            let stops = photos.compactMap(\.stops)
            guard stops.count == photos.count, stops.max()! - stops.min()! > 0.25 else { throw MergeError.exposures }
            // From dark to bright, so that neighbours are similar.
            photos.sort { $0.stops! < $1.stops! }
        }
        let middle = photos.count / 2, balance = photos[middle].whiteBalance()
        let first = try photos[middle].image(balance), width = Int(first.extent.width), height = Int(first.extent.height)
        let canvas = try Canvas(self, width: width, height: height, kind: job.kind)
        func load(_ index: Int, isLinear: Bool = false) throws {
            let image = index == middle && !isLinear ? first : try photos[index].image(balance, isLinear: isLinear)
            guard Int(image.extent.width) == width, Int(image.extent.height) == height else { throw MergeError.sizes }
            try render(image, into: canvas.photo, space: isLinear ? Self.linearSpace : Self.space)
        }

        // From the middle outwards, each photo compared with its neighbour.
        let order = Array(middle..<photos.count) + Array(0..<middle).reversed(), passes = job.kind == .exposure ? 2.0 : 1
        var places = [Similarity](repeating: Similarity(), count: photos.count), previous: GrayImage?, middleGray: GrayImage?, unaligned = 0
        for (done, index) in order.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                try load(index, isLinear: job.kind == .exposure)
                if job.kind != .lightest, job.aligns {
                    let gray = try self.gray(canvas.photo, job.kind == .exposure ? "linearBrightness" : "brightness")
                    if index == middle { middleGray = gray } else {
                        let neighbor = index > middle ? index - 1 : index + 1
                        if let motion = (neighbor == middle ? middleGray : previous).flatMap({ Registration.similarity(of: gray, to: $0) }) { places[index] = motion.after(places[neighbor]) } else {
                            places[index] = places[neighbor]
                            unaligned += 1
                        }
                    }
                    previous = gray
                }
                switch job.kind {
                case .exposure: try addLight(of: index, photos, to: canvas, position(places[index], canvas.photo))
                case .focus: try addDetail(to: canvas, position(places[index], canvas.photo))
                case .lightest: try run { $0("lightest", [canvas.photo, canvas.levels[0].mean]) }
                }
            }
            progress(Double(done + 1) / Double(photos.count) / passes * 0.92)
        }
        if job.kind == .exposure {
            let (tone, local) = try surroundings(canvas.light)
            for index in photos.indices {
                try Task.checkCancellation()
                try autoreleasepool {
                    try load(index)
                    try expose(step(index, photos), tone, local, canvas, position(places[index], canvas.photo))
                }
                progress((1 + Double(index + 1) / Double(photos.count)) / passes * 0.92)
            }
        }
        try Task.checkCancellation()
        if job.kind == .focus { try collapse(canvas) }
        try save(canvas.levels[0].mean, to: job.output, like: photos[middle])
        if let url = job.lightOutput, job.kind == .exposure { try saveLight(canvas.light.mean, to: url) }
        progress(1)
        return MergeSummary(width: width, height: height, frames: photos.count, unaligned: unaligned)
    }

    // MARK: - Memory

    private typealias Texture = any MTLTexture

    /// Textures for one merge. A photo is split into levels of detail, and each level has its own running average.
    private final class Canvas {
        struct Level { let photo: Texture, mean: Texture, total: Texture, weight: Texture }
        let photo: Texture
        let levels: [Level]
        let spare: Texture
        /// What an exposure bracket has measured: light in proportion to the scene, where the middle frame shows white as one.
        let light: (mean: Texture, total: Texture)

        init(_ merger: PhotoMerger, width: Int, height: Int, kind: MergeKind) throws {
            func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> Texture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
                descriptor.usage = [.shaderRead, .shaderWrite]
                descriptor.storageMode = .private
                guard max(width, height) <= 16384, let texture = merger.device.makeTexture(descriptor: descriptor) else { throw MergeError.memory }
                return texture
            }
            photo = try texture(.rgba16Float, width, height)
            var sizes = [(width, height)]
            if kind == .focus { while min(sizes.last!.0, sizes.last!.1) >= 16 { sizes.append(((sizes.last!.0 + 1) / 2, (sizes.last!.1 + 1) / 2)) } }
            levels = try sizes.map { size in
                let (w, h) = kind == .focus ? size : (1, 1), (tw, th) = kind == .lightest ? (1, 1) : size
                return Level(photo: try kind == .exposure ? texture(.rgba16Float, size.0, size.1) : texture(.rgba16Float, w, h), mean: try texture(.rgba16Float, size.0, size.1),
                             total: try texture(.r32Float, tw, th), weight: try texture(.r32Float, w, h))
            }
            spare = try kind == .focus ? texture(.r32Float, width, height) : texture(.r32Float, 1, 1)
            let (lw, lh) = kind == .exposure ? (width, height) : (1, 1)
            light = (try texture(.rgba16Float, lw, lh), try texture(.r32Float, lw, lh))
            try merger.run { encoder in
                for level in levels { for target in [level.mean, level.total] { encoder("clear", [target]) } }
                for target in [light.mean, light.total] { encoder("clear", [target]) }
            }
        }
    }

    // MARK: - Steps

    private typealias Encoder = (_ kernel: String, _ textures: [Texture]) -> Void

    /// The last texture decides how many pixels are computed.
    private func run(_ body: (Encoder) -> Void) throws { try run(with: { encoder in body { self.encode(encoder, $0, $1) } }) }

    private func run(with body: (any MTLComputeCommandEncoder) throws -> Void) throws {
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw MergeError.memory }
        do { try body(encoder) } catch {
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if commands.status == .error { throw MergeError.memory }
    }

    private func encode(_ encoder: any MTLComputeCommandEncoder, _ kernel: String, _ textures: [Texture]) {
        let pipeline = pipelines[kernel]!, size = textures.last!
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        encoder.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth, depth: 1))
    }

    private func render(_ image: CIImage, into texture: Texture, space: CGColorSpace) throws {
        guard let commands = queue.makeCommandBuffer() else { throw MergeError.memory }
        // Core Image counts rows from the bottom, textures from the top.
        let flipped = image.transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -image.extent.height))
        context.render(flipped, to: texture, commandBuffer: commands, bounds: CGRect(x: 0, y: 0, width: texture.width, height: texture.height), colorSpace: space)
        commands.commit()
        commands.waitUntilCompleted()
        if commands.status == .error { throw MergeError.memory }
    }

    private func addDetail(to canvas: Canvas, _ position: Placement) throws {
        let levels = canvas.levels
        try run(with: { encoder in
            var position = position
            encoder.setBytes(&position, length: MemoryLayout<Placement>.stride, index: 0)
            encode(encoder, "place", [canvas.photo, levels[0].photo])
            for (fine, coarse) in zip(levels, levels.dropFirst()) { encode(encoder, "reduce", [fine.photo, coarse.photo]) }
            for (fine, coarse) in zip(levels, levels.dropFirst()) {
                encode(encoder, "detail", [fine.photo, coarse.photo, fine.weight])
                for (step, from, to) in [(SIMD2<Int32>(1, 0), fine.weight, canvas.spare), (SIMD2<Int32>(0, 1), canvas.spare, fine.weight)] {
                    var step = step
                    encoder.setBytes(&step, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
                    encodeSpread(encoder, from, to, size: fine.weight)
                }
                // Reading and writing the same texture in one pass is not allowed, so the last step goes through the spare one.
                encodeSpread(encoder, fine.weight, canvas.spare, size: fine.weight, kernel: "focusWeight")
                encode(encoder, "blendDetail", [fine.photo, coarse.photo, canvas.spare, fine.mean, fine.total])
            }
            // The smallest level only holds the overall brightness, which is the same in all frames.
            let base = levels[levels.count - 1]
            encode(encoder, "evenWeight", [base.weight])
            encode(encoder, "blendBase", [base.photo, base.weight, base.mean, base.total])
        })
    }

    /// Like `encode`, for textures that are larger than the level being computed.
    private func encodeSpread(_ encoder: any MTLComputeCommandEncoder, _ from: Texture, _ to: Texture, size: Texture, kernel: String = "spread") {
        let pipeline = pipelines[kernel]!
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(from, index: 0)
        encoder.setTexture(to, index: 1)
        encoder.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth, depth: 1))
    }

    private func position(_ motion: Similarity, _ texture: Texture) -> Placement {
        // Moving by less than this would only cost sharpness.
        guard motion.largestShift(width: texture.width, height: texture.height) >= 0.15 else { return Placement() }
        let side = Double(max(texture.width, texture.height))
        return Placement(a: Float(motion.a), b: Float(motion.b), x: Float(motion.x * side), y: Float(motion.y * side))
    }

    // MARK: - Exposure

    private func addLight(of index: Int, _ photos: [PhotoFile], to canvas: Canvas, _ position: Placement) throws {
        let stops = (photos[index].stops ?? 0) - (photos[photos.count / 2].stops ?? 0)
        try run(with: { encoder in
            var light = Light(scale: Float(exp2(-stops)), trust: Float(exp2(stops)), isDarkest: index == 0 ? 1 : 0, isBrightest: index == photos.count - 1 ? 1 : 0), position = position
            encoder.setBytes(&light, length: MemoryLayout<Light>.stride, index: 0)
            encoder.setBytes(&position, length: MemoryLayout<Placement>.stride, index: 1)
            encode(encoder, "addLight", [canvas.photo, canvas.light.mean, canvas.light.total])
        })
    }

    /// Distance to the next darker and brighter exposure. Beyond the ends, the last frame has to do.
    private func step(_ index: Int, _ photos: [PhotoFile]) -> Step {
        let stops = photos.map { $0.stops ?? 0 }, own = stops[index], middle = stops[stops.count / 2], endless = 1e6
        return Step(below: Float(stops.filter { $0 < own - 0.1 }.max().map { own - $0 } ?? endless), own: Float(own - middle), above: Float(stops.filter { $0 > own + 0.1 }.min().map { $0 - own } ?? endless))
    }

    private func expose(_ step: Step, _ tone: Tone, _ local: Texture, _ canvas: Canvas, _ position: Placement) throws {
        let level = canvas.levels[0]
        try run(with: { encoder in
            var position = position, tone = tone, step = step
            encoder.setBytes(&position, length: MemoryLayout<Placement>.stride, index: 0)
            encode(encoder, "place", [canvas.photo, level.photo])
            encoder.setBytes(&tone, length: MemoryLayout<Tone>.stride, index: 0)
            encoder.setBytes(&step, length: MemoryLayout<Step>.stride, index: 1)
            encode(encoder, "expose", [level.photo, canvas.light.mean, local, level.mean, level.total])
        })
    }

    /// Brightness around each place as a straight line of its own brightness, and how far bright and dark parts have to move to fit on a screen.
    private func surroundings(_ light: (mean: Texture, total: Texture)) throws -> (tone: Tone, local: Texture) {
        let gray = try self.gray(light.mean, "stopsBrightness"), w = gray.width, h = gray.height, radius = max(2, max(w, h) / 24)
        let sorted = gray.pixels.enumerated().compactMap { $0.offset.isMultiple(of: 7) ? $0.element : nil }.sorted()
        let dark = Double(sorted[sorted.count / 200]), bright = Double(sorted[sorted.count - 1 - sorted.count / 1000])
        // White is 2.5 stops above middle grey, and four stops below there is still some detail.
        let tone = Tone(high: Float(min(0.8, max(0.15, bright > 2.2 ? 1 - 2.2 / bright : 0))), low: Float(min(0.6, max(0.2, dark < -3.5 ? 1 + 3.5 / dark : 0))))

        let mean = GrayImage.box(gray.pixels, w, h, radius), square = GrayImage.box(gray.pixels.map { $0 * $0 }, w, h, radius)
        // Differences of much more than a stop are edges, smaller ones belong to the same area.
        let slope = zip(square, mean).map { power, mean in let variance = max(0, power - mean * mean); return variance / (variance + 0.6) }
        let offset = zip(mean, slope).map { $0 * (1 - $1) }
        let a = GrayImage.box(slope, w, h, radius), b = GrayImage.box(offset, w, h, radius)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: w, height: h, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw MergeError.memory }
        zip(a, b).map { SIMD2<Float16>(Float16($0), Float16($1)) }.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
        return (tone, texture)
    }

    // MARK: - Result

    private func collapse(_ canvas: Canvas) throws {
        try run { encoder in for (fine, coarse) in zip(canvas.levels, canvas.levels.dropFirst()).reversed() { encoder("collapse", [coarse.mean, fine.mean]) } }
    }

    /// A smaller brightness image of a photo.
    private func gray(_ photo: Texture, _ kernel: String) throws -> GrayImage {
        var small = photo
        while max(small.width, small.height) > Self.registrationSize {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: (small.width + 1) / 2, height: (small.height + 1) / 2, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let next = device.makeTexture(descriptor: descriptor) else { throw MergeError.memory }
            let large = small
            try run { $0("reduce", [large, next]) }
            small = next
        }
        let buffer = try read(small, kernel, bytesPerPixel: 4), count = small.width * small.height
        return GrayImage(width: small.width, height: small.height, pixels: Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float.self), count: count)))
    }

    private func read(_ texture: Texture, _ kernel: String, bytesPerPixel: Int) throws -> any MTLBuffer {
        guard let buffer = device.makeBuffer(length: texture.width * texture.height * bytesPerPixel, options: .storageModeShared) else { throw MergeError.memory }
        try run(with: { encoder in
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encode(encoder, kernel, [texture])
        })
        return buffer
    }

    // MARK: - Files

    private func save(_ texture: Texture, to url: URL, like photo: PhotoFile) throws {
        let isTIFF = ["tif", "tiff"].contains(url.pathExtension.lowercased())
        let image = try cgImage(texture, "store16", bytesPerPixel: 8, space: Self.space, info: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        var properties: [CFString: Any] = [:]
        // Exposure, lens and date of the middle frame, but not its size and orientation.
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyGPSDictionary] { properties[key] = photo.properties[key] }
        var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        for key in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace, kCGImagePropertyExifMakerNote] { exif[key] = nil }
        properties[kCGImagePropertyExifDictionary] = exif
        var tiff = (photo.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]).filter { [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright].contains($0.key) }
        tiff[kCGImagePropertyTIFFSoftware] = "R5C Remote"
        if isTIFF { tiff[kCGImagePropertyTIFFCompression] = 5 }
        properties[kCGImagePropertyTIFFDictionary] = tiff
        properties[kCGImageDestinationLossyCompressionQuality] = 0.95
        try write(image, to: url, as: isTIFF ? .tiff : .jpeg, properties)
    }

    private func saveLight(_ texture: Texture, to url: URL) throws {
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue | CGBitmapInfo.floatComponents.rawValue
        try write(try cgImage(texture, "storeHalf", bytesPerPixel: 8, space: Self.linearSpace, info: info), to: url, as: UTType("com.ilm.openexr-image") ?? .image, [:])
    }

    private func cgImage(_ texture: Texture, _ kernel: String, bytesPerPixel: Int, space: CGColorSpace, info: UInt32) throws -> CGImage {
        let buffer = try read(texture, kernel, bytesPerPixel: bytesPerPixel), width = texture.width, height = texture.height
        let data = Data(bytesNoCopy: buffer.contents(), count: buffer.length, deallocator: .custom { _, _ in withExtendedLifetime(buffer) {} })
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: bytesPerPixel * 2, bitsPerPixel: bytesPerPixel * 8, bytesPerRow: width * bytesPerPixel, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MergeError.memory }
        return image
    }

    private func write(_ image: CGImage, to url: URL, as type: UTType, _ properties: [CFString: Any]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw MergeError.writing(url.lastPathComponent) }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw MergeError.writing(url.lastPathComponent)
        }
    }
}
