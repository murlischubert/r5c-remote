import CameraCore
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
    private let facts: PhotoFacts
    private(set) var orientation: CGImagePropertyOrientation

    /// `turns` are quarter turns clockwise, in addition to what the file says.
    init(_ url: URL, turns: Int = 0) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source) as String?
        else { throw MergeError.unreadable(url.lastPathComponent) }
        self.url = url
        isRAW = type.contains("raw") || type == "com.adobe.dng"
        properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        facts = PhotoFacts(properties: properties)
        orientation = facts.orientation.turned(turns) ?? facts.orientation
    }

    /// Photos of a series with the same orientation for all. After turning the camera, the EOS R5 C still writes the old one into the
    /// next photo, and frames that are turned differently do not fit together.
    static func series(_ urls: [URL], turns: [Int] = []) throws -> [PhotoFile] {
        var photos = try urls.enumerated().map { try PhotoFile($1, turns: turns.indices.contains($0) ? turns[$0] : 0) }
        let common = commonOrientation(photos)
        for index in photos.indices { photos[index].orientation = common }
        return photos
    }

    /// Most frames are right, and of two the later one.
    static func commonOrientation(_ photos: [PhotoFile]) -> CGImagePropertyOrientation {
        let counts = Dictionary(grouping: photos, by: \.orientation).mapValues(\.count), most = counts.values.max()
        return photos.last { counts[$0.orientation] == most }?.orientation ?? .up
    }

    func oriented(_ orientation: CGImagePropertyOrientation) -> PhotoFile {
        var result = self
        result.orientation = orientation
        return result
    }

    var stops: Double? { facts.stops }

    func whiteBalance() -> WhiteBalance? {
        guard isRAW, let filter = CIRAWFilter(imageURL: url) else { return nil }
        return WhiteBalance(temperature: filter.neutralTemperature, tint: filter.neutralTint)
    }

    /// `isLinear` leaves out the tone curve, so that values are proportional to the light. Clipped places are guessed from the other colors unless `guessesHighlights` is off,
    /// which also changes places that are only bright.
    func image(_ balance: WhiteBalance?, isLinear: Bool = false, guessesHighlights: Bool = true, maxPixelSize: Int? = nil) throws -> CIImage {
        var result: CIImage?
        if isRAW, let filter = CIRAWFilter(imageURL: url) {
            if let balance {
                filter.neutralTemperature = balance.temperature
                filter.neutralTint = balance.tint
            }
            if isLinear {
                filter.boostAmount = 0
                // Otherwise a small amount is taken off everywhere, and a hundredth of the light becomes half of that.
                filter.shadowBias = 0
                filter.isHighlightRecoveryEnabled = guessesHighlights
                filter.baselineExposure = 0
                filter.isGamutMappingEnabled = false
                filter.contrastAmount = 0
                filter.sharpnessAmount = 0
            }
            // Adapts to the content of each picture, which would make frames of a series differ.
            filter.localToneMapAmount = 0
            filter.orientation = orientation
            let side = max(filter.nativeSize.width, filter.nativeSize.height)
            if let maxPixelSize, side > 0 { filter.scaleFactor = Float(min(1, Double(maxPixelSize) / side)) }
            result = filter.outputImage
        } else {
            result = CIImage(contentsOf: url, options: [.applyOrientationProperty: false])?.oriented(orientation)
            if let image = result, let maxPixelSize {
                let factor = Double(maxPixelSize) / max(image.extent.width, image.extent.height)
                if factor < 1 {
                    // Without the pixels beyond the edge, the filter would mix black into the border.
                    let size = CGRect(x: 0, y: 0, width: (image.extent.width * factor).rounded(), height: (image.extent.height * factor).rounded())
                    result = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)).clampedToExtent()
                        .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: factor, kCIInputAspectRatioKey: 1]).cropped(to: size)
                }
            }
        }
        guard let result, !result.extent.isEmpty, !result.extent.isInfinite else { throw MergeError.unreadable(url.lastPathComponent) }
        return result.transformed(by: CGAffineTransform(translationX: -result.extent.minX, y: -result.extent.minY))
    }
}
