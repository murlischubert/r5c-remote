import CoreImage
import FilmScan
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// JPEG files to hand over, made from photos in any format. Photos themselves are never changed.
public final class PhotoExporter: @unchecked Sendable {
    public struct Settings: Codable, Equatable, Sendable {
        /// Longest side in pixels, `nil` for the full size.
        public var maxPixelSize: Int?
        /// From 0 to 1.
        public var quality: Double
        /// Leaves out where a photo was taken, and the number of the camera and the lens.
        public var isPrivate: Bool

        public init(maxPixelSize: Int? = nil, quality: Double = 0.9, isPrivate: Bool = false) { (self.maxPixelSize, self.quality, self.isPrivate) = (maxPixelSize, quality, isPrivate) }
    }

    private let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "export"])

    public init() {}

    /// Blocks until the file is saved, so do not call it on the main thread. `turns` are quarter turns clockwise, in addition to what the file says.
    public func write(_ url: URL, turns: Int = 0, to output: URL, _ settings: Settings) throws {
        let photo = try PhotoFile(url, turns: turns), image = try photo.image(nil, maxPixelSize: settings.maxPixelSize)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let picture = context.createCGImage(image, from: image.extent.integral, format: .RGBA8, colorSpace: space) else { throw MergeError.memory }
        var exif = photo.properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        for key in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace, kCGImagePropertyExifMakerNote] { exif[key] = nil }
        var tiff = (photo.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:])
            .filter { [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright].contains($0.key) }
        tiff[kCGImagePropertyTIFFSoftware] = "R5C Remote"
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: min(1, max(0.1, settings.quality))]
        if settings.isPrivate {
            for key in [kCGImagePropertyExifBodySerialNumber, kCGImagePropertyExifLensSerialNumber, kCGImagePropertyExifCameraOwnerName] { exif[key] = nil }
        } else if let place = photo.properties[kCGImagePropertyGPSDictionary] { properties[kCGImagePropertyGPSDictionary] = place }
        // The picture is upright already.
        (properties[kCGImagePropertyExifDictionary], properties[kCGImagePropertyTIFFDictionary], properties[kCGImagePropertyOrientation]) = (exif, tiff, 1)
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw MergeError.writing(output.lastPathComponent) }
        CGImageDestinationAddImage(destination, picture, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: output)
            throw MergeError.writing(output.lastPathComponent)
        }
    }
}
