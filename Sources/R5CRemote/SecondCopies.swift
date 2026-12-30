import AppKit
import CryptoKit
import SwiftUI

/// Keeps a second copy of every photo that arrives, for example on an external drive. Each one is read back and compared.
/// The second copies are never changed or deleted by the app. What could not be copied waits, also over a restart.
@MainActor
@Observable
final class SecondCopies {
    /// `nil` while there is no second copy.
    private(set) var folder: URL?
    /// Files that still have no second copy.
    private(set) var waiting: [String] = [] { didSet { defaults.set(waiting, forKey: "secondCopiesWaiting") } }
    /// Since the app was started.
    private(set) var done = 0
    private(set) var problem: String?
    private(set) var isWorking = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let freeSpace: @Sendable (URL) -> Int64?
    /// Where the app saves photos. The second folder gets the same folders inside.
    @ObservationIgnored private let root: () -> URL
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var mounted: Task<Void, Never>?
    nonisolated private static let reserve: Int64 = 1_000_000_000

    init(defaults: UserDefaults, freeSpace: @escaping @Sendable (URL) -> Int64?, root: @escaping () -> URL) {
        self.defaults = defaults
        self.freeSpace = freeSpace
        self.root = root
        folder = defaults.string(forKey: "secondFolder").map { URL(filePath: $0, directoryHint: .isDirectory) }
        waiting = defaults.stringArray(forKey: "secondCopiesWaiting") ?? []
    }

    deinit { mounted?.cancel() }

    /// Goes on with what was left over, now and whenever a drive is plugged in.
    func begin() {
        guard mounted == nil else { return }
        retry()
        mounted = Task { [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didMountNotification).map({ _ in () }) { self?.retry() }
        }
    }

    enum Refusal: LocalizedError {
        case card, inside, protected
        var errorDescription: String? {
            switch self {
            case .card: "This is the card of a camera, and the app never writes to one. Choose another disk."
            case .inside: "This is the folder where the photos are saved, or it is inside of it. Choose another one for the second copies, preferably on another disk."
            case .protected: "Nothing can be saved in this folder, because it is protected. Choose another one."
            }
        }
    }

    func use(_ url: URL?) throws {
        guard let url else {
            folder = nil
            waiting = []
            problem = nil
            return defaults.removeObject(forKey: "secondFolder")
        }
        let own = root().standardizedFileURL.resolvingSymlinksInPath().pathComponents, wanted = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        if wanted.starts(with: own) { throw Refusal.inside }
        if PhotoLibrary.isCard(url, own: root()) { throw Refusal.card }
        if !FileManager.default.isWritableFile(atPath: url.filePath) { throw Refusal.protected }
        folder = url
        defaults.set(url.filePath, forKey: "secondFolder")
        problem = nil
        retry()
    }

    /// The same disk protects against deleting by accident, but not against a broken disk.
    var isOnTheSameDisk: Bool {
        guard let folder else { return false }
        func volume(_ url: URL) -> NSObject? { (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject }
        // The folder for the photos may not exist yet.
        var own = root()
        while !FileManager.default.fileExists(atPath: own.filePath), own.pathComponents.count > 1 { own.deleteLastPathComponent() }
        return volume(folder).map { $0 == volume(own) } ?? false
    }

    func add(_ url: URL) {
        guard folder != nil, !waiting.contains(url.filePath) else { return }
        waiting.append(url.filePath)
        retry()
    }

    func retry() {
        guard folder != nil, !waiting.isEmpty, !isWorking else { return }
        isWorking = true
        work = Task {
            await copyAll()
            isWorking = false
        }
    }

    func finish() async { await work?.value }

    private func copyAll() async {
        var failed: Set<String> = [], reason: String?
        while let path = waiting.first(where: { !failed.contains($0) }), let folder {
            let source = URL(filePath: path, directoryHint: .notDirectory), root = root(), freeSpace = freeSpace
            guard FileManager.default.fileExists(atPath: path) else {
                // Somebody has deleted or moved the photo in the meantime, or its whole disk is not there.
                if Self.isDiskThere(source, root: root) { waiting.removeAll { $0 == path } } else {
                    failed.insert(path)
                    reason = "The disk with the photos is not there. Their second copies wait until it is connected again."
                }
                continue
            }
            let result = await Task.detached(priority: .utility) { () -> Result<Void, any Error> in
                Result {
                    guard FileManager.default.isWritableFile(atPath: folder.filePath) else { throw CocoaError(.fileNoSuchFile) }
                    // A drive can come back with a card in its place.
                    if PhotoLibrary.isCard(folder, own: root) { throw Refusal.card }
                    let size = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    if let free = freeSpace(folder), free < size + Self.reserve { throw CocoaError(.fileWriteOutOfSpace) }
                    try Self.copy(source, to: folder, root: root)
                }
            }.value
            guard self.folder == folder else { continue }
            switch result {
            case .success:
                waiting.removeAll { $0 == path }
                done += 1
            case .failure(let error):
                failed.insert(path)
                let code = (error as? CocoaError)?.code
                if code == .fileNoSuchFile { reason = "“\(folder.lastPathComponent)” is not there. The photos wait until the drive is connected again." } else if code == .fileWriteOutOfSpace {
                    reason = "There is not enough space in “\(folder.lastPathComponent)”."
                } else { reason = "\(source.lastPathComponent): \(error.localizedDescription)" }
                // Without the drive or without space, the next file would fail too.
                if code == .fileNoSuchFile || code == .fileWriteOutOfSpace || error is Refusal { return problem = reason }
            }
        }
        problem = reason
    }

    /// Whether a photo that is missing has been deleted, and not just the disk it is on.
    nonisolated static func isDiskThere(_ photo: URL, root: URL) -> Bool {
        let parts = photo.standardizedFileURL.pathComponents, own = root.standardizedFileURL.pathComponents
        // External disks appear below /Volumes.
        if parts.count > 2, parts[1] == "Volumes", !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2]) { return false }
        return !parts.starts(with: own) || FileManager.default.fileExists(atPath: root.filePath)
    }

    /// Copies one file into the same folder of the day, and only gives it its name once it has been read back and is the same.
    nonisolated static func copy(_ source: URL, to folder: URL, root: URL) throws {
        let manager = FileManager.default
        let own = root.standardizedFileURL.pathComponents, all = source.standardizedFileURL.pathComponents
        let inside = all.starts(with: own) ? Array(all.dropFirst(own.count).dropLast()) : [source.deletingLastPathComponent().lastPathComponent]
        let place = inside.reduce(folder) { $0.appending(path: $1, directoryHint: .isDirectory) }
        try manager.createDirectory(at: place, withIntermediateDirectories: true)
        // The folder for the photos can have been changed to this one later. Then the photo would be taken for its own copy.
        if place.appending(path: source.lastPathComponent).resolvingSymlinksInPath().filePath == source.resolvingSymlinksInPath().filePath { throw Refusal.inside }
        let digest = try digest(of: source), base = source.deletingPathExtension().lastPathComponent, type = source.pathExtension
        var target = place.appending(path: source.lastPathComponent, directoryHint: .notDirectory), number = 2
        while manager.fileExists(atPath: target.filePath) {
            if try self.digest(of: target) == digest { return }
            target = place.appending(path: "\(base)-\(number).\(type)", directoryHint: .notDirectory)
            number += 1
        }
        let partial = target.appendingPathExtension("part")
        try? manager.removeItem(at: partial)
        do {
            try manager.copyItem(at: source, to: partial)
            guard try self.digest(of: partial) == digest else { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The copy is not the same as the photo. The drive may be damaged."]) }
            try manager.moveItem(at: partial, to: target)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
    }

    /// Reads from the disk itself, not from what macOS still has in memory.
    nonisolated static func digest(of url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        _ = fcntl(file.fileDescriptor, F_NOCACHE, 1)
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let part = try file.read(upToCount: 4 << 20), !part.isEmpty else { return false }
            hash.update(data: part)
            return true
        }) {}
        return hash.finalize()
    }
}

struct SecondCopyControls: View {
    let model: AppModel
    private var copies: SecondCopies { model.secondCopies }

    private func choose() {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories) = (false, true, true)
        panel.prompt = "Choose"
        panel.message = "Choose a folder for the second copies, best on another disk."
        if panel.runModal() == .OK, let url = panel.url { model.useSecondFolder(url) }
    }

    var body: some View {
        if let folder = copies.folder {
            Text(folder.path(percentEncoded: false)).font(Theme.label).foregroundStyle(Theme.text).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
            Row(label: copies.isWorking ? "Copying" : "State", info: "Number of second copies since the app was started. Each one is read back from the disk and compared with the photo before it counts.") {
                Text(copies.waiting.isEmpty ? "\(copies.done) done" : "\(copies.done) done, \(copies.waiting.count) waiting").font(Theme.value).foregroundStyle(copies.waiting.isEmpty ? Theme.text : Theme.accent)
            }
            if let problem = copies.problem {
                WarningNote(problem)
                Button("Try Again") { copies.retry() }.buttonStyle(FlatButtonStyle()).disabled(copies.isWorking)
            }
            HStack(spacing: 6) {
                Button("Choose Folder…") { choose() }.buttonStyle(FlatButtonStyle())
                Button("Turn Off") { model.useSecondFolder(nil) }.buttonStyle(FlatButtonStyle())
            }
            if copies.isOnTheSameDisk { TipNote("This folder is on the same disk as the photos. That helps when a photo is deleted by accident, but not when the disk breaks.") }
        } else {
            Button("Choose Folder…") { choose() }.buttonStyle(FlatButtonStyle())
            Note("Every new photo, still and recording is also saved in a second folder, best on another disk.")
        }
    }
}
