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

    private let cache = NSCache<NSString, Entry>()

    private init() { cache.countLimit = 200 }

    private static func key(_ url: URL, _ turns: Int) -> NSString { "\(turns) \(url.filePath)" as NSString }

    func image(for item: SessionItem) async -> CGImage? {
        guard let url = item.url else { return nil }
        let turns = item.turns, key = Self.key(url, turns)
        if let entry = cache.object(forKey: key) { return entry.image }
        let image = item.kind == .movie ? await Self.firstFrame(url) : await Task.detached(priority: .utility) { PixelFrame.thumbnail(url, maxPixelSize: Self.pixelSize)?.turned(turns) }.value
        if let image { cache.setObject(Entry(image), forKey: key) }
        return image
    }

    /// Another file may get the same name later.
    func forget(_ url: URL) { for turns in 0..<4 { cache.removeObject(forKey: Self.key(url, turns)) } }

    private static func firstFrame(_ url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: pixelSize, height: pixelSize)
        return try? await generator.image(at: .zero).image
    }
}
