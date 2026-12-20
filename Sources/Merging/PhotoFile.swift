import CoreImage
import Foundation
import ImageIO

public enum MergeError: Error, Equatable, LocalizedError {
    case tooFew, unreadable(String), sizes, exposures, memory, writing(String), movie(String)

    public var errorDescription: String? {
        switch self {
        case .tooFew: "Merging needs at least two photos on this Mac."
        case .unreadable(let name): "macOS cannot read “\(name)”."
        case .sizes: "The photos have different sizes, so they cannot be merged."
        case .exposures: "These photos all have the same exposure, or do not say how they were exposed, so there is no HDR picture in them."
        case .memory: "There is not enough graphics memory to merge photos of this size."
        case .writing(let name): "“\(name)” could not be written. Check the free space."
        case .movie(let reason): "The movie could not be written: \(reason)"
        }
    }
}

/// A photo in any format macOS can read, developed the same way for a whole series.
struct PhotoFile {
    /// Keeps the colors of a RAW series together, even if the camera judged the light differently for each frame.
    struct WhiteBalance: Equatable { let temperature: Float, tint: Float }

    let url: URL
    let isRAW: Bool
    let properties: [CFString: Any]

    init(_ url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source) as String?
        else { throw MergeError.unreadable(url.lastPathComponent) }
        self.url = url
        isRAW = type.contains("raw") || type == "com.adobe.dng"
        properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    private var exif: [CFString: Any] { properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:] }

    /// Brightness of the exposure in stops, compared with one second at f/1 and ISO 100. `nil` if the file does not say.
    var stops: Double? {
        guard let time = exif[kCGImagePropertyExifExposureTime] as? Double, time > 0 else { return nil }
        // Cameras work in exact thirds of a stop, while files contain the rounded names such as 1/125.
        func thirds(_ value: Double) -> Double { (value * 3).rounded() / 3 }
        let aperture = exif[kCGImagePropertyExifFNumber] as? Double ?? 0, iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Double])?.first ?? 100
        return thirds(log2(time)) - (aperture > 0 ? thirds(2 * log2(aperture)) : 0) + thirds(log2(max(1, iso) / 100))
    }

    func whiteBalance() -> WhiteBalance? {
        guard isRAW, let filter = CIRAWFilter(imageURL: url) else { return nil }
        return WhiteBalance(temperature: filter.neutralTemperature, tint: filter.neutralTint)
    }

    /// `isLinear` leaves out the tone curve, so that values are proportional to the light.
    func image(_ balance: WhiteBalance?, isLinear: Bool = false, maxPixelSize: Int? = nil) throws -> CIImage {
        var result: CIImage?
        if isRAW, let filter = CIRAWFilter(imageURL: url) {
            if let balance {
                filter.neutralTemperature = balance.temperature
                filter.neutralTint = balance.tint
            }
            if isLinear {
                filter.boostAmount = 0
                filter.baselineExposure = 0
                filter.isGamutMappingEnabled = false
                filter.contrastAmount = 0
                filter.sharpnessAmount = 0
            }
            // Adapts to the content of each picture, which would make frames of a series differ.
            filter.localToneMapAmount = 0
            let side = max(filter.nativeSize.width, filter.nativeSize.height)
            if let maxPixelSize, side > 0 { filter.scaleFactor = Float(min(1, Double(maxPixelSize) / side)) }
            result = filter.outputImage
        } else {
            result = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
            if let image = result, let maxPixelSize {
                let factor = Double(maxPixelSize) / max(image.extent.width, image.extent.height)
                if factor < 1 { result = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: factor, kCIInputAspectRatioKey: 1]) }
            }
        }
        guard let result, !result.extent.isEmpty, !result.extent.isInfinite else { throw MergeError.unreadable(url.lastPathComponent) }
        return result.transformed(by: CGAffineTransform(translationX: -result.extent.minX, y: -result.extent.minY))
    }
}
