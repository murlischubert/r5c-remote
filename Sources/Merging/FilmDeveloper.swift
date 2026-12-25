import CoreImage
import FilmScan
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct FilmExport: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Identifiable, Sendable {
        case jpeg = "JPEG", tiff = "TIFF 16 bit"
        public var id: Self { self }
        public var fileExtension: String { self == .jpeg ? "jpg" : "tif" }
    }

    public var format = Format.jpeg
    public var space = FilmModel.Space.sRGB
    /// From 0 to 100.
    public var sharpening = 0.0

    public init(format: Format = .jpeg, space: FilmModel.Space = .sRGB, sharpening: Double = 0) { (self.format, self.space, self.sharpening) = (format, space, sharpening) }
}

/// Reads photos of film with values in proportion to the light, and saves the finished picture. Photos themselves are never changed.
public final class FilmDeveloper: @unchecked Sendable {
    /// Wide enough that no color of a mask or a light source gets lost.
    private static let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    /// The same for all frames, because the camera may judge each one differently. The film base takes care of the light source.
    private static let balance = PhotoFile.WhiteBalance(temperature: 5500, tint: 0)
    /// Core Image contexts can be used from several threads.
    private let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "film"])

    public init() {}

    /// Small enough for quick changes. `turns` are quarter turns clockwise, in addition to what the file says.
    public func load(_ url: URL, turns: Int = 0, maxPixelSize: Int) throws -> FilmImage {
        let image = try PhotoFile(url, turns: turns).image(Self.balance, isLinear: true, guessesHighlights: false, maxPixelSize: maxPixelSize)
        let width = Int(image.extent.width), height = Int(image.extent.height)
        guard width > 0, height > 0 else { throw MergeError.unreadable(url.lastPathComponent) }
        var values = [SIMD4<Float>](repeating: .zero, count: width * height)
        values.withUnsafeMutableBytes { context.render(image, toBitmap: $0.baseAddress!, rowBytes: width * 16, bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: Self.space) }
        return FilmImage(width: width, height: height, pixels: values.map { SIMD3($0.x, $0.y, $0.z) })
    }

    /// Blocks until the file is saved, so do not call it on the main thread.
    public func develop(_ url: URL, turns: Int = 0, _ recipe: FilmRecipe, to output: URL, _ settings: FilmExport, progress: (Double) -> Void = { _ in }) throws {
        let photo = try PhotoFile(url, turns: turns), full = try photo.image(Self.balance, isLinear: true, guessesHighlights: false)
        progress(0.1)
        try Task.checkCancellation()
        let (image, width, height) = Self.framed(full, recipe)
        let rowBytes = width * 8
        guard let memory = malloc(rowBytes * height) else { throw MergeError.memory }
        let data = Data(bytesNoCopy: memory, count: rowBytes * height, deallocator: .free)
        context.render(image, toBitmap: memory, rowBytes: rowBytes, bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAh, colorSpace: Self.space)
        progress(0.5)
        try Task.checkCancellation()

        // In place, because the light and the finished picture need the same room.
        let model = FilmModel(recipe, space: settings.space), rows = Rows(memory: memory)
        DispatchQueue.concurrentPerform(iterations: height) { y in
            let light = rows.memory.advanced(by: y * rowBytes).assumingMemoryBound(to: SIMD4<Float16>.self), picture = UnsafeMutableRawPointer(light).assumingMemoryBound(to: SIMD4<UInt16>.self)
            for x in 0..<width {
                let value = light[x], color = model.display(SIMD3(Float(value.x), Float(value.y), Float(value.z))) * 65535 + 0.5
                picture[x] = SIMD4(UInt16(color.x), UInt16(color.y), UInt16(color.z), 65535)
            }
        }
        progress(0.7)
        try Task.checkCancellation()
        let space = CGColorSpace(name: settings.space.name)!, info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        guard let provider = CGDataProvider(data: data as CFData),
              var result = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: rowBytes, space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MergeError.memory }
        if settings.sharpening > 0 {
            // Finer than the grain would only sharpen the grain.
            let sharp = CIImage(cgImage: result).applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: max(1.2, Double(max(width, height)) / 4000), kCIInputIntensityKey: settings.sharpening / 100 * 1.2]).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            guard let sharpened = context.createCGImage(sharp, from: sharp.extent, format: .RGBA16, colorSpace: space) else { throw MergeError.memory }
            result = sharpened
        }
        progress(0.8)
        try Self.write(result, to: output, settings, photo, recipe)
        progress(1)
    }

    private struct Rows: @unchecked Sendable { let memory: UnsafeMutableRawPointer }

    /// The same geometry as `FilmImage.framed`. Core Image counts rows from the bottom.
    static func framed(_ image: CIImage, _ recipe: FilmRecipe) -> (image: CIImage, width: Int, height: Int) {
        let size = image.extent.size, frame = recipe.frame.valid, part = frame.pixels(Int(size.width), Int(size.height))
        var result = image
        if frame.angle != 0 {
            let turn = CGAffineTransform(translationX: size.width / 2, y: size.height / 2).rotated(by: -frame.angle * .pi / 180).translatedBy(x: -size.width / 2, y: -size.height / 2)
            result = image.clampedToExtent().transformed(by: turn)
        }
        let area = CGRect(x: Double(part.x), y: size.height - Double(part.y + part.height), width: Double(part.width), height: Double(part.height))
        result = result.cropped(to: area).transformed(by: CGAffineTransform(translationX: -area.minX, y: -area.minY))
        if recipe.isMirrored { result = result.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -area.width, y: 0)) }
        return (result, part.width, part.height)
    }

    private static func write(_ image: CGImage, to url: URL, _ settings: FilmExport, _ photo: PhotoFile, _ recipe: FilmRecipe) throws {
        let isTIFF = settings.format == .tiff
        var exif = photo.properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        for key in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace, kCGImagePropertyExifMakerNote] { exif[key] = nil }
        var tiff = (photo.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]).filter { [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright].contains($0.key) }
        tiff[kCGImagePropertyTIFFSoftware] = "R5C Remote"
        tiff[kCGImagePropertyTIFFImageDescription] = "\(recipe.kind.rawValue), \(recipe.film.title)"
        if isTIFF { tiff[kCGImagePropertyTIFFCompression] = 5 }
        let properties: [CFString: Any] = [kCGImagePropertyExifDictionary: exif, kCGImagePropertyTIFFDictionary: tiff, kCGImageDestinationLossyCompressionQuality: 0.95]
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, (isTIFF ? UTType.tiff : .jpeg).identifier as CFString, 1, nil) else { throw MergeError.writing(url.lastPathComponent) }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw MergeError.writing(url.lastPathComponent)
        }
    }
}

extension FilmModel.Space {
    var name: CFString { switch self { case .sRGB: CGColorSpace.sRGB; case .displayP3: CGColorSpace.displayP3; case .adobeRGB: CGColorSpace.adobeRGB1998 } }
}
