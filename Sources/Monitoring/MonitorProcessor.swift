import CameraCore
import CoreVideo
import Foundation
import Metal

/// Result for one frame. The texture comes from a small ring and is reused after a few frames.
public struct MonitorResult: @unchecked Sendable {
    public let texture: any MTLTexture
    /// The picture with LUT but without aids, if it was asked for.
    public let clean: (any MTLTexture)?
    public let scopes: ScopeData
    /// The primaries of what the vectorscope has measured.
    public let vectorSpace: SignalSpace
}

/// Computes overlays, LUT and scopes in one GPU pass. Calls are serialized with a lock.
public final class MonitorProcessor: @unchecked Sendable {
    public static let maxWaveformColumns = 512
    public let device: any MTLDevice
    public let library: any MTLLibrary

    private struct Params {
        var flags: UInt32
        var zebraLevel: Float
        var peakingThreshold: UInt32
        var lutSize: UInt32
        var waveColumns: UInt32
        var waveBin: UInt32
        var waveRows: UInt32
        var vectorSize: UInt32
        var scale: UInt32
        var lutStrength: Float
        var bandCount: UInt32
        var bandZebraLow: Float
        var bandZebraHigh: Float
        var vectorZoom: Int32
        var vectorLow: UInt32
        var vectorHigh: UInt32
        // Metal and Swift both start vectors of three at multiples of 16 bytes.
        var luma: SIMD3<Int32>
        var cb: SIMD3<Int32>
        var cr: SIMD3<Int32>
        var resultLuma: SIMD3<Int32>
        var resultCb: SIMD3<Int32>
        var resultCr: SIMD3<Int32>
    }

    private let lock = NSLock()
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLComputePipelineState
    private let textureCache: CVMetalTextureCache
    private let histogram: any MTLBuffer
    private let waveform: any MTLBuffer
    private let vectorscope: any MTLBuffer
    private var ring = TextureRing()
    private var cleanRing = TextureRing()
    /// Stills stay on screen while live frames keep coming for the clean output, so they need their own textures.
    private var stillRing = TextureRing(size: 2)
    private let unusedClean: any MTLTexture
    private var lut: any MTLTexture
    private var lutIsActive = false
    /// Replaces the LUT for pictures that come from the source, while film is being photographed. It already contains the other one.
    private var film: (lut: any MTLTexture, measuresResult: Bool)?
    private var framesSinceFlush = 0

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw MonitorError.metalUnavailable }
        self.device = device
        self.queue = queue
        library = try device.makeLibrary(source: Shaders.source, options: nil)
        guard let function = library.makeFunction(name: "monitorKernel") else { throw MonitorError.gpu("missing kernel") }
        pipeline = try device.makeComputePipelineState(function: function)
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        let uint = MemoryLayout<UInt32>.stride
        guard let cache,
              let histogram = device.makeBuffer(length: 5 * ScopeData.levels * uint, options: .storageModeShared),
              let waveform = device.makeBuffer(length: 4 * Self.maxWaveformColumns * ScopeData.waveformRows * uint, options: .storageModeShared),
              let vectorscope = device.makeBuffer(length: ScopeData.vectorscopeSize * ScopeData.vectorscopeSize * uint, options: .storageModeShared)
        else { throw MonitorError.gpu("out of memory") }
        textureCache = cache
        self.histogram = histogram
        self.waveform = waveform
        self.vectorscope = vectorscope
        unusedClean = try TextureRing.makeTexture(width: 1, height: 1, device: device)
        lut = try Self.makeLUTTexture(size: 2, rgba: [Float](repeating: 0, count: 32), device: device)
    }

    public func setLUT(_ cube: CubeLUT?) throws {
        let texture = try cube.map { try Self.makeLUTTexture(size: $0.size, rgba: $0.rgba, device: device) }
        lock.withLock {
            if let texture { lut = texture }
            lutIsActive = texture != nil
        }
    }

    /// Shows pictures from the source through this LUT, for example a negative as a positive. `measuresResult` lets scopes, zebra and false color judge the result.
    public func setFilm(_ cube: CubeLUT?, measuresResult: Bool = false) throws {
        let texture = try cube.map { try Self.makeLUTTexture(size: $0.size, rgba: $0.rgba, device: device) }
        lock.withLock { film = texture.map { ($0, measuresResult) } }
    }

    /// Blocks until the GPU has finished. Do not call on the main thread. `usesFilm` is for pictures from the source, also frozen ones,
    /// and `usesLUT` for all that are not finished yet.
    public func process(_ frame: VideoFrame, options: AnalysisOptions, wantsClean: Bool = false, isStill: Bool = false, usesFilm: Bool? = nil, usesLUT: Bool = true) throws -> MonitorResult {
        try lock.withLock { try processLocked(frame, options: options, wantsClean: wantsClean, isStill: isStill, film: usesFilm ?? !isStill ? film : nil, usesLUT: usesLUT) }
    }

    private func processLocked(_ frame: VideoFrame, options: AnalysisOptions, wantsClean: Bool, isStill: Bool, film: (lut: any MTLTexture, measuresResult: Bool)?, usesLUT: Bool) throws -> MonitorResult {
        let lut = film?.lut ?? lut
        let width = CVPixelBufferGetWidth(frame.pixelBuffer), height = CVPixelBufferGetHeight(frame.pixelBuffer)
        var wrapped: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, frame.pixelBuffer, nil, .bgra8Unorm, width, height, 0, &wrapped)
        guard status == kCVReturnSuccess, let wrapped, let source = CVMetalTextureGetTexture(wrapped) else { throw MonitorError.pixelBuffer(status) }
        let target = isStill ? try stillRing.next(width: width, height: height, device: device) : try ring.next(width: width, height: height, device: device)
        let clean = wantsClean ? try cleanRing.next(width: width, height: height, device: device) : nil
        memset(histogram.contents(), 0, histogram.length)
        memset(waveform.contents(), 0, waveform.length)
        memset(vectorscope.contents(), 0, vectorscope.length)

        // Every waveform column covers the same number of samples, otherwise even areas show stripes.
        let scale = max(1, width / 960), samples = (width + scale - 1) / scale
        let samplesPerColumn = (samples + Self.maxWaveformColumns - 1) / Self.maxWaveformColumns
        let columns = (samples + samplesPerColumn - 1) / samplesPerColumn
        var flags: UInt32 = 0
        if options.zebra { flags |= 1 }
        if options.peaking { flags |= 2 }
        if options.falseColor { flags |= 4 }
        let hasLUT = lutIsActive && usesLUT || film != nil
        if hasLUT { flags |= 8 }
        // A negative is measured as its own setting says, for everything at once.
        if hasLUT, film == nil {
            if options.vectorAfterLUT { flags |= 256 }
            if options.waveformAfterLUT { flags |= 512 }
        }
        if film?.measuresResult == true { flags |= 64 }
        if wantsClean { flags |= 16 }
        if options.expandsRange { flags |= 32 }
        if options.zebraBand { flags |= 128 }
        let matrix = ColorMatrix(options.space), result = ColorMatrix(.bt709), vector = options.vectorRange.levels
        var params = Params(flags: flags, zebraLevel: Float(options.zebraThreshold / 100 * 255),
                            peakingThreshold: UInt32(max(0, options.peakingThreshold)), lutSize: UInt32(lut.width),
                            waveColumns: UInt32(columns), waveBin: UInt32(scale * samplesPerColumn), waveRows: UInt32(ScopeData.waveformRows),
                            vectorSize: UInt32(ScopeData.vectorscopeSize), scale: UInt32(scale),
                            lutStrength: film != nil ? 1 : Float(min(1, max(0, options.lutStrength))), bandCount: 0,
                            bandZebraLow: Float((options.zebraBandLevel - 5) / 100 * 255), bandZebraHigh: Float((options.zebraBandLevel + 5) / 100 * 255),
                            vectorZoom: Int32(options.vectorZoom), vectorLow: UInt32(vector.lowerBound), vectorHigh: UInt32(vector.upperBound), luma: matrix.luma, cb: matrix.cb, cr: matrix.cr, resultLuma: result.luma, resultCb: result.cb, resultCr: result.cr)
        let bands = options.bands.flatMap {
            [Float($0.range.lowerBound), Float($0.range.upperBound), Float($0.rgb.r) / 255, Float($0.rgb.g) / 255, Float($0.rgb.b) / 255]
        }
        params.bandCount = UInt32(bands.count / 5)

        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw MonitorError.gpu("no command buffer") }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(target, index: 1)
        encoder.setTexture(lut, index: 2)
        encoder.setTexture(clean ?? unusedClean, index: 3)
        encoder.setBuffer(histogram, offset: 0, index: 0)
        encoder.setBuffer(waveform, offset: 0, index: 1)
        encoder.setBuffer(vectorscope, offset: 0, index: 2)
        encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 3)
        encoder.setBytes(bands, length: bands.count * MemoryLayout<Float>.stride, index: 4)
        let groupWidth = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: groupWidth, height: pipeline.maxTotalThreadsPerThreadgroup / groupWidth, depth: 1))
        encoder.endEncoding()
        commands.commit()
        withExtendedLifetime(wrapped) { commands.waitUntilCompleted() }
        framesSinceFlush += 1
        if framesSinceFlush >= 120 {
            framesSinceFlush = 0
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        if let error = commands.error { throw MonitorError.gpu(error.localizedDescription) }
        let counts = Self.copy(histogram, count: 5 * ScopeData.levels)
        let scopes = ScopeData(histogram: Array(counts.prefix(4 * ScopeData.levels)), signal: Array(counts.suffix(ScopeData.levels)),
                               waveform: Self.copy(waveform, count: 4 * columns * ScopeData.waveformRows), waveformColumns: columns,
                               vectorscope: Self.copy(vectorscope, count: ScopeData.vectorscopeSize * ScopeData.vectorscopeSize))
        return MonitorResult(texture: target, clean: clean, scopes: scopes, vectorSpace: flags & 256 != 0 || film != nil ? .bt709 : options.space)
    }

    /// Gives back the memory of the last source. A closed 4K source would otherwise keep several hundred megabytes.
    public func releaseBuffers() {
        lock.withLock {
            ring = TextureRing()
            cleanRing = TextureRing()
            CVMetalTextureCacheFlush(textureCache, 0)
        }
    }

    /// Large photos need a lot of memory, so it is given back as soon as the live picture returns.
    public func releaseStill() { lock.withLock { stillRing = TextureRing(size: 2) } }

    private static func copy(_ buffer: any MTLBuffer, count: Int) -> [UInt32] {
        Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt32.self), count: count))
    }

    private static func makeLUTTexture(size: Int, rgba: [Float], device: any MTLDevice) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw MonitorError.gpu("could not create LUT texture") }
        rgba.map { Float16($0) }.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size), mipmapLevel: 0, slice: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: size * 8, bytesPerImage: size * size * 8)
        }
        return texture
    }
}

/// A few textures used in turn, so the one on screen is not overwritten by the next frame.
struct TextureRing {
    private let size: Int
    private var textures: [any MTLTexture] = []
    private var index = 0

    init(size: Int = 4) { self.size = size }

    mutating func next(width: Int, height: Int, device: any MTLDevice) throws -> any MTLTexture {
        if textures.first?.width != width || textures.first?.height != height {
            textures = try (0..<size).map { _ in try Self.makeTexture(width: width, height: height, device: device) }
        }
        index = (index + 1) % size
        return textures[index]
    }

    static func makeTexture(width: Int, height: Int, device: any MTLDevice) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw MonitorError.gpu("could not create target texture") }
        return texture
    }
}

extension PixelFrame {
    /// Copies a shared BGRA texture.
    public init(_ texture: any MTLTexture) {
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        texture.getBytes(&bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        self.init(width: texture.width, height: texture.height, bgra: bytes)
    }

    public func makeTexture(device: any MTLDevice) throws -> any MTLTexture {
        let texture = try TextureRing.makeTexture(width: width, height: height, device: device)
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bgra, bytesPerRow: width * 4)
        return texture
    }
}
