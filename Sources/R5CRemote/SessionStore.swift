import AppKit
import CameraCore
import Monitoring
import Observation

/// Photos that belong together, because they were taken in one go.
struct PhotoSeries: Identifiable, Equatable {
    enum Kind: String { case burst = "Burst", bracket = "Exposure Bracket", focus = "Focus Bracket", interval = "Interval Series" }
    let id = UUID()
    let kind: Kind
    let start = Date()
}

struct SessionItem: Identifiable, Equatable {
    enum Kind: Equatable { case photo, still, movie, merged }
    enum State: Equatable {
        case onCard, copying, onMac(URL), failed(String)
    }

    let id = UUID()
    let kind: Kind
    let name: String
    let date: Date
    let detail: String
    /// Where the photo is on the camera, `nil` for files the app made itself.
    let file: CapturedFile?
    /// The same for all files of one photo, such as RAW and JPEG.
    var shot = UUID()
    var series: PhotoSeries.ID?
    var state: State
    /// One to five stars, 0 without a rating, -1 for rejected.
    var rating = 0

    var url: URL? { if case .onMac(let url) = state { url } else { nil } }
    var isRAW: Bool { ["cr3", "cr2", "crw", "dng"].contains((name as NSString).pathExtension.lowercased()) }
}

/// One photo with all its files.
struct Shot: Identifiable, Equatable {
    let id: UUID
    /// The file that is shown. JPEG opens faster than RAW.
    let lead: SessionItem
    let items: [SessionItem]
    var rating: Int { lead.rating }
}

/// A series with its photos, or a single photo.
struct ShotGroup: Identifiable, Equatable {
    let id: UUID
    let series: PhotoSeries?
    let shots: [Shot]
}

enum ShotFilter: Hashable, CaseIterable {
    case all, keepers, stars(Int)
    static let allCases: [ShotFilter] = [.all, .keepers] + (1...5).map(ShotFilter.stars)

    var label: String {
        switch self {
        case .all: "All"
        case .keepers: "Without rejected"
        case .stars(let count): String(repeating: "★", count: count) + (count < 5 ? " and more" : "")
        }
    }

    func admits(_ rating: Int) -> Bool {
        switch self {
        case .all: true
        case .keepers: rating >= 0
        case .stars(let count): rating >= count
        }
    }
}

/// Everything captured since launch, and where files are saved.
@MainActor
@Observable
final class SessionStore {
    /// Newest first. Never shortened, because a time-lapse needs all its photos.
    private(set) var items: [SessionItem] = [] { didSet { sorted = nil } }
    private(set) var series: [PhotoSeries.ID: PhotoSeries] = [:]
    var filter = ShotFilter.all { didSet { sorted = nil } }
    /// Computed when a view asks for it, not for every file that arrives.
    @ObservationIgnored private var sorted: (groups: [ShotGroup], sections: [ShotGroup])?
    /// Series that only show their first photo.
    var collapsed: Set<PhotoSeries.ID> = []
    var folder: URL { didSet { defaults.set(folder.path(percentEncoded: false), forKey: "folder") } }
    var copiesPhotos: Bool { didSet { defaults.set(copiesPhotos, forKey: "copiesPhotos") } }
    /// Shows every new photo in the viewer as soon as it has been copied.
    var showsNewPhotos: Bool { didSet { defaults.set(showsNewPhotos, forKey: "showsNewPhotos") } }
    var codec: MovieRecorder.Codec { didSet { defaults.set(codec.rawValue, forKey: "codec") } }
    /// Format of merged photos.
    var mergesToJPEG: Bool { didSet { defaults.set(mergesToJPEG, forKey: "mergesToJPEG") } }
    @ObservationIgnored private let defaults: UserDefaults
    /// Names that have been handed out, also if their file does not exist yet.
    @ObservationIgnored private var reserved: Set<String> = []

    init(defaults: UserDefaults) {
        self.defaults = defaults
        folder = defaults.string(forKey: "folder").map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.picturesDirectory.appending(path: "R5C Remote", directoryHint: .isDirectory)
        copiesPhotos = defaults.object(forKey: "copiesPhotos") as? Bool ?? true
        showsNewPhotos = defaults.bool(forKey: "showsNewPhotos")
        codec = defaults.string(forKey: "codec").flatMap(MovieRecorder.Codec.init) ?? .hevc
        mergesToJPEG = defaults.bool(forKey: "mergesToJPEG")
    }

    // MARK: - List

    /// `shot` is the photo this file belongs to, if another file of it is already in the list.
    @discardableResult
    func add(_ kind: SessionItem.Kind, name: String, date: Date = Date(), detail: String, file: CapturedFile? = nil, shot: UUID? = nil, series: PhotoSeries.ID? = nil,
             state: SessionItem.State) -> SessionItem.ID {
        var item = SessionItem(kind: kind, name: name, date: date, detail: detail, file: file, state: state)
        item.series = series
        if let shot {
            item.shot = shot
            item.rating = items.first { $0.shot == shot }?.rating ?? 0
        }
        items.insert(item, at: 0)
        return item.id
    }

    func begin(_ kind: PhotoSeries.Kind) -> PhotoSeries.ID {
        let new = PhotoSeries(kind: kind)
        series[new.id] = new
        return new.id
    }

    func update(_ id: SessionItem.ID, _ state: SessionItem.State) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
        if items[index].rating != 0 { Sidecar.write(items[index]) }
    }

    /// Removes entries from the list. Files are never deleted.
    func remove(shot id: UUID) { items.removeAll { $0.shot == id } }

    /// In the order of `ids`. Entries that have been removed are left out.
    func states(of ids: [SessionItem.ID]) -> [SessionItem.State] {
        let wanted = Set(ids), found = Dictionary(items.lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { found[$0] }
    }

    /// Photos of a series in the order they were taken, without merged results.
    func shots(of id: PhotoSeries.ID) -> [Shot] {
        Self.shots(items.reversed().filter { $0.series == id && $0.kind == .photo })
    }

    /// Everything the filmstrip shows, in order.
    var visibleShots: [Shot] { groups.flatMap { group in group.series.map { collapsed.contains($0.id) } == true ? Array(group.shots.prefix(1)) : group.shots } }

    private static func shots(_ items: [SessionItem]) -> [Shot] {
        var order: [UUID] = [], files: [UUID: [SessionItem]] = [:]
        for item in items {
            if files[item.shot] == nil { order.append(item.shot) }
            files[item.shot, default: []].append(item)
        }
        return order.map { id in Shot(id: id, lead: files[id]!.first { !$0.isRAW } ?? files[id]![0], items: files[id]!) }
    }

    /// Photos in the order they were taken, with series kept together.
    var groups: [ShotGroup] { arranged.groups }
    /// The same for the grid, where single photos between two series share one section.
    var sections: [ShotGroup] { arranged.sections }

    private var arranged: (groups: [ShotGroup], sections: [ShotGroup]) {
        // Read in any case, so that views notice changes.
        let items = items, filter = filter
        if let sorted { return sorted }
        var order: [UUID] = [], members: [UUID: [Shot]] = [:]
        for shot in Self.shots(items.reversed()) where filter.admits(shot.rating) {
            let key = shot.lead.series ?? shot.id
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(shot)
        }
        let groups = order.map { ShotGroup(id: $0, series: series[$0], shots: members[$0]!) }
        var sections: [ShotGroup] = [], singles: [Shot] = []
        func closeSingles() {
            if let first = singles.first { sections.append(ShotGroup(id: first.id, series: nil, shots: singles)) }
            singles = []
        }
        for group in groups {
            if group.series == nil { singles += group.shots } else {
                closeSingles()
                sections.append(group)
            }
        }
        closeSingles()
        sorted = (groups, sections)
        return (groups, sections)
    }

    // MARK: - Ratings

    func rate(shot id: UUID, _ rating: Int) {
        for index in items.indices where items[index].shot == id {
            items[index].rating = rating
            Sidecar.write(items[index])
        }
    }

    // MARK: - Files

    /// A free path in today's folder, which is created if needed. Existing files are never overwritten.
    func destination(for name: String) throws -> URL {
        let day = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let target = folder.appending(path: day, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension, type = (name as NSString).pathExtension
        var url = target.appending(path: name), number = 2
        while reserved.contains(url.path(percentEncoded: false)) || FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = target.appending(path: "\(base)-\(number).\(type)")
            number += 1
        }
        reserved.insert(url.path(percentEncoded: false))
        return url
    }

    /// Gives back a name that was not used after all.
    func release(_ url: URL) { reserved.remove(url.path(percentEncoded: false)) }

    func openFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    /// Free space where files are saved, `nil` if it cannot be determined. Asking the system can take a moment.
    func freeBytes() async -> Int64? { await Self.freeBytes(at: folder) }

    @concurrent
    private nonisolated static func freeBytes(at folder: URL) async -> Int64? {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path(percentEncoded: false)), place.pathComponents.count > 1 { place.deleteLastPathComponent() }
        guard let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        return usableBytes(important: values.volumeAvailableCapacityForImportantUsage, plain: values.volumeAvailableCapacity)
    }

    /// For other volumes than the startup disk, macOS may report 0 instead of the first value.
    nonisolated static func usableBytes(important: Int64?, plain: Int?) -> Int64? {
        if let important, important > 0 { return important }
        return plain.map(Int64.init)
    }
}

/// Stars next to RAW files, in the format that Lightroom, Bridge and Capture One read. The photos themselves are never changed.
enum Sidecar {
    static func text(_ rating: Int) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:CreatorTool="R5C Remote" xmp:Rating="\(rating)"/>
         </rdf:RDF>
        </x:xmpmeta>

        """
    }

    static func url(for photo: URL) -> URL { photo.deletingPathExtension().appendingPathExtension("xmp") }

    static func write(_ item: SessionItem) {
        guard item.isRAW, let url = item.url.map(url(for:)) else { return }
        if let existing = try? String(contentsOf: url, encoding: .utf8) {
            // Another program has added its own settings, which must not get lost.
            guard (-1...5).contains(where: { text($0) == existing }) else { return }
        } else if item.rating == 0 || FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return }
        try? Data(text(item.rating).utf8).write(to: url, options: .atomic)
    }
}
