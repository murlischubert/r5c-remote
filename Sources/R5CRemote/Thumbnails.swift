import AVFoundation
import CameraCore

/// Small previews, loaded in the background. Old ones are dropped when memory gets tight.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private nonisolated static let pixelSize = 480

    private final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache = NSCache<NSURL, Entry>()

    private init() { cache.countLimit = 200 }

    func image(for item: SessionItem) async -> CGImage? {
        guard let url = item.url else { return nil }
        if let entry = cache.object(forKey: url as NSURL) { return entry.image }
        let image = item.kind == .movie ? await Self.firstFrame(url) : await Task.detached(priority: .utility) { PixelFrame.thumbnail(url, maxPixelSize: Self.pixelSize) }.value
        if let image { cache.setObject(Entry(image), forKey: url as NSURL) }
        return image
    }

    private static func firstFrame(_ url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: pixelSize, height: pixelSize)
        return try? await generator.image(at: .zero).image
    }
}
