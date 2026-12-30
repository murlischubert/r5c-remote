import AVFoundation
import CameraCore
import CoreImage
import Foundation

/// How a movie from photos is written.
public struct MovieSettings: Codable, Equatable, Hashable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case hevc = "HEVC", prores = "ProRes 422", proresHQ = "ProRes 422 HQ"
        /// A generous guess of the bytes per pixel and frame, for checking the free space before writing.
        var bytesPerPixel: Double { switch self { case .hevc: 0.3; case .prores: 0.6; case .proresHQ: 0.9 } }
    }

    public enum Size: String, Codable, CaseIterable, Sendable {
        case hd = "HD", uhd = "UHD", eightK = "8K"
        /// The photo is fitted into this box, turned along with it for upright photos.
        public var box: (width: Int, height: Int) { switch self { case .hd: (1920, 1080); case .uhd: (3840, 2160); case .eightK: (7680, 4320) } }
    }

    public enum Order: String, Codable, CaseIterable, Sendable {
        case asTaken = "As taken", reversed = "Reversed", thereAndBack = "There and back"

        /// How many frames the movie has, without listing them.
        public func length(_ count: Int) -> Int { self == .thereAndBack ? max(0, count) + max(0, count - 2) : max(0, count) }

        public func frames(_ count: Int) -> [Int] {
            let count = max(0, count)
            return switch self {
            case .asTaken: Array(0..<count)
            case .reversed: Array((0..<count).reversed())
            // The ends are shown once, so the movie can loop without stopping.
            case .thereAndBack: Array(0..<count) + Array((1..<max(1, count - 1)).reversed())
            }
        }
    }

    public static let frameRates = [1, 2, 4, 6, 8, 10, 12, 15, 24, 25, 30, 50, 60]

    public var framesPerSecond: Int
    public var format: Format
    public var size: Size
    public var order: Order
    /// Takes out jumps of the brightness from photo to photo.
    public var evensLight: Bool

    public init(framesPerSecond: Int = 25, format: Format = .hevc, size: Size = .uhd, order: Order = .asTaken, evensLight: Bool = false) {
        self.evensLight = evensLight
        self.framesPerSecond = framesPerSecond
        self.format = format
        self.size = size
        self.order = order
    }

    /// Settings saved by earlier versions have fewer values.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self), standard = MovieSettings()
        func read<Value: Decodable>(_ key: CodingKeys, _ standard: Value) -> Value { (try? values.decodeIfPresent(Value.self, forKey: key)) ?? standard }
        self.init(framesPerSecond: read(.framesPerSecond, standard.framesPerSecond), format: read(.format, standard.format), size: read(.size, standard.size), order: read(.order, standard.order),
                  evensLight: read(.evensLight, false))
    }

    /// Size of the movie for photos of this shape.
    public func dimensions(photo: (width: Int, height: Int)) -> (width: Int, height: Int) {
        let box = photo.width >= photo.height ? size.box : (width: size.box.height, height: size.box.width)
        let scale = min(1, min(Double(box.width) / Double(max(1, photo.width)), Double(box.height) / Double(max(1, photo.height))))
        // Encoders need even dimensions.
        return (Int(Double(photo.width) * scale) & ~1, Int(Double(photo.height) * scale) & ~1)
    }

    /// About how many bytes the movie takes, rather too many than too few.
    public func estimatedBytes(frames: Int, photo: (width: Int, height: Int)) -> Int64 {
        let size = dimensions(photo: photo)
        return Int64(Double(order.length(frames)) * Double(size.width * size.height) * format.bytesPerPixel) + 50_000_000
    }
}

/// Turns a series of photos into a movie, one photo per frame.
public enum TimeLapse {
    /// `turns` are quarter turns clockwise for each frame, in addition to what the files say.
    /// Returns the photos that could not be read. The one before stays in their place, because one bad file must not cost the movie of a whole night.
    @discardableResult
    public static func write(_ frames: [URL], turns: [Int] = [], to url: URL, settings: MovieSettings = MovieSettings(), progress: @Sendable (Double) -> Void = { _ in }) async throws -> [URL] {
        guard frames.count >= 2 else { throw MergeError.tooFew }
        // A movie can have thousands of photos, so only the first ones decide how all of them are turned.
        var start = frames.prefix(9).enumerated().compactMap { try? PhotoFile($1, turns: turns.indices.contains($0) ? turns[$0] : 0) }
        if start.isEmpty { start = try [frames.lazy.compactMap { try? PhotoFile($0) }.first ?? PhotoFile(frames[0])] }
        let orientation = PhotoFile.commonOrientation(start)
        let balance = start[0].whiteBalance(), largest = max(settings.size.box.width, settings.size.box.height)
        // Some files begin like a photo and end after their header, so only a picture proves that one can be read.
        func picture(_ index: Int, _ size: Int) -> CIImage? { try? PhotoFile(frames[index]).oriented(orientation).image(balance, maxPixelSize: size) }
        guard let first = frames.indices.lazy.compactMap({ picture($0, largest) }).first else { throw MergeError.movie("none of the photos can be read") }
        let fitted = settings.dimensions(photo: (Int(first.extent.width), Int(first.extent.height))), size = CGSize(width: fitted.width, height: fitted.height)
        let maxPixelSize = max(fitted.width, fitted.height)
        let colors: [String: Any] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var output: [String: Any] = [AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height), AVVideoColorPropertiesKey: colors]
        switch settings.format {
        case .hevc:
            output[AVVideoCodecKey] = AVVideoCodecType.hevc
            output[AVVideoCompressionPropertiesKey] = [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoQualityKey: 0.8]
        case .prores: output[AVVideoCodecKey] = AVVideoCodecType.proRes422
        case .proresHQ: output[AVVideoCodecKey] = AVVideoCodecType.proRes422HQ
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: output)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: settings.format == .hevc ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(input) else { throw MergeError.movie("unsupported picture format") }
        writer.add(input)
        guard writer.startWriting() else { throw MergeError.movie(writer.error?.localizedDescription ?? "unknown reason") }
        writer.startSession(atSourceTime: .zero)
        // Measured first, because every photo needs to know the ones around it.
        let evening: [Double] = if settings.evensLight {
            PhotoBrightness.evening(try frames.map { frame in
                try Task.checkCancellation()
                return autoreleasepool { PhotoBrightness.measure(frame) }
            })
        } else { [] }
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false]), space = CGColorSpace(name: CGColorSpace.itur_709)!
        var unreadable = Set<Int>(), last: CIImage?
        do {
            let order = settings.order.frames(frames.count)
            for (index, source) in order.enumerated() {
                let frame = frames[source]
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw MergeError.movie(writer.error?.localizedDescription ?? "unknown reason") }
                    try await Task.sleep(for: .milliseconds(10))
                }
                try autoreleasepool {
                    if let photo = picture(source, maxPixelSize) {
                        last = evening.isEmpty || abs(evening[source]) < 0.01 ? photo : photo.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: evening[source]])
                    } else {
                        unreadable.insert(source)
                        // A few gaps are fine, but a movie of one standing picture is not.
                        if unreadable.count > max(1, frames.count / 2) { _ = try PhotoFile(frame).oriented(orientation).image(balance, maxPixelSize: maxPixelSize) }
                    }
                    // At the very beginning there is no photo before, so the next one takes the place.
                    let image = last ?? order.dropFirst(index + 1).lazy.compactMap { picture($0, maxPixelSize) }.first ?? first
                    // A photo of another shape is fitted in, instead of ending the movie.
                    let scale = min(size.width / image.extent.width, size.height / image.extent.height)
                    let fitted = abs(scale - 1) < 0.002 ? image : image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    let centered = fitted.transformed(by: CGAffineTransform(translationX: ((size.width - fitted.extent.width) / 2).rounded(), y: ((size.height - fitted.extent.height) / 2).rounded()))
                        .composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
                    var buffer: CVPixelBuffer?
                    guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw MergeError.memory }
                    context.render(centered, to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: space)
                    guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(settings.framesPerSecond))) else {
                        throw MergeError.movie(writer.error?.localizedDescription ?? "unknown reason")
                    }
                }
                progress(Double(index + 1) / Double(order.count))
            }
        } catch {
            input.markAsFinished()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(settings.order.length(frames.count)), timescale: CMTimeScale(settings.framesPerSecond)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw MergeError.movie(writer.error?.localizedDescription ?? "unknown reason") }
        return unreadable.sorted().map { frames[$0] }
    }
}
