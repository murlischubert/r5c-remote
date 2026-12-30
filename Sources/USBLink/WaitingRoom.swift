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

    /// Also works from one disk to another. The file only disappears here once it is complete there.
    public static func move(_ path: String, to destination: URL) throws {
        guard FileManager.default.fileExists(atPath: path) else { throw CameraError.deviceFailure("The photo is no longer in the waiting folder.") }
        try FileManager.default.moveItem(at: URL(filePath: path), to: destination)
    }
}
