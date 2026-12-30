import CameraCore
import FilmScan
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// What the app knows about the files of a folder, beyond what the files say themselves. Saved next to them in a hidden file,
/// so that series and stars move along with the folder.
struct FolderRecord: Codable, Equatable {
    struct Series: Codable, Equatable {
        var kind: PhotoSeries.Kind
        var start: Date
    }

    struct File: Codable, Equatable {
        var kind: SessionItem.Kind
        var date: Date
        var detail: String
        var shot: UUID?
        var series: UUID?
        var rating: Int?
        /// Quarter turns clockwise, in addition to what the file says.
        var turns: Int?
        /// What the file was like, to notice if it has been edited or replaced.
        var print: FilePrint?
        /// Set for photos of film. The file itself still shows the negative.
        var film: FilmRecipe?
    }

    static let currentVersion = 1
    var version = currentVersion
    /// Photos of earlier versions of the app have been searched for series.
    var isSearched = false
    var series: [String: Series] = [:]
    var files: [String: File] = [:]
}

/// Tells one photo from another with the same name.
struct FilePrint: Codable, Equatable, Sendable {
    var size: Int64
    /// By the clock of the camera.
    var taken: Date?
    /// Orientation in the file, as in EXIF.
    var orientation: UInt32?

    init?(_ url: URL, _ facts: PhotoFacts?) {
        guard let size = Self.size(url) else { return nil }
        self.size = size
        taken = facts?.date
        orientation = facts?.orientation.rawValue
    }

    static func size(_ url: URL) -> Int64? {
        var info = stat()
        return lstat(url.filePath, &info) == 0 ? info.st_size : nil
    }
}

/// A folder in the list of the browser.
struct PhotoFolder: Identifiable, Equatable, Sendable {
    let url: URL
    let count: Int
    var id: String { url.filePath }
}

/// A file found on the disk.
struct FoundFile: Equatable, Sendable {
    /// What an XMP file says, which other programs may change at any time.
    struct Sidecar: Equatable, Sendable { var rating: Int?, turns: Int? }

    let url: URL
    var kind: SessionItem.Kind
    var date: Date
    var detail = ""
    /// As in the record. A copy of the folder has the same.
    var shot: UUID?
    var series: UUID?
    /// `nil` if nobody has judged the photo.
    var rating: Int?
    var turns = 0
    /// What the file says. Only known if it had to be read.
    var orientation: CGImagePropertyOrientation?
    var print: FilePrint?
    var film: FilmRecipe?
    var sidecar: Sidecar?
}

struct FolderContent: Sendable {
    var files: [FoundFile] = []
    /// By folder, because a copied folder has the same series again.
    var series: [String: [UUID: FolderRecord.Series]] = [:]
    /// Folders that could be read. Files missing in any other folder may still exist.
    var read: Set<String> = []
    /// Photos without a record, in folders that have not been searched for series yet.
    var unsearched: [String: Set<String>] = [:]
    /// Folders on the card of a camera, where nothing is ever changed.
    var cards: Set<String> = []
}

extension URL {
    var filePath: String { path(percentEncoded: false) }
    /// Path of the folder the file is in, without a slash at the end.
    var folderPath: String { (filePath as NSString).deletingLastPathComponent }
}

/// Reads folders with photos and keeps their records. All work happens away from the main thread.
final class PhotoLibrary: @unchecked Sendable {
    static let recordName = ".r5c-remote.json"
    static let rawTypes: Set = ["cr3", "cr2", "crw", "dng"]
    private static let photoTypes: Set = rawTypes.union(["jpg", "jpeg", "heic", "heif", "hif", "tif", "tiff", "png", "exr"])
    /// Includes Cinema RAW Light and MXF, which macOS cannot play by itself.
    static let movieTypes: Set = ["mov", "mp4", "m4v", "crm", "mxf"]

    // Only used on `queue`.
    private let queue = DispatchQueue(label: "r5c.library", qos: .userInitiated)
    private var records: [String: (record: FolderRecord, modified: Date?)] = [:]
    private var unsaved: Set<String> = []
    /// Records that are no longer readable. They are set aside instead of being overwritten.
    private var damaged: Set<String> = []
    private let facts = OSAllocatedUnfairLock(initialState: [String: (modified: Date?, facts: PhotoFacts?)]())
    private let isClosing = OSAllocatedUnfairLock(initialState: false)
    /// Called with a folder in which stars and series cannot be saved.
    let onProblem = OSAllocatedUnfairLock<(@Sendable (String) -> Void)?>(initialState: nil)

    // MARK: - Records

    /// Changes are saved together a moment later, because a burst brings a dozen files per second.
    func change(_ folder: String, _ body: @escaping @Sendable (inout FolderRecord) -> Void) {
        queue.async { [self] in
            _ = record(of: folder)
            // In place, because copying the record of a long series for every photo would take longer and longer.
            body(&records[folder]!.record)
            if unsaved.isEmpty { queue.asyncAfter(deadline: .now() + 1) { self.save() } }
            unsaved.insert(folder)
        }
    }

    /// Saves everything that is still waiting. With `isLast`, a folder that is being read is given up.
    func flush(isLast: Bool = false) {
        if isLast { isClosing.withLock { $0 = true } }
        queue.sync { save() }
    }

    private func record(of folder: String) -> FolderRecord {
        let url = URL(filePath: folder, directoryHint: .isDirectory).appending(path: Self.recordName), modified = Self.modified(url)
        // The record may have been replaced, for example together with the whole folder.
        if let entry = records[folder], unsaved.contains(folder) || entry.modified == modified { return entry.record }
        var record = FolderRecord()
        if FileManager.default.fileExists(atPath: url.filePath) {
            let decoder = JSONDecoder()
            if let data = try? Data(contentsOf: url) {
                if let known = try? decoder.decode(FolderRecord.self, from: data) { record = known } else if (try? decoder.decode(Version.self, from: data)) != nil {
                    // From a later version of the app, which knows things that this one would lose.
                    record.version = .max
                } else { damaged.insert(folder) }
            } else {
                // Not readable at the moment, for example on a network disk. It is still there, so it must not be replaced.
                record.version = .max
            }
        }
        records[folder] = (record, modified)
        return record
    }

    private struct Version: Decodable { let version: Int }

    private func save() {
        for folder in unsaved {
            guard let record = records[folder]?.record, record.version <= FolderRecord.currentVersion else { continue }
            let place = URL(filePath: folder, directoryHint: .isDirectory), url = place.appending(path: Self.recordName)
            if damaged.remove(folder) != nil { _ = try? FileManager.default.replaceItemAt(place.appending(path: ".r5c-remote-damaged.json"), withItemAt: url) }
            if record.files.isEmpty, !record.isSearched { try? FileManager.default.removeItem(at: url) } else if let data = try? JSONEncoder().encode(record) {
                do { try data.write(to: url, options: .atomic) } catch {
                    // The folder is gone together with its photos, so there is nothing to tell.
                    if FileManager.default.fileExists(atPath: folder) { onProblem.withLock { $0 }?(folder) }
                }
            }
            records[folder]?.modified = Self.modified(url)
        }
        unsaved = []
    }

    private static func modified(_ url: URL) -> Date? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return try? fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    // MARK: - Folders

    /// The folder itself and the folders directly inside it, if there are photos in them.
    func folders(in root: URL) async -> [PhotoFolder] {
        await onQueue {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root.filePath)) ?? []
            let inner = names.filter { !$0.hasPrefix(".") }.map { root.appending(path: $0, directoryHint: .isDirectory) }.filter { url in
                // The Photos library and other packages look like folders, but their content is none of our business.
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isReadableKey])
                return values?.isDirectory == true && values?.isPackage != true
            }
            let found = [PhotoFolder(url: root, count: Self.count(names))] + inner.map { url in
                PhotoFolder(url: url, count: Self.count((try? FileManager.default.contentsOfDirectory(atPath: url.filePath)) ?? []))
            }
            // Folders are named after the day, so the latest comes first.
            return found.filter { $0.count > 0 }.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedDescending }
        }
    }

    /// Photos and movies, where RAW and JPEG of the same photo count once.
    private static func count(_ names: [String]) -> Int { Set(names.filter(isMedia).map { ($0 as NSString).deletingPathExtension }).count }

    static func isMedia(_ name: String) -> Bool {
        let type = (name as NSString).pathExtension.lowercased()
        // Files that are still being copied have “.part” in their names.
        return !name.hasPrefix(".") && !name.contains(".part.") && (photoTypes.contains(type) || movieTypes.contains(type))
    }

    /// Memory cards have the folder DCIM at the top, so this also finds card readers that look like ordinary disks. Everything on the card is protected,
    /// also the folders with movies. The folder `own`, where the user saves photos, may be on a disk that has such a folder too.
    static func isCard(_ folder: URL, own: URL) -> Bool {
        guard let volume = try? folder.resourceValues(forKeys: [.volumeURLKey, .volumeIsRootFileSystemKey]), volume.volumeIsRootFileSystem != true, let top = volume.volume,
              let names = try? FileManager.default.contentsOfDirectory(atPath: top.filePath) else { return false }
        return isCard(folder.resolvingSymlinksInPath().pathComponents, volume: top.resolvingSymlinksInPath().pathComponents, content: names, own: own.resolvingSymlinksInPath().pathComponents)
    }

    static func isCard(_ folder: [String], volume: [String], content: [String], own: [String]) -> Bool {
        guard volume.count > 1, folder.starts(with: volume), content.contains(where: { $0.uppercased() == "DCIM" }) else { return false }
        return folder.dropFirst(volume.count).first?.uppercased() == "DCIM" || own.count <= volume.count || !folder.starts(with: own)
    }

    /// Everything in some folders. Files without an entry in the record have to be opened, which takes about a millisecond each.
    func content(of folders: [URL], own: URL, progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async -> FolderContent {
        await onQueue { [self] in
            var result = FolderContent(), unread: [(index: Int, url: URL, entry: FolderRecord.File?, sidecar: Sidecar.Content?)] = []
            for folder in folders {
                let path = folder.filePath.hasSuffix("/") && folder.filePath.count > 1 ? String(folder.filePath.dropLast()) : folder.filePath
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { continue }
                result.read.insert(path)
                if Self.isCard(folder, own: own) { result.cards.insert(path) }
                let record = record(of: path), sidecars = Dictionary(names.filter { $0.lowercased().hasSuffix(".xmp") }.map { (($0 as NSString).deletingPathExtension, $0) }, uniquingKeysWith: { first, _ in first })
                let media = names.filter(Self.isMedia), unknown = media.filter { record.files[$0] == nil }
                if !record.isSearched, !unknown.isEmpty { result.unsearched[path] = Set(unknown) }
                result.series[path] = Dictionary(record.series.compactMap { id, series in UUID(uuidString: id).map { ($0, series) } }, uniquingKeysWith: { first, _ in first })
                let stems = Set(media.filter { !$0.lowercased().hasSuffix(".exr") }.map { ($0 as NSString).deletingPathExtension })
                for name in media {
                    let stem = (name as NSString).deletingPathExtension, type = (name as NSString).pathExtension.lowercased(), url = folder.appending(path: name, directoryHint: .notDirectory)
                    // The measured light of an HDR picture belongs to the picture.
                    if type == "exr", stems.contains(stem) { continue }
                    let sidecar = Self.rawTypes.contains(type) ? sidecars[stem].flatMap { Sidecar.read(folder.appending(path: $0)) } : nil, entry = record.files[name]
                    var file = FoundFile(url: url, kind: entry?.kind ?? (Self.movieTypes.contains(type) ? .movie : MergedName(stem) != nil ? .merged : name.hasPrefix("Still_") ? .still : .photo), date: entry?.date ?? .distantPast)
                    if let entry {
                        (file.detail, file.shot, file.series, file.rating, file.turns, file.print, file.film) = (entry.detail, entry.shot, entry.series, entry.rating, entry.turns ?? 0, entry.print, entry.film)
                        file.orientation = entry.print?.orientation.flatMap(CGImagePropertyOrientation.init)
                    } else { file.date = Self.modified(url) ?? .distantPast }
                    if let sidecar { file.sidecar = .init(rating: sidecar.rating) }
                    // Edited or replaced files have another size. With a rotation from another program, the own orientation of the file has to be known.
                    let isChanged = file.kind == .photo && file.print.map { $0.size != FilePrint.size(url) } == true
                    if entry == nil && file.kind != .movie || isChanged || sidecar?.orientation != nil && file.orientation == nil { unread.append((result.files.count, url, isChanged ? entry : nil, sidecar)) } else if let wanted = sidecar?.orientation.flatMap(CGImagePropertyOrientation.init) {
                        file.sidecar?.turns = file.orientation?.turns(to: wanted)
                    }
                    result.files.append(file)
                }
            }
            for ((index, url, changed, sidecar), facts) in zip(unread, read(unread.map(\.url), progress)) {
                guard let facts else { continue }
                var file = result.files[index]
                if let changed {
                    if let taken = changed.print?.taken, taken == facts.date {
                        // The same photo, edited. If its orientation is different now, somebody has already turned it.
                        if changed.print?.orientation != facts.orientation.rawValue { file.turns = 0 }
                    } else { file = FoundFile(url: url, kind: file.kind, date: facts.date ?? Self.modified(url) ?? .distantPast, detail: facts.summary, rating: facts.rating, sidecar: file.sidecar) }
                } else if file.detail.isEmpty, file.shot == nil {
                    (file.date, file.detail, file.rating) = (facts.date ?? file.date, facts.summary, facts.rating)
                }
                (file.orientation, file.print) = (facts.orientation, FilePrint(url, facts))
                if let wanted = sidecar?.orientation.flatMap(CGImagePropertyOrientation.init) { file.sidecar?.turns = facts.orientation.turns(to: wanted) }
                result.files[index] = file
            }
            return result
        }
    }

    // MARK: - Photos

    /// In the order of `urls`, with `nil` for files that cannot be read.
    func facts(of urls: [URL]) async -> [PhotoFacts?] { await onQueue { [self] in read(urls) { _, _ in } } }

    private func read(_ urls: [URL], _ progress: @escaping @Sendable (Int, Int) -> Void) -> [PhotoFacts?] {
        let results = OSAllocatedUnfairLock(initialState: (facts: [PhotoFacts?](repeating: nil, count: urls.count), done: 0))
        DispatchQueue.concurrentPerform(iterations: urls.count) { index in
            guard !isClosing.withLock({ $0 }) else { return }
            let path = urls[index].filePath, modified = Self.modified(urls[index]), known = facts.withLock { $0[path] }
            let facts = known.flatMap { $0.modified == modified ? $0.facts : nil } ?? PhotoFacts(urls[index])
            self.facts.withLock { $0[path] = (modified, facts) }
            let done = results.withLock { state in
                state.facts[index] = facts
                state.done += 1
                return state.done
            }
            if done.isMultiple(of: 50) || done == urls.count { progress(done, urls.count) }
        }
        return results.withLock { $0.facts }
    }

    private func onQueue<Value: Sendable>(_ body: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { done in queue.async { done.resume(returning: body()) } }
    }
}

/// Name of a merged picture or movie, for example “IMG_0001-HDR” or “IMG_0001-Focus-2”.
struct MergedName: Equatable {
    /// Name of the first photo of the series.
    let first: String
    let kind: PhotoSeries.Kind

    init?(_ stem: String) {
        guard let match = stem.wholeMatch(of: /(.+)-(HDR|Focus|Trails|Timelapse|FocusPull|StopMotion|ExposureRamp|Animation)(-\d+)?/) else { return nil }
        first = String(match.1)
        kind = switch match.2 { case "HDR", "ExposureRamp": .bracket; case "Focus", "FocusPull": .focus; case "StopMotion": .burst; case "Animation": .animation; default: .interval }
    }
}

/// Finds series among photos that were taken without this app, or with a version that did not remember them yet.
enum SeriesFinder {
    struct Frame: Sendable {
        let stem: String
        /// Beginning of the exposure.
        let start: Date
        let seconds: Double
        let stops: Double?
    }

    struct Found: Equatable, Sendable {
        let kind: PhotoSeries.Kind
        let frames: Range<Int>
    }

    /// Longest pause between two photos of a bracket or a burst.
    private static let pause = 3.0
    /// Longest interval of a time-lapse.
    private static let interval = 120.0

    /// `frames` have to be sorted by time. Photos only become a series if there is good evidence, because single photos are often taken in quick succession too.
    static func find(_ frames: [Frame], merged: [MergedName] = []) -> [Found] {
        guard frames.count >= 2 else { return [] }
        let first = Dictionary(merged.map { ($0.first, $0.kind) }, uniquingKeysWith: { first, _ in first })
        var found: [Found] = [], start = 0
        for end in 1...frames.count {
            if end < frames.count, frames[end].start.timeIntervalSince(frames[end - 1].start) - frames[end - 1].seconds <= pause, first[frames[end].stem] == nil { continue }
            found += split(start..<end, frames, first[frames[start].stem])
            start = end
        }
        // What is left may be a time-lapse, which is recognized by its rhythm.
        var isFree = [Bool](repeating: true, count: frames.count)
        for entry in found { for index in entry.frames { isFree[index] = false } }
        var limit = 0
        start = 0
        while start < frames.count {
            if limit <= start {
                limit = start
                while limit < frames.count, isFree[limit] { limit += 1 }
            }
            let end = endOfRhythm(start..<limit, frames)
            if end - start >= 5 { found.append(Found(kind: .interval, frames: start..<end)) }
            start = end - start >= 5 ? end : start + 1
        }
        return found.sorted { $0.frames.lowerBound < $1.frames.lowerBound }
    }

    private static func split(_ run: Range<Int>, _ frames: [Frame], _ known: PhotoSeries.Kind?) -> [Found] {
        guard run.count >= 2 else { return [] }
        // The app has merged a series that begins here.
        if let known, known != .bracket { return [Found(kind: known, frames: run)] }
        let stops = run.map { frames[$0].stops }
        if !stops.contains(nil), Set(stops.map { Int(($0! * 3).rounded()) }).count > 1 {
            // Two brackets in a row look like one, but an exposure that comes again belongs to the next.
            var found: [Found] = [], start = run.lowerBound, seen: Set<Int> = []
            func close(_ end: Int) { if isBracket(start..<end, frames) { found.append(Found(kind: .bracket, frames: start..<end)) } }
            for index in run {
                let value = Int((frames[index].stops! * 3).rounded())
                if !seen.insert(value).inserted {
                    close(index)
                    (start, seen) = (index, [value])
                }
            }
            close(run.upperBound)
            return found
        }
        guard run.count >= 3 else { return [] }
        let average = frames[run.upperBound - 1].start.timeIntervalSince(frames[run.lowerBound].start) / Double(run.count - 1)
        if average - frames[run.lowerBound].seconds < 0.6 { return [Found(kind: .burst, frames: run)] }
        return run.count >= 5 && isRegular(run, frames, limit: pause + frames[run.lowerBound].seconds) ? [Found(kind: .focus, frames: run)] : []
    }

    /// At least three exposures at equal distances.
    private static func isBracket(_ range: Range<Int>, _ frames: [Frame]) -> Bool {
        guard range.count >= 3 else { return false }
        let stops = range.compactMap { frames[$0].stops }.sorted(), steps = zip(stops, stops.dropFirst()).map { $1 - $0 }
        return steps.allSatisfy { abs($0 - steps[0]) < 0.4 }
    }

    /// Photos at equal intervals, give or take a tenth. The first ones set the beat.
    private static func isRegular(_ range: Range<Int>, _ frames: [Frame], limit: Double) -> Bool { endOfRhythm(range, frames, limit: limit) == range.upperBound }

    private static func endOfRhythm(_ range: Range<Int>, _ frames: [Frame], limit: Double = interval) -> Int {
        guard range.count >= 5 else { return range.lowerBound }
        func step(_ index: Int) -> Double { frames[index + 1].start.timeIntervalSince(frames[index].start) }
        let beat = (0..<4).map { step(range.lowerBound + $0) }.sorted()[2]
        guard beat <= limit else { return range.lowerBound }
        var end = range.lowerBound
        while end + 1 < range.upperBound, abs(step(end) - beat) <= max(0.4, beat * 0.1) { end += 1 }
        return end + 1
    }
}
