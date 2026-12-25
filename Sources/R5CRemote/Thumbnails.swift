import AVFoundation
import CameraCore
import FilmScan
import Merging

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

    private final class Negative {
        let image: FilmImage
        init(_ image: FilmImage) { self.image = image }
    }

    /// Small photos of film with linear values, so that a changed recipe shows without reading the file again.
    private let negatives: NSCache<NSString, Negative> = {
        let cache = NSCache<NSString, Negative>()
        // About two and a half megabytes each.
        cache.countLimit = 60
        return cache
    }()
    private let loader = Loader()

    /// One RAW file after the other, because each needs a lot of memory while it is read.
    private actor Loader {
        private let developer = FilmDeveloper()
        func load(_ url: URL, turns: Int) -> FilmImage? { Task.isCancelled ? nil : try? developer.load(url, turns: turns, maxPixelSize: Thumbnails.pixelSize) }
    }

    /// A photo of film as the finished picture. `url` is the file it is developed from.
    func picture(_ url: URL, turns: Int, _ recipe: FilmRecipe) async -> CGImage? {
        let key = Self.key(url, turns)
        var negative = negatives.object(forKey: key)?.image
        if negative == nil {
            negative = await loader.load(url, turns: turns)
            if let negative { negatives.setObject(Negative(negative), forKey: key) }
        } else {
            // While a slider moves, only the last position counts.
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return nil }
        }
        guard let image = negative, !Task.isCancelled else { return nil }
        return await Task.detached(priority: .utility) {
            let ready = FilmAnalyzer.prepare(recipe, image)
            return image.framed(ready.frame, mirrored: ready.isMirrored).developed(FilmModel(ready)).cgImage
        }.value
    }

    /// Another file may get the same name later.
    func forget(_ url: URL) {
        for turns in 0..<4 {
            cache.removeObject(forKey: Self.key(url, turns))
            negatives.removeObject(forKey: Self.key(url, turns))
        }
    }

    private static func firstFrame(_ url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: pixelSize, height: pixelSize)
        return try? await generator.image(at: .zero).image
    }
}
