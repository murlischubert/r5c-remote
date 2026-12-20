import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PixelFrame {
    private static let layout = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// Keeps the code values of RGB images unless `space` asks for a conversion.
    public init?(_ image: CGImage, space: CGColorSpace? = nil) {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        let target = space ?? image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: target, bitmapInfo: Self.layout) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height, bgra: bytes)
    }

    public init?(imageData: Data) {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image)
    }

    /// Reads every format macOS can decode, including most camera RAW files, in sRGB and upright.
    public static func load(_ url: URL, maxPixelSize: Int) -> PixelFrame? {
        thumbnail(url, maxPixelSize: maxPixelSize, allowsEmbedded: false).flatMap { PixelFrame($0, space: CGColorSpace(name: CGColorSpace.sRGB)) }
    }

    /// With `allowsEmbedded`, a preview stored in the file is used if there is one. That is much faster for RAW.
    public static func thumbnail(_ url: URL, maxPixelSize: Int, allowsEmbedded: Bool = true) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let mode = allowsEmbedded ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            mode: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    }

    public var cgImage: CGImage? {
        guard let provider = CGDataProvider(data: Data(bgra) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: Self.layout), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// `properties` are image metadata, with the keys of ImageIO.
    public func write(to url: URL, as type: UTType, properties: [CFString: Any] = [:]) throws {
        guard let image = cgImage, let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
        }
        CGImageDestinationAddImage(destination, image, properties.merging([kCGImageDestinationLossyCompressionQuality: 0.92]) { $1 } as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url]) }
    }
}
