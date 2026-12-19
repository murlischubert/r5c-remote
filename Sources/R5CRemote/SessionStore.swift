import AppKit
import CameraCore
import Monitoring
import Observation

struct SessionItem: Identifiable, Equatable {
    enum Kind: Equatable { case photo, still, movie }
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
    var state: State

    var url: URL? { if case .onMac(let url) = state { url } else { nil } }
}

/// Everything captured since launch, and where files are saved.
@MainActor
@Observable
final class SessionStore {
    static let limit = 2000

    /// Newest first.
    private(set) var items: [SessionItem] = []
    var folder: URL { didSet { defaults.set(folder.path(percentEncoded: false), forKey: "folder") } }
    var copiesPhotos: Bool { didSet { defaults.set(copiesPhotos, forKey: "copiesPhotos") } }
    /// Shows every new photo in the viewer as soon as it has been copied.
    var showsNewPhotos: Bool { didSet { defaults.set(showsNewPhotos, forKey: "showsNewPhotos") } }
    var codec: MovieRecorder.Codec { didSet { defaults.set(codec.rawValue, forKey: "codec") } }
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
    }

    @discardableResult
    func add(_ kind: SessionItem.Kind, name: String, date: Date = Date(), detail: String, file: CapturedFile? = nil, state: SessionItem.State) -> SessionItem.ID {
        let item = SessionItem(kind: kind, name: name, date: date, detail: detail, file: file, state: state)
        items.insert(item, at: 0)
        if items.count > Self.limit { items.removeLast() }
        return item.id
    }

    func update(_ id: SessionItem.ID, _ state: SessionItem.State) {
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].state = state }
    }

    /// Removes entries from the list. Files are never deleted.
    func remove(_ id: SessionItem.ID) { items.removeAll { $0.id == id } }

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
