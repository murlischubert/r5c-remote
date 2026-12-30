import AppKit
import CameraCore
import FilmScan
import ImageIO
import Monitoring
import Observation

/// Photos that belong together, because they were taken in one go.
struct PhotoSeries: Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable { case burst = "Burst", bracket = "Exposure Bracket", focus = "Focus Bracket", interval = "Interval Series", animation = "Stop Motion" }
    var id = UUID()
    var kind: Kind
    var start = Date()
}

struct SessionItem: Identifiable, Equatable {
    enum Kind: String, Codable { case photo, still, movie, merged }
    enum State: Equatable {
        case onCard, copying, onMac(URL), failed(String)
    }

    let id = UUID()
    let kind: Kind
    /// On the camera, or on this Mac once the photo has got a name of its own there.
    var name: String
    let date: Date
    let detail: String
    /// Where the photo is on the camera, `nil` for files the app made itself or found in a folder.
    let file: CapturedFile?
    /// The same for all files of one photo, such as RAW and JPEG.
    var shot = UUID()
    var series: PhotoSeries.ID?
    var state: State { didSet { folder = url?.folderPath } }
    /// One to five stars, 0 without a rating, -1 for rejected.
    var rating = 0
    /// Quarter turns clockwise, in addition to what the file says.
    var turns = 0 { didSet { if turns != oldValue, let film { self.film?.frame = film.frame.turned(turns - oldValue) } } }
    /// What the file says, once it has been read.
    var orientation: CGImagePropertyOrientation?
    var print: FilePrint?
    /// How the film in the photo is turned into a picture, `nil` for ordinary photos. The same for all files of one photo.
    var film: FilmRecipe?
    /// Was already there when the folder was opened.
    var isFromDisk = false
    private(set) var folder: String?

    init(kind: Kind, name: String, date: Date, detail: String, file: CapturedFile?, state: State) {
        self.kind = kind
        self.name = name
        self.date = date
        self.detail = detail
        self.file = file
        self.state = state
        folder = url?.folderPath
    }

    var url: URL? { if case .onMac(let url) = state { url } else { nil } }
    var isRAW: Bool { PhotoLibrary.rawTypes.contains((name as NSString).pathExtension.lowercased()) }
    var isBusy: Bool { state == .copying }
    /// How the picture is shown.
    var shownOrientation: CGImagePropertyOrientation? { orientation?.turned(turns) }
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
    /// Set for the first group of a day, if photos of several days are shown.
    var day: Date?
}

/// Which photos the filmstrip and the grid show.
enum Place: Hashable {
    /// Everything since the app was started, wherever it was saved.
    case session
    /// The folder of today, where new photos are saved.
    case today
    case folder(URL)
    /// All folders of the list.
    case all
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

/// The photos of this session and of the opened folder, and where files are saved.
@MainActor
@Observable
final class SessionStore {
    /// Newest first: photos of this session, then those found in the opened folder. Never shortened, because a time-lapse needs all its photos.
    private(set) var items: [SessionItem] = [] { didSet { sorted = nil } }
    private(set) var series: [PhotoSeries.ID: PhotoSeries] = [:] { didSet { sorted = nil } }
    var filter = ShotFilter.all { didSet { sorted = nil } }
    private(set) var place = Place.today { didSet { sorted = nil } }
    /// Folders with photos, the latest first.
    private(set) var folders: [PhotoFolder] = [] { didSet { sorted = nil } }
    /// Another folder than the one where files are saved.
    private(set) var browsed: URL? { didSet { sorted = nil } }
    /// Files that have been read and that have to be, while a large folder is being opened.
    private(set) var reading: (done: Int, total: Int)?
    /// Computed when a view asks for it, not for every file that arrives.
    @ObservationIgnored private var sorted: (groups: [ShotGroup], sections: [ShotGroup])?
    /// Series that only show their first photo.
    var collapsed: Set<PhotoSeries.ID> = []
    var folder: URL {
        didSet {
            defaults.set(folder.filePath, forKey: "folder")
            if folder != oldValue, browsed == nil { open(.today) }
        }
    }
    var copiesPhotos: Bool { didSet { defaults.set(copiesPhotos, forKey: "copiesPhotos") } }
    /// Shows every new photo in the viewer as soon as it has been copied.
    var showsNewPhotos: Bool {
        get { newPhotosChoice ?? opensPhotosForJob }
        set { newPhotosChoice = newValue }
    }
    /// What somebody has chosen, for every job. Until then, the job decides.
    private var newPhotosChoice: Bool? { didSet { defaults.set(newPhotosChoice, forKey: "showsNewPhotos") } }
    /// The job is about seeing every photo large, seconds after the release.
    var opensPhotosForJob = false
    var codec: MovieRecorder.Codec { didSet { defaults.set(codec.rawValue, forKey: "codec") } }
    /// What new photos are called.
    var naming = FileNaming() { didSet { if naming != oldValue { defaults.set(try? JSONEncoder().encode(naming), forKey: "naming") } } }
    /// Running numbers that have been used, by folder and beginning of the name, so that a folder is only searched once.
    @ObservationIgnored private var numbers: [String: Int] = [:]
    /// Format of merged photos.
    var mergesToJPEG: Bool { didSet { defaults.set(mergesToJPEG, forKey: "mergesToJPEG") } }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let library = PhotoLibrary()
    /// Moves a file to the Trash and returns its new place.
    @ObservationIgnored private let trash: @Sendable (URL) throws -> URL
    /// Names that have been handed out, also if their file does not exist yet.
    @ObservationIgnored private var reserved: Set<String> = []
    /// Counts changes by the user, because the result of reading a folder may be older than them.
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var hasOpened = false
    /// The latest folder was opened because there was nothing from today.
    @ObservationIgnored private var isWaitingForToday = false
    @ObservationIgnored private var readingToken = 0
    @ObservationIgnored private var counting: Task<Void, Never>?
    /// Series whose first photo has been compared with the next one.
    @ObservationIgnored private var aligned: Set<PhotoSeries.ID> = []
    /// Folders on the card of a camera that have been opened. Nothing is written, changed or deleted there.
    private(set) var cards: Set<String> = []
    /// The folder each photo and series belongs to. In a copy of the folder, the record has the same numbers again, but they are other photos.
    @ObservationIgnored private var owners: [UUID: String] = [:]
    /// Numbers of a copied folder as they are used here, and back again as they are in its record.
    @ObservationIgnored private var renamed: [String: UUID] = [:]
    @ObservationIgnored private var recorded: [UUID: UUID] = [:]

    init(defaults: UserDefaults, trash: (@Sendable (URL) throws -> URL)? = nil) {
        self.defaults = defaults
        self.trash = trash ?? { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            return result as URL? ?? url
        }
        folder = defaults.string(forKey: "folder").map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.picturesDirectory.appending(path: "R5C Remote", directoryHint: .isDirectory)
        copiesPhotos = defaults.object(forKey: "copiesPhotos") as? Bool ?? true
        newPhotosChoice = defaults.object(forKey: "showsNewPhotos") as? Bool
        codec = defaults.string(forKey: "codec").flatMap(MovieRecorder.Codec.init) ?? .hevc
        mergesToJPEG = defaults.bool(forKey: "mergesToJPEG")
        naming = defaults.data(forKey: "naming").flatMap { try? JSONDecoder().decode(FileNaming.self, from: $0) } ?? FileNaming()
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
            if let other = items.first(where: { $0.shot == shot }) { (item.rating, item.turns, item.film) = (other.rating, other.turns, other.film) }
        }
        // What is made from photos of another day belongs to them, not to this session.
        item.isFromDisk = kind != .photo && series != nil && !items.contains { $0.series == series && !$0.isFromDisk }
        items.insert(item, at: item.isFromDisk ? items.firstIndex(where: \.isFromDisk) ?? items.count : 0)
        record(item)
        if isWaitingForToday, !item.isFromDisk, series == nil || series != pinned || !items.contains(where: { $0.series == series && $0.isFromDisk }) { open(.today) }
        return item.id
    }

    /// The animation that somebody works on. Its frames stay in the list, whatever folder is on the screen.
    @ObservationIgnored var pinned: PhotoSeries.ID?

    func begin(_ kind: PhotoSeries.Kind) -> PhotoSeries.ID {
        let new = PhotoSeries(kind: kind)
        series[new.id] = new
        return new.id
    }

    /// `facts` are what the file says, for a photo that has just been copied.
    func update(_ id: SessionItem.ID, _ state: SessionItem.State, facts: PhotoFacts? = nil, print: FilePrint? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
        // The list shows the same name as the Finder.
        if case .onMac(let url) = state, items[index].file != nil, naming.template != .camera { items[index].name = url.lastPathComponent }
        if let facts { items[index].orientation = facts.orientation }
        if let print { items[index].print = print }
        if items[index].rating != 0 || items[index].turns != 0 { writeSidecar(items[index]) }
        record(items[index])
        if let series = items[index].series, facts != nil { alignFirst(of: series) }
    }

    /// In the order of `ids`. Entries that have been removed are left out.
    func states(of ids: [SessionItem.ID]) -> [SessionItem.ID: SessionItem.State] {
        let wanted = Set(ids)
        return Dictionary(items.lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
    }

    /// Photos of a series in the order they were taken, without merged results.
    func shots(of id: PhotoSeries.ID) -> [Shot] {
        Self.shots(items.reversed().filter { $0.series == id && $0.kind == .photo })
    }

    func shots(_ ids: Set<UUID>) -> [Shot] { Self.shots(items.reversed().filter { ids.contains($0.shot) }) }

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
        let items = items, filter = filter, place = place, known = series, shown = shownFolders
        if let sorted { return sorted }
        // A series that goes on after midnight stays in the folder of the day it began, and is still shown with today's photos.
        let showsSession = place == .today || place == .session, today = shown.contains(todayPath)
        let visible = items.filter { item in !item.isFromDisk && showsSession || place != .session && (item.folder.map(shown.contains) ?? today) }
        var order: [UUID] = [], members: [UUID: [Shot]] = [:]
        for shot in Self.shots(visible.reversed()) where filter.admits(shot.rating) {
            let key = shot.lead.series ?? shot.id
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(shot)
        }
        // Results whose photos are not here are no series.
        var groups = order.flatMap { key in
            let shots = members[key]!
            return known[key] != nil && shots.contains { $0.lead.kind == .photo } ? [ShotGroup(id: key, series: known[key], shots: shots)] : shots.map { ShotGroup(id: $0.id, series: nil, shots: [$0]) }
        }
        if place == .all {
            var last: Date?
            for index in groups.indices {
                let day = Calendar.current.startOfDay(for: groups[index].shots[0].lead.date)
                if day != last { groups[index].day = day }
                last = day
            }
        }
        var sections: [ShotGroup] = [], singles: [Shot] = [], day: Date?
        func closeSingles() {
            if let first = singles.first { sections.append(ShotGroup(id: first.id, series: nil, shots: singles, day: day)) }
            (singles, day) = ([], nil)
        }
        for group in groups {
            if group.series == nil {
                if group.day != nil { closeSingles() }
                if singles.isEmpty { day = group.day }
                singles += group.shots
            } else {
                closeSingles()
                sections.append(group)
            }
        }
        closeSingles()
        sorted = (groups, sections)
        return (groups, sections)
    }

    // MARK: - Folders

    /// Where the list of folders begins.
    var root: URL { browsed ?? folder }
    private var todayPath: String { Self.path(of: todayFolder) }
    private var todayFolder: URL { folder.appending(path: Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()), directoryHint: .isDirectory) }
    private static func path(of folder: URL) -> String { folder.filePath.count > 1 && folder.filePath.hasSuffix("/") ? String(folder.filePath.dropLast()) : folder.filePath }

    private var shownFolders: Set<String> {
        switch place {
        case .session: []
        case .today: [todayPath]
        case .folder(let url): [Self.path(of: url)]
        case .all: Set(folders.map { Self.path(of: $0.url) } + (browsed == nil ? [todayPath] : []))
        }
    }

    /// Whether the photos of this folder are on the screen.
    func shows(_ url: URL) -> Bool { place == .session || shownFolders.contains(Self.path(of: url)) }

    /// Opens a folder below the one where files are saved.
    func show(_ url: URL) {
        if browsed != nil { (browsed, folders) = (nil, []) }
        open(.folder(url))
    }

    func isToday(_ url: URL) -> Bool { Self.path(of: url) == todayPath }
    var todayCount: Int { folders.first { isToday($0.url) }?.count ?? 0 }

    /// Shows the photos of another place.
    func open(_ new: Place) {
        isWaitingForToday = false
        place = if case .folder(let url) = new, isToday(url) { .today } else { new }
        if place == .today { browsed = nil }
        refresh()
    }

    /// Another folder than the one where files are saved, for example on a card. `nil` goes back.
    func browse(_ url: URL?) {
        // On a card, the photos are one level deeper.
        let photos = url?.appending(path: "DCIM", directoryHint: .isDirectory), opened = photos.flatMap { FileManager.default.fileExists(atPath: $0.filePath) ? $0 : nil } ?? url
        browsed = opened.flatMap { Self.path(of: $0) == Self.path(of: folder) ? nil : $0 }
        folders = []
        open(url == nil ? .today : .all)
    }

    /// Makes sure that photos about to be taken can be seen.
    func showNewPhotos() {
        if browsed != nil { return browse(nil) }
        if case .folder = place { open(.today) }
    }

    /// Reads the folders again, because other programs may have changed them.
    func refresh() {
        opening?.cancel()
        opening = Task { await read() }
    }

    /// Waits until the folder has been read.
    func opened() async {
        while let task = opening {
            await task.value
            if task == opening { return }
        }
    }

    private func read() async {
        while !Task.isCancelled {
            let start = edits, root = root
            let list = await library.folders(in: root)
            guard !Task.isCancelled else { return }
            if folders != list { folders = list }
            // Opening the app shows the latest photos, also if none have been taken today.
            if !hasOpened, place == .today, !items.contains(where: { $0.folder == nil || $0.folder == todayPath }), todayCount == 0, let latest = list.first {
                place = .folder(latest.url)
                isWaitingForToday = true
            }
            hasOpened = true
            let urls: [URL] = switch place {
            case .session: []
            case .today: [todayFolder]
            case .folder(let url): [url]
            case .all: list.map(\.url)
            }
            readingToken += 1
            let token = readingToken
            let content = await library.content(of: urls, own: folder) { [weak self] done, total in
                // Small folders are there at once, so a progress would only flicker.
                if total >= 200 { Task { @MainActor in if self?.readingToken == token { self?.reading = (done, total) } } }
            }
            // Numbers that arrive from now on are too late.
            readingToken += 1
            reading = nil
            guard !Task.isCancelled else { return }
            guard edits == start else { continue }
            show(content)
            for (path, names) in content.unsearched where (path as NSString).deletingLastPathComponent == Self.path(of: folder) && Self.isDay(path) {
                await findSeries(in: path, among: names)
                guard !Task.isCancelled else { return }
            }
            return
        }
    }

    /// Folders made by this app are named like “2026-12-20”.
    private static func isDay(_ path: String) -> Bool { (path as NSString).lastPathComponent.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil }

    private func show(_ content: FolderContent) {
        let found = Dictionary(content.files.map { ($0.url.filePath, $0) }, uniquingKeysWith: { first, _ in first })
        // Never forgotten, because a merge may still be about to save its result when another folder is opened.
        if !content.cards.isSubset(of: cards) { cards.formUnion(content.cards) }
        var kept: [SessionItem] = [], known: Set<String> = [], shots: [String: UUID] = [:], sidecars: [UUID: FoundFile.Sidecar] = [:]
        for item in items {
            if let url = item.url {
                let file = found[url.filePath]
                // Deleted or moved by another program. A folder that cannot be read says nothing about its files.
                let isPinned = item.series != nil && item.series == pinned && FileManager.default.fileExists(atPath: url.filePath)
                if file == nil, !isPinned, item.isFromDisk || content.read.contains(url.folderPath) && !FileManager.default.fileExists(atPath: url.filePath) {
                    Thumbnails.shared.forget(url)
                    continue
                }
                if let sidecar = file?.sidecar { sidecars[item.shot] = sidecar }
                known.insert(url.filePath)
                if item.kind == .photo { shots[url.deletingPathExtension().filePath] = item.shot }
            }
            kept.append(item)
        }
        var new: [SessionItem] = []
        for file in content.files where !known.contains(file.url.filePath) && !reserved.contains(file.url.filePath) {
            let folder = file.url.folderPath
            var item = SessionItem(kind: file.kind, name: file.url.lastPathComponent, date: file.date, detail: file.detail, file: nil, state: .onMac(file.url))
            if file.kind == .photo {
                let stem = file.url.deletingPathExtension().filePath
                item.shot = file.shot.map { local($0, in: folder) } ?? shots[stem] ?? item.shot
                shots[stem] = shots[stem] ?? item.shot
            }
            if let id = file.series, let entry = content.series[folder]?[id] {
                let id = local(id, in: folder)
                if series[id] == nil { series[id] = PhotoSeries(id: id, kind: entry.kind, start: entry.start) }
                item.series = id
            }
            (item.rating, item.turns, item.orientation, item.print, item.film, item.isFromDisk) = (file.rating ?? 0, file.turns, file.orientation, file.print, file.film, true)
            if let sidecar = file.sidecar { sidecars[item.shot] = sidecar }
            new.append(item)
        }
        // Without an XMP file, any file of a photo can have the stars.
        let judged = Dictionary(new.filter { $0.rating != 0 }.map { ($0.shot, $0.rating) }, uniquingKeysWith: { first, _ in first })
        for index in new.indices { new[index].rating = judged[new[index].shot] ?? 0 }
        let disk = (kept.filter(\.isFromDisk) + new).sorted { $0.date != $1.date ? $0.date > $1.date : $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        var result = kept.filter { !$0.isFromDisk } + disk
        // Stars and turns of an XMP file count for the JPEG of the same photo too, because that is the one on the screen.
        for index in result.indices {
            guard let sidecar = sidecars[result[index].shot] else { continue }
            if let rating = sidecar.rating { result[index].rating = rating }
            if let turns = sidecar.turns { result[index].turns = turns }
        }
        if result != items { items = result }
    }

    /// The number of a photo or a series from the record of a folder. If another folder uses it already, this one is a copy and gets its own.
    private func local(_ id: UUID, in folder: String) -> UUID {
        let key = folder + "|" + id.uuidString
        if let known = renamed[key] { return known }
        var own = id
        if let owner = owners[id], owner != folder {
            own = UUID()
            recorded[own] = id
        }
        owners[own] = folder
        renamed[key] = own
        return own
    }

    // MARK: - Records

    /// Remembers what the app knows about a file. Photos that are only on the card have no record.
    private func record(_ item: SessionItem) {
        guard let url = item.url, let folder = item.folder, !cards.contains(folder) else { return }
        for id in [item.shot, item.series].compactMap(\.self) where owners[id] == nil { owners[id] = folder }
        let name = url.lastPathComponent, series = item.series.flatMap { self.series[$0] }, id = series.map { recorded[$0.id] ?? $0.id }
        let entry = FolderRecord.File(kind: item.kind, date: item.date, detail: item.detail, shot: recorded[item.shot] ?? item.shot, series: id, rating: item.rating == 0 ? nil : item.rating, turns: item.turns == 0 ? nil : item.turns, print: item.print, film: item.film)
        library.change(folder) { record in
            record.files[name] = entry
            if let series, let id { record.series[id.uuidString] = .init(kind: series.kind, start: series.start) }
        }
        recount()
    }

    private func forgetRecords(_ urls: [URL]) {
        for (folder, files) in Dictionary(grouping: urls, by: \.folderPath) where !cards.contains(folder) {
            let names = files.map(\.lastPathComponent)
            library.change(folder) { record in
                for name in names { record.files[name] = nil }
                let used = Set(record.files.values.compactMap { $0.series?.uuidString })
                record.series = record.series.filter { used.contains($0.key) }
            }
        }
    }

    /// Writes everything down before the app quits.
    func close() {
        opening?.cancel()
        library.flush(isLast: true)
    }

    func saveRecords() { library.flush() }

    /// Tells about a folder in which stars, series and film recipes cannot be saved.
    func onProblem(_ tell: @escaping @Sendable (String) -> Void) { library.onProblem.withLock { $0 = tell } }

    // MARK: - Ratings and orientation

    func rate(shot id: UUID, _ rating: Int) { rate([id], rating) }

    func rate(_ shots: Set<UUID>, _ rating: Int) {
        // A star changes no order, and without a filter also not what is shown. So with thousands of photos, only the ones concerned are put in again.
        let before = filter == .all ? sorted : nil
        change(shots) { $0.rating = rating }
        guard let before, !shots.isEmpty else { return }
        let new = Dictionary(items.lazy.filter { shots.contains($0.shot) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func updated(_ shot: Shot) -> Shot { shots.contains(shot.id) ? Shot(id: shot.id, lead: new[shot.lead.id] ?? shot.lead, items: shot.items.map { new[$0.id] ?? $0 }) : shot }
        func updated(_ groups: [ShotGroup]) -> [ShotGroup] {
            var groups = groups
            for index in groups.indices where groups[index].shots.contains(where: { shots.contains($0.id) }) {
                groups[index] = ShotGroup(id: groups[index].id, series: groups[index].series, shots: groups[index].shots.map(updated), day: groups[index].day)
            }
            return groups
        }
        sorted = (updated(before.groups), updated(before.sections))
    }

    /// Turns photos by a quarter, clockwise with `turns` 1 and back with -1. RAW files get an XMP file for other programs.
    func rotate(_ shots: Set<UUID>, by turns: Int) {
        change(shots) { item in
            guard item.kind != .movie else { return }
            if item.orientation == nil, item.isRAW, let url = item.url { item.orientation = PhotoFacts(url)?.orientation }
            // A mirrored photo turns the other way round.
            item.turns = ((item.turns + (item.film?.isMirrored == true ? -turns : turns)) % 4 + 4) % 4
        }
    }

    private func change(_ shots: Set<UUID>, _ body: (inout SessionItem) -> Void) {
        guard !shots.isEmpty else { return }
        edits += 1
        var changed = items
        for index in changed.indices where shots.contains(changed[index].shot) {
            let old = changed[index]
            body(&changed[index])
            guard changed[index] != old else { continue }
            writeSidecar(changed[index], isTurned: changed[index].turns != old.turns)
            record(changed[index])
        }
        items = changed
    }

    /// Sets how photos of film are developed, or makes them ordinary photos again with `nil`. Only the record of the folder changes.
    func setFilm(_ shots: Set<UUID>, _ recipe: (SessionItem) -> FilmRecipe?) {
        guard !shots.isEmpty else { return }
        edits += 1
        var changed = items
        for index in changed.indices where shots.contains(changed[index].shot) && changed[index].kind != .movie {
            let new = recipe(changed[index])
            guard new != changed[index].film else { continue }
            changed[index].film = new
            record(changed[index])
        }
        items = changed
    }

    private func writeSidecar(_ item: SessionItem, isTurned: Bool = false) {
        guard item.isRAW, let url = item.url, let folder = item.folder, !cards.contains(folder) else { return }
        Sidecar.write(.init(rating: item.rating, orientation: isTurned || item.turns != 0 ? item.shownOrientation?.rawValue : nil), for: url)
    }

    /// After turning the camera, the EOS R5 C still writes the old orientation into the next photo. Within a series, the second photo shows how it should be.
    private func alignFirst(of id: PhotoSeries.ID) {
        guard !aligned.contains(id) else { return }
        let shots = shots(of: id)
        guard shots.count >= 2, let first = shots[0].items.first(where: { $0.orientation != nil }), let second = shots[1].items.first(where: { $0.orientation != nil })?.shownOrientation else { return }
        aligned.insert(id)
        // Photos that somebody has turned are right, here or in another program.
        guard first.turns == 0, !shots[0].items.contains(where: { $0.isRAW && $0.url.flatMap { Sidecar.read(Sidecar.url(for: $0)) }?.orientation != nil }), let turns = first.orientation?.turns(to: second), turns != 0 else { return }
        rotate([shots[0].id], by: turns)
    }

    // MARK: - Series

    /// Makes a series of some photos. They leave the series they were in. Nothing is turned, because only the photographer knows how these photos belong together.
    func group(_ shots: Set<UUID>, as kind: PhotoSeries.Kind) { group([(kind, shots)]) }

    private func group(_ found: [(kind: PhotoSeries.Kind, shots: Set<UUID>)]) {
        let dates = Dictionary(items.lazy.filter { $0.kind == .photo }.map { ($0.shot, $0.date) }, uniquingKeysWith: { first, _ in first })
        var membership: [UUID: PhotoSeries.ID] = [:], new: [PhotoSeries.ID: PhotoSeries] = [:]
        for entry in found {
            let times = entry.shots.compactMap { dates[$0] }
            guard times.count >= 2 else { continue }
            let series = PhotoSeries(kind: entry.kind, start: times.min() ?? Date())
            new[series.id] = series
            for shot in entry.shots { membership[shot] = series.id }
        }
        guard !new.isEmpty else { return }
        series.merge(new) { $1 }
        change(Set(membership.keys)) { $0.series = membership[$0.shot] }
    }

    /// Breaks a series up into single photos.
    func ungroup(_ id: PhotoSeries.ID) {
        change(Set(items.filter { $0.series == id }.map(\.shot))) { $0.series = nil }
        series[id] = nil
    }

    func change(_ id: PhotoSeries.ID, to kind: PhotoSeries.Kind) {
        series[id]?.kind = kind
        edits += 1
        for item in items where item.series == id { record(item) }
    }

    /// Looks for brackets, bursts and time-lapses among the single photos on the screen, or among some files of a folder. Returns how many there were.
    @discardableResult
    func findSeries(in path: String? = nil, among names: Set<String> = []) async -> Int {
        let files = path.map { path in items.filter { $0.folder == path && $0.series == nil && names.contains($0.name) } }
        // The folder has been closed meanwhile, so it will be searched the next time.
        if let files, files.isEmpty { return 0 }
        let singles = files.map { Self.shots($0.reversed()) } ?? groups.filter { $0.series == nil }.flatMap(\.shots)
        let photos = singles.filter { $0.lead.kind == .photo && $0.lead.url != nil }, merged = singles.filter { $0.lead.kind == .merged || $0.lead.kind == .movie }
        let facts = await library.facts(of: photos.map { $0.lead.url! })
        guard !Task.isCancelled else { return 0 }
        var frames: [(shot: UUID, frame: SeriesFinder.Frame)] = [], tags: [UUID: CGImagePropertyOrientation] = [:]
        for (shot, facts) in zip(photos, facts) {
            guard let facts, let date = facts.date else { continue }
            frames.append((shot.id, .init(stem: (shot.lead.name as NSString).deletingPathExtension, start: date, seconds: facts.seconds ?? 0, stops: facts.stops)))
            tags[shot.id] = facts.orientation
        }
        frames.sort { $0.frame.start < $1.frame.start }
        let results = merged.compactMap { shot in MergedName((shot.lead.name as NSString).deletingPathExtension).map { (shot: shot.id, name: $0) } }
        let times = frames.map(\.frame), names = results.map(\.name)
        let found = await Task.detached(priority: .userInitiated) { SeriesFinder.find(times, merged: names) }.value
        guard !Task.isCancelled else { return 0 }
        let current = Set(items.map(\.shot)), byName = Dictionary(grouping: results, by: \.name.first)
        if frames.contains(where: { !current.contains($0.shot) }) { return 0 }
        let new = found.map { entry in
            let members = frames[entry.frames]
            return (kind: entry.kind, shots: Set(members.map(\.shot)).union(members.flatMap { byName[$0.frame.stem] ?? [] }.map(\.shot)))
        }
        var changed = items
        for index in changed.indices where changed[index].orientation == nil { changed[index].orientation = tags[changed[index].shot] }
        items = changed
        group(new)
        let firsts = Set(new.compactMap { entry in items.first { entry.shots.contains($0.shot) }?.series })
        for id in firsts { alignFirst(of: id) }
        if let path { library.change(path) { $0.isSearched = true } }
        return found.count
    }

    // MARK: - Deleting

    /// Photos that were moved to the Trash, with everything needed to bring them back.
    struct Removal: Sendable {
        let items: [SessionItem]
        let moves: [(from: URL, to: URL)]
    }

    /// The files of some photos on this Mac, with the XMP files and the measured light that belong to them.
    /// The same for one photo, without searching the whole list for it.
    func files(of shot: Shot) -> [URL] { shot.items.compactMap(\.url).flatMap { [$0] + Self.companions(of: $0) } }

    func files(of shots: Set<UUID>) -> [URL] { items.filter { shots.contains($0.shot) }.compactMap(\.url).flatMap { [$0] + Self.companions(of: $0) } }

    private nonisolated static func companions(of url: URL) -> [URL] {
        let type = url.pathExtension.lowercased(), base = url.deletingPathExtension()
        let names: [URL] = PhotoLibrary.rawTypes.contains(type) ? [base.appendingPathExtension("xmp")] : ["tif", "jpg"].contains(type) && MergedName(base.lastPathComponent)?.kind == .bracket ? [base.appendingPathExtension("exr")] : []
            + (["tif", "jpg"].contains(type) && base.lastPathComponent.contains("-Positive") ? [base.appendingPathExtension("cube")] : [])
        return names.filter { FileManager.default.fileExists(atPath: $0.filePath) }
    }

    /// Moves the files of some photos to the Trash. The camera's card is never touched. Photos whose files cannot be moved stay in the list.
    func delete(_ shots: Set<UUID>) async -> (removal: Removal, failure: (any Error)?) {
        edits += 1
        let cards = cards, trash = trash, doomed = items.filter { item in shots.contains(item.shot) && !item.isBusy && item.folder.map { !cards.contains($0) } ?? true }
        let (moves, failed, failure) = await Task.detached(priority: .userInitiated) { () -> ([(from: URL, to: URL)], Set<SessionItem.ID>, (any Error)?) in
            var moves: [(from: URL, to: URL)] = [], failed: Set<SessionItem.ID> = [], failure: (any Error)?
            for item in doomed {
                guard let url = item.url else { continue }
                let companions = Self.companions(of: url)
                for file in [url] + companions {
                    // Somebody else may have deleted the file already.
                    guard FileManager.default.fileExists(atPath: file.filePath) else { continue }
                    do { moves.append((file, try trash(file))) } catch {
                        failure = failure ?? error
                        if file == url {
                            failed.insert(item.id)
                            break
                        }
                    }
                }
            }
            return (moves, failed, failure)
        }.value
        let gone = doomed.filter { !failed.contains($0.id) }, ids = Set(gone.map(\.id))
        edits += 1
        items.removeAll { ids.contains($0.id) }
        let urls = gone.compactMap(\.url)
        for url in urls { Thumbnails.shared.forget(url) }
        forgetRecords(urls)
        recount()
        return (Removal(items: gone, moves: moves), failure)
    }

    /// Takes photos out of the Trash again.
    func restore(_ removal: Removal) async throws {
        edits += 1
        let moves = removal.moves
        let (back, failure) = await Task.detached(priority: .userInitiated) { () -> (Set<String>, (any Error)?) in
            var back: Set<String> = [], failure: (any Error)?
            for move in moves { do {
                try FileManager.default.moveItem(at: move.to, to: move.from)
                back.insert(move.from.filePath)
            } catch { failure = failure ?? error } }
            return (back, failure)
        }.value
        edits += 1
        let present = Set(items.map(\.id)), returned = removal.items.filter { item in !present.contains(item.id) && item.url.map { back.contains($0.filePath) } ?? true }
        // The folder may have been read while the files were coming back.
        let paths = Set(returned.compactMap { $0.url?.filePath }), others = items.filter { item in item.url.map { !paths.contains($0.filePath) } ?? true }
        var session = others.filter { !$0.isFromDisk }, disk = others.filter(\.isFromDisk)
        for item in returned.reversed() {
            // Back to the old place in the list, which begins with the newest photo.
            if item.isFromDisk { disk.insert(item, at: disk.firstIndex { $0.date <= item.date } ?? disk.count) } else { session.insert(item, at: session.firstIndex { $0.date <= item.date } ?? session.count) }
        }
        items = session + disk
        for item in returned {
            if let id = item.series, series[id] == nil { items.indices.filter { items[$0].series == id }.forEach { items[$0].series = nil } }
            record(item)
        }
        recount()
        if let failure { throw failure }
    }

    /// Takes entries out of the list that have no file on this Mac.
    func remove(shot id: UUID) { items.removeAll { $0.shot == id && $0.url == nil && !$0.isBusy } }

    /// Updates the numbers in the list of folders, at most once per second.
    private func recount() {
        guard counting == nil else { return }
        counting = Task { [weak self, library] in
            try? await Task.sleep(for: .seconds(1))
            guard let root = self?.root else { return }
            self?.counting = nil
            let list = await library.folders(in: root)
            if let self, root == self.root, folders != list { folders = list }
        }
    }

    // MARK: - Files

    /// Files with the same name and one of these types belong together.
    nonisolated static let pairedTypes = ["cr3", "cr2", "crw", "dng", "jpg", "jpeg", "hif", "heif", "heic", "xmp"]
    static let mergedTypes = ["tif", "jpg", "exr"]

    /// Where a photo from the camera is saved. A series stays in one folder, also if it goes on after midnight, and RAW and JPEG of one photo get the same name.
    func destination(for item: SessionItem) throws -> URL {
        var name: String?
        if let other = items.first(where: { $0.shot == item.shot && $0.id != item.id && $0.url != nil })?.url {
            let url = other.deletingPathExtension().appendingPathExtension((item.name as NSString).pathExtension)
            if !isTaken(url) {
                reserved.insert(url.filePath)
                return url
            }
            // The same photo from a second card.
            name = naming.template == .camera ? item.name : url.lastPathComponent
        }
        // An animation may go on for days, and all its frames belong together.
        let isAnimation = item.series.flatMap { self.series[$0]?.kind } == .animation
        let start = item.series.flatMap { series in items.last { $0.series == series && (isAnimation || !$0.isFromDisk) && $0.url != nil }?.url?.deletingLastPathComponent() }
        if name == nil, item.file != nil, naming.template != .camera { name = newName(for: item, in: folder(start)) }
        return try destination(for: name ?? item.name, in: start, sharing: Self.pairedTypes)
    }

    /// The name after the chosen pattern. Running numbers go on after the highest one in the folder.
    private func newName(for item: SessionItem, in target: URL) -> String {
        let type = (item.name as NSString).pathExtension, stem = naming.stem(camera: (item.name as NSString).deletingPathExtension, date: item.date)
        guard naming.template.usesNumber else { return "\(stem).\(type)" }
        let key = target.filePath + "/" + stem.lowercased()
        var number = (numbers[key] ?? FileNaming.highest(of: stem, in: (try? FileManager.default.contentsOfDirectory(atPath: target.filePath)) ?? [])) + 1
        func isFree(_ number: Int) -> Bool { !(Self.pairedTypes + [type]).contains { isTaken(target.appending(path: "\(FileNaming.numbered(stem, number)).\($0)")) } }
        while !isFree(number) { number += 1 }
        numbers[key] = number
        return "\(FileNaming.numbered(stem, number)).\(type)"
    }

    /// `place` if photos can be saved there, or else today's folder. A card is never written to, and other folders may be protected.
    private func folder(_ place: URL?) -> URL {
        place.flatMap { FileManager.default.isWritableFile(atPath: $0.filePath) && !cards.contains(Self.path(of: $0)) ? $0 : nil } ?? todayFolder
    }

    private func isTaken(_ url: URL) -> Bool { reserved.contains(url.filePath) || FileManager.default.fileExists(atPath: url.filePath) }

    /// A free path in `place`, or else in today's folder, which is created if needed. Existing files are never overwritten,
    /// and no other file has the same name with one of the types in `sharing`, because it would be taken for a part of this one.
    func destination(for name: String, in place: URL? = nil, sharing types: [String] = []) throws -> URL {
        let target = folder(place)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension, type = (name as NSString).pathExtension
        var stem = base, number = 2
        while isTaken(target.appending(path: "\(stem).\(type)")) || types.contains(where: { isTaken(target.appending(path: "\(stem).\($0)")) || isTaken(target.appending(path: "\(stem).\($0.uppercased())")) }) {
            stem = "\(base)-\(number)"
            number += 1
        }
        let url = target.appending(path: "\(stem).\(type)")
        reserved.insert(url.filePath)
        return url
    }

    /// Gives back a name that was not used after all, or whose file is in the list now.
    func release(_ url: URL) { reserved.remove(url.filePath) }

    /// Opens the folder on the screen in the Finder.
    func openFolder() {
        let url: URL = switch place {
        case .session, .all: root
        case .today: FileManager.default.fileExists(atPath: todayFolder.filePath) ? todayFolder : folder
        case .folder(let url): url
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    /// Free space where files are saved, `nil` if it cannot be determined. Asking the system can take a moment.
    func freeBytes() async -> Int64? { await Self.freeBytes(at: folder) }

    @concurrent
    private nonisolated static func freeBytes(at folder: URL) async -> Int64? { availableBytes(at: folder) }

    /// Free bytes of the disk a folder is on, also before the folder exists.
    nonisolated static func availableBytes(at folder: URL) -> Int64? {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path(percentEncoded: false)), place.pathComponents.count > 1 { place.deleteLastPathComponent() }
        // Otherwise the same address keeps answering with the number from the first time.
        place.removeAllCachedResourceValues()
        guard let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        return usableBytes(important: values.volumeAvailableCapacityForImportantUsage, plain: values.volumeAvailableCapacity)
    }

    /// For other volumes than the startup disk, macOS may report 0 instead of the first value.
    nonisolated static func usableBytes(important: Int64?, plain: Int?) -> Int64? {
        if let important, important > 0 { return important }
        return plain.map(Int64.init)
    }
}

/// Stars and orientation next to RAW files, in the format that Lightroom, Bridge and Capture One read. The photos themselves are never changed.
enum Sidecar {
    struct Content: Equatable {
        var rating: Int?
        /// As in EXIF. It replaces what the file says.
        var orientation: UInt32?
    }

    static func text(_ content: Content) -> String {
        let turned = content.orientation.map { #" xmlns:tiff="http://ns.adobe.com/tiff/1.0/" tiff:Orientation="\#($0)""# } ?? ""
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:CreatorTool="R5C Remote" xmp:Rating="\(content.rating ?? 0)"\(turned)/>
         </rdf:RDF>
        </x:xmpmeta>

        """
    }

    static func url(for photo: URL) -> URL { photo.deletingPathExtension().appendingPathExtension("xmp") }

    /// There is no file yet, or it only has what this app wrote, so nothing of another program would be lost.
    static func isFree(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.filePath) else { return true }
        guard let existing = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text(content(existing)) == existing || existing.contains(#"xmp:CreatorTool="R5C Remote""#) && existing.contains("crs:ToneCurvePV2012Red")
    }

    /// `nil` without a readable file.
    static func read(_ url: URL) -> Content? { (try? String(contentsOf: url, encoding: .utf8)).map(content) }

    private static func content(_ text: String) -> Content {
        Content(rating: value("xmp:Rating", in: text).flatMap { Double(text[$0]) }.flatMap(PhotoFacts.stars), orientation: value("tiff:Orientation", in: text).flatMap { UInt32(text[$0]) })
    }

    /// Place of a number, which programs write as an attribute or as an element.
    private static func value(_ name: String, in text: String) -> Range<String.Index>? {
        guard let pattern = try? Regex("\(name)(?:\\s*=\\s*[\"']|>)\\s*(-?[0-9.]+)", as: (Substring, Substring).self), let match = text.firstMatch(of: pattern) else { return nil }
        return match.1.startIndex..<match.1.endIndex
    }

    /// Another program may have added its own settings, which must not get lost. There, only the numbers are replaced that are already in the file.
    static func write(_ new: Content, for photo: URL) {
        let url = url(for: photo)
        guard var existing = try? String(contentsOf: url, encoding: .utf8) else {
            guard new.rating ?? 0 != 0 || new.orientation != nil, !FileManager.default.fileExists(atPath: url.filePath) else { return }
            try? Data(text(new).utf8).write(to: url, options: .atomic)
            return
        }
        let old = content(existing)
        if text(old) == existing {
            existing = text(Content(rating: new.rating ?? old.rating, orientation: new.orientation ?? old.orientation))
        } else {
            if let rating = new.rating, let place = value("xmp:Rating", in: existing) { existing.replaceSubrange(place, with: "\(rating)") }
            if let orientation = new.orientation, let place = value("tiff:Orientation", in: existing) { existing.replaceSubrange(place, with: "\(orientation)") }
        }
        guard content(existing) != old else { return }
        try? Data(existing.utf8).write(to: url, options: .atomic)
    }
}
