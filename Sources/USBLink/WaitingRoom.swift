import CameraCore
import Foundation

/// Photos of cameras that only have them in their memory. They are saved here before anything else happens, and move on to the folder of the day from here.
/// A photo that cannot move on, because the disk is full or the folder is protected, stays here.
public enum WaitingRoom {
    public static let standard = URL.applicationSupportDirectory.appending(path: "R5C Remote/Waiting", directoryHint: .isDirectory)

    /// A free place for a file of this name.
    public static func place(for name: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension, type = (name as NSString).pathExtension
        var url = folder.appending(path: name), number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: "\(base)-\(number).\(type)")
            number += 1
        }
        return url
    }

    /// Photos from an earlier time that nobody has fetched. Unfinished ones are left out.
    public static func files(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension != "part" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Brings a photo to its place, also on another disk. The waiting file only goes once the whole photo has its final name, so there is a complete copy at any time.
    public static func deliver(_ path: String, to destination: URL) throws {
        let files = FileManager.default, partial = destination.appendingPathExtension("part")
        guard files.fileExists(atPath: path) else { throw CameraError.deviceFailure("The photo is no longer in the waiting folder.") }
        func size(_ url: URL) -> Int? { try? files.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int }
        try? files.removeItem(at: partial)
        do {
            try files.copyItem(at: URL(filePath: path), to: partial)
            let handle = try FileHandle(forUpdating: partial)
            defer { try? handle.close() }
            try handle.synchronize()
            guard let whole = size(URL(filePath: path)), size(partial) == whole else { throw CameraError.deviceFailure("Only a part of the photo arrived.") }
            try files.moveItem(at: partial, to: destination)
        } catch {
            try? files.removeItem(at: partial)
            throw error
        }
        try? files.removeItem(atPath: path)
    }

    /// Whether RAW and JPEG of one photo fit. Asked before the release, because there is no second chance after it.
    public static func hasSpace(in folder: URL, for bytes: Int = 500_000_000) -> Bool {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path(percentEncoded: false)), place.pathComponents.count > 1 { place.deleteLastPathComponent() }
        return (try? place.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map { $0 > bytes } ?? true
    }
}
