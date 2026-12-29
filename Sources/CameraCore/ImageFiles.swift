import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PixelFrame {
    private static let layout = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// Keeps the code values of RGB images unless `space` asks for a conversion. `turns` are quarter turns clockwise.
    public init?(_ image: CGImage, space: CGColorSpace? = nil, turns: Int = 0) {
        let width = turns % 2 == 0 ? image.width : image.height, height = turns % 2 == 0 ? image.height : image.width
        guard width > 0, height > 0 else { return nil }
        let target = space ?? image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: target, bitmapInfo: Self.layout) else { return false }
            context.draw(image, turns: turns)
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
    public static func load(_ url: URL, maxPixelSize: Int, turns: Int = 0) -> PixelFrame? {
        thumbnail(url, maxPixelSize: maxPixelSize, allowsEmbedded: false).flatMap { PixelFrame($0, space: CGColorSpace(name: CGColorSpace.sRGB), turns: turns) }
    }

    /// The same for a picture that is laid over another one: transparent places stay transparent. Colors are multiplied with their opacity.
    public static func loadOverlay(_ url: URL, maxPixelSize: Int, turns: Int = 0) -> PixelFrame? {
        guard let image = thumbnail(url, maxPixelSize: maxPixelSize, allowsEmbedded: false)?.turned(turns, keepsAlpha: true), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let isDrawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return isDrawn ? PixelFrame(width: image.width, height: image.height, bgra: bytes) : nil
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

extension CGContext {
    /// Fills the context with the picture after some quarter turns clockwise.
    fileprivate func draw(_ image: CGImage, turns: Int) {
        let width = Double(image.width), height = Double(image.height)
        switch turns {
        case 1: translateBy(x: 0, y: width)
        case 2: translateBy(x: width, y: height)
        case 3: translateBy(x: height, y: 0)
        default: break
        }
        rotate(by: -Double(turns) * .pi / 2)
        draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
}

extension CGImage {
    /// The picture after some quarter turns clockwise, 0 to 3.
    public func turned(_ turns: Int, keepsAlpha: Bool = false) -> CGImage? {
        guard turns != 0 else { return self }
        let size = turns % 2 == 0 ? (width, height) : (height, width)
        guard let context = CGContext(data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: (keepsAlpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue) else { return nil }
        context.draw(self, turns: turns)
        return context.makeImage()
    }
}

extension CGImagePropertyOrientation {
    private static let circle: [CGImagePropertyOrientation] = [.up, .right, .down, .left]

    /// The orientation after some quarter turns clockwise, `nil` for mirrored pictures, which cameras do not make.
    public func turned(_ turns: Int) -> CGImagePropertyOrientation? { Self.circle.firstIndex(of: self).map { Self.circle[(($0 + turns) % 4 + 4) % 4] } }

    /// Quarter turns clockwise from this orientation to another, 0 to 3.
    public func turns(to other: CGImagePropertyOrientation) -> Int? { (0...3).first { turned($0) == other } }
}

/// What a photo says about itself, read without decoding the picture.
public struct PhotoFacts: Equatable, Sendable {
    /// Start of the exposure, by the clock of the camera.
    public var date: Date?
    public var seconds: Double?
    public var aperture: Double?
    public var iso: Int?
    public var orientation = CGImagePropertyOrientation.up
    /// Stars given in the camera or written into the file by another program.
    public var rating: Int?

    public init() {}

    /// `nil` if macOS cannot read the file.
    public init?(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        self.init(properties: properties)
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil), let text = CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmp:Rating" as CFString) as String? {
            rating = Double(text).flatMap(Self.stars)
        }
    }

    /// From -1 for rejected to five stars, whatever number another program or a damaged file contains.
    public static func stars(_ value: Double) -> Int? { value.isNaN ? nil : Int(max(-1, min(5, value))) }

    /// From the metadata of ImageIO, without stars.
    public init(properties: [CFString: Any]) {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        orientation = (properties[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init) ?? .up
        // Damaged files contain fractions such as 1/0. Only numbers that a camera can have are used.
        func plausible(_ value: Double?, _ range: ClosedRange<Double>) -> Double? { value.flatMap { range.contains($0) ? $0 : nil } }
        seconds = plausible(exif[kCGImagePropertyExifExposureTime] as? Double, 1e-6...1e6)
        aperture = plausible(exif[kCGImagePropertyExifFNumber] as? Double, 0.1...1000)
        iso = plausible((exif[kCGImagePropertyExifISOSpeedRatings] as? [Double])?.first, 1...1e8).map { Int($0) }
        date = (exif[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap {
            Self.date($0, fraction: exif[kCGImagePropertyExifSubsecTimeOriginal] as? String, offset: exif[kCGImagePropertyExifOffsetTimeOriginal] as? String)
        }
    }

    /// Brightness of the exposure in stops, compared with one second at f/1 and ISO 100. `nil` if the file does not say.
    public var stops: Double? {
        guard let seconds else { return nil }
        // Cameras work in exact thirds of a stop, while files contain the rounded names such as 1/125.
        func thirds(_ value: Double) -> Double { (value * 3).rounded() / 3 }
        return thirds(log2(seconds)) - (aperture.map { thirds(2 * log2($0)) } ?? 0) + thirds(log2(max(1, Double(iso ?? 100)) / 100))
    }

    /// For example “ISO 400 · 1/125 · f/4”.
    public var summary: String {
        func short(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) }
        let speed = seconds.map { $0 < 0.3 ? "1/\(Int((1 / $0).rounded()))" : "\(short($0)) s" }
        return [iso.map { "ISO \($0)" }, speed, aperture.map { "f/\(short($0))" }].compactMap(\.self).joined(separator: " · ")
    }

    /// EXIF writes “2026:12:20 18:03:59”, fractions of a second and the time zone as separate texts.
    static func date(_ text: String, fraction: String?, offset: String?) -> Date? {
        let parts = text.split { !$0.isNumber }.compactMap { Int($0) }
        guard parts.count == 6, parts[0] > 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        if let offset, let sign = offset.first, "+-".contains(sign) {
            let numbers = offset.dropFirst().split(separator: ":").compactMap { Int($0) }
            if numbers.count == 2, numbers.allSatisfy({ $0 < 100 }), let zone = TimeZone(secondsFromGMT: (numbers[0] * 60 + numbers[1]) * (sign == "-" ? -60 : 60)) { calendar.timeZone = zone }
        }
        let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4], second: parts[5]))
        return date?.addingTimeInterval(fraction.flatMap { Double("0." + $0.trimmingCharacters(in: .whitespaces)) } ?? 0)
    }
}

/// Brightness of a photo, for following the light of a series and for evening it out.
public enum PhotoBrightness {
    /// The average over a small version, in stops of light. Each part of the picture counts the same, so the sun does not decide everything. `nil` if the file cannot be read.
    public static func measure(_ url: URL) -> Double? {
        let width = 96, height = 64
        guard let image = PixelFrame.thumbnail(url, maxPixelSize: 192), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { memory in
            guard let context = CGContext(data: memory.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        let sum = stride(from: 0, to: pixels.count, by: 4).reduce(0.0) { sum, i in
            sum + log2(0.2126 * light[Int(pixels[i])] + 0.7152 * light[Int(pixels[i + 1])] + 0.0722 * light[Int(pixels[i + 2])] + 0.001)
        }
        return sum / Double(width * height)
    }

    private static let light: [Double] = (0...255).map { code in
        let level = Double(code) / 255
        return level <= 0.04045 ? level / 12.92 : pow((level + 0.055) / 1.055, 2.4)
    }

    /// By how many stops each photo has to become brighter or darker, so that the light changes smoothly. A slow change such as a sunset stays.
    public static func evening(_ brightness: [Double?], reach: Int = 10) -> [Double] {
        brightness.indices.map { index in
            guard let own = brightness[index] else { return 0 }
            // The same number on both sides, or else the ends of a sunset would be pulled towards the middle.
            let reach = min(reach, index, brightness.count - 1 - index)
            var sum = 0.0, weights = 0.0
            for offset in -reach...reach {
                guard let value = brightness[index + offset] else { continue }
                let weight = Double(reach + 1 - abs(offset))
                (sum, weights) = (sum + value * weight, weights + weight)
            }
            return min(1, max(-1, sum / weights - own))
        }
    }
}
