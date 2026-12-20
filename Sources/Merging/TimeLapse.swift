import AVFoundation
import CoreImage
import Foundation

/// Turns a series of photos into a movie: HEVC with 10 bits, at most UHD wide.
public enum TimeLapse {
    public static let frameRates = [24, 25, 30, 50, 60]
    private static let maxPixelSize = 3840

    /// `turns` are quarter turns clockwise for each frame, in addition to what the files say.
    public static func write(_ frames: [URL], turns: [Int] = [], to url: URL, framesPerSecond: Int, progress: @Sendable (Double) -> Void = { _ in }) async throws {
        guard frames.count >= 2 else { throw MergeError.tooFew }
        // A movie can have thousands of photos, so only the first ones decide how all of them are turned.
        let start = try frames.prefix(9).enumerated().map { try PhotoFile($1, turns: turns.indices.contains($0) ? turns[$0] : 0) }, orientation = PhotoFile.commonOrientation(start)
        let balance = start[0].whiteBalance(), first = try start[0].oriented(orientation).image(balance, maxPixelSize: maxPixelSize)
        // Encoders need even dimensions.
        let size = CGSize(width: Int(first.extent.width) & ~1, height: Int(first.extent.height) & ~1)
        let colors: [String: Any] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height), AVVideoColorPropertiesKey: colors,
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoQualityKey: 0.8],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(input) else { throw MergeError.movie("unsupported picture format") }
        writer.add(input)
        guard writer.startWriting() else { throw MergeError.movie(writer.error?.localizedDescription ?? "unknown reason") }
        writer.startSession(atSourceTime: .zero)
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false]), space = CGColorSpace(name: CGColorSpace.itur_709)!
        do {
            for (index, frame) in frames.enumerated() {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw MergeError.movie(writer.error?.localizedDescription ?? "unknown reason") }
                    try await Task.sleep(for: .milliseconds(10))
                }
                try autoreleasepool {
                    let image = index == 0 ? first : try PhotoFile(frame).oriented(orientation).image(balance, maxPixelSize: maxPixelSize)
                    // A photo of another shape is fitted in, instead of ending the movie.
                    let scale = min(size.width / image.extent.width, size.height / image.extent.height)
                    let fitted = abs(scale - 1) < 0.002 ? image : image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    let centered = fitted.transformed(by: CGAffineTransform(translationX: ((size.width - fitted.extent.width) / 2).rounded(), y: ((size.height - fitted.extent.height) / 2).rounded()))
                        .composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
                    var buffer: CVPixelBuffer?
                    guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw MergeError.memory }
                    context.render(centered, to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: space)
                    guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(framesPerSecond))) else {
                        throw MergeError.movie(writer.error?.localizedDescription ?? "unknown reason")
                    }
                }
                progress(Double(index + 1) / Double(frames.count))
            }
        } catch {
            input.markAsFinished()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames.count), timescale: CMTimeScale(framesPerSecond)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw MergeError.movie(writer.error?.localizedDescription ?? "unknown reason") }
    }
}
