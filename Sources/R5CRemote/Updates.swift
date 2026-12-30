import CryptoKit
import Foundation
import os

/// A version number such as 0.6.1, compared part by part, so 0.10.0 is newer than 0.9.0.
struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    let parts: [Int]

    /// Accepts “0.6.1”, “v0.6.1” and “0.7”. Anything else, such as “0.7.0-beta”, is no version.
    init?(_ text: String) {
        var text = Substring(text)
        if text.first == "v" { text = text.dropFirst() }
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(pieces.count),
              pieces.allSatisfy({ !$0.isEmpty && $0.count <= 6 && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        parts = pieces.compactMap { Int($0) } + Array(repeating: 0, count: 3 - pieces.count)
    }

    static func < (a: AppVersion, b: AppVersion) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }

    var description: String { parts.map(String.init).joined(separator: ".") }
}

/// Asks GitHub for the latest release of R5C Remote, only when the user has asked for it.
/// The request carries no account, no identifier and nothing about the camera or the photos.
enum UpdateCheck {
    static let endpoint = URL(string: "https://api.github.com/repos/murlischubert/r5c-remote/releases/latest")!

    /// GitHub's page of the latest release, never a link from the answer. It is right for any tag,
    /// and still right when an even newer version came out after the note was shown.
    static let releasesPage = URL(string: "https://github.com/murlischubert/r5c-remote/releases/latest")!

    enum Failure: LocalizedError, Equatable {
        case unreachable, refused(Int), unreadable, unverified, damaged, full

        var errorDescription: String? {
            switch self {
            case .unreachable: "GitHub could not be reached. Check the internet connection. On the camera's Wi-Fi, the Mac may have no internet."
            case .refused(let status): "GitHub did not answer the question right now (status \(status)). Try again later, or look at Help › Releases."
            case .unreadable: "The answer from GitHub could not be read. Look at Help › Releases."
            case .unverified: "GitHub has no checksum for this version, so the app cannot tell whether the file is the right one. Look at Help › Releases."
            case .damaged: "The file is not the one that was published, so it was deleted. Try again later, or look at Help › Releases."
            case .full: "The update could not be saved. Check the space on the disk, or look at Help › Releases."
            }
        }
    }

    /// The latest published release. GitHub never counts drafts and pre-releases as the latest.
    static func version(from data: Data) throws -> AppVersion {
        struct Release: Decodable {
            let tag_name: String
            let draft: Bool?
            let prerelease: Bool?
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: data), release.draft != true, release.prerelease != true,
              let version = AppVersion(release.tag_name) else { throw Failure.unreadable }
        return version
    }

    static func fetchLatest() async throws -> AppVersion { try version(from: await answer()) }

    private static func answer() async throws -> Data {
        // No cookies, no cache, and a short wait: an automatic check must never hold anything up.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("R5C-Remote", forHTTPHeaderField: "User-Agent")
        // Otherwise the system would add the languages of the Mac.
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw Failure.unreachable }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.refused(status) }
        return data
    }

    // MARK: - Download

    static let imageName = "R5C-Remote.dmg"
    private static let largest = 500_000_000

    /// The disk image of a release: what GitHub says about it, and an address made here from the version, never a link from the answer.
    struct Image: Equatable { let version: AppVersion, address: URL, digest: String }

    static func image(from data: Data) throws -> Image {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String, digest: String?, size: Int }
            let tag_name: String, assets: [Asset]
        }
        let version = try version(from: data)
        // `AppVersion` has accepted the tag, so it only has digits, points and perhaps a “v”.
        guard let release = try? JSONDecoder().decode(Release.self, from: data), let asset = release.assets.first(where: { $0.name == imageName }), asset.size <= largest,
              let address = URL(string: "https://github.com/murlischubert/r5c-remote/releases/download/\(release.tag_name)/\(imageName)") else { throw Failure.unreadable }
        guard let digest = asset.digest?.lowercased(), digest.hasPrefix("sha256:"), case let hex = digest.dropFirst(7), hex.count == 64, hex.allSatisfy(\.isHexDigit) else { throw Failure.unverified }
        return Image(version: version, address: address, digest: String(hex))
    }

    static func isGenuine(_ file: URL, _ image: Image) -> Bool { (try? SecondCopies.digest(of: file)).map { $0.map { String(format: "%02x", $0) }.joined() == image.digest } ?? false }

    /// Asks again what the latest version is, because hours may have passed, and loads it.
    static func load(_ wanted: AppVersion, progress: @escaping @Sendable (Double) -> Void) async throws -> ReadyUpdate {
        let image = try image(from: await answer())
        guard image.version >= wanted else { throw Failure.unreadable }
        let loaded = try await Loader.load(image.address, largest: largest, progress: progress)
        defer { try? FileManager.default.removeItem(at: loaded) }
        guard isGenuine(loaded, image) else { throw Failure.damaged }
        return ReadyUpdate(version: image.version, file: try place(loaded, for: image))
    }

    /// Puts the checked file into Downloads. If macOS does not allow that, a folder of the app has to do.
    static func place(_ loaded: URL, for image: Image, folders: [URL] = [.downloadsDirectory, .cachesDirectory.appending(path: "R5C Remote", directoryHint: .isDirectory)]) throws -> URL {
        let manager = FileManager.default
        for folder in folders {
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for number in 1...50 {
                let target = folder.appending(path: "R5C-Remote-\(image.version)\(number == 1 ? "" : "-\(number)").dmg", directoryHint: .notDirectory)
                if manager.fileExists(atPath: target.filePath) {
                    // Loaded before.
                    if isGenuine(target, image) { return target }
                    continue
                }
                guard (try? manager.copyItem(at: loaded, to: target)) != nil else { break }
                mark(target, from: image.address)
                return target
            }
        }
        throw Failure.full
    }

    /// The mark that browsers put on every download, so that macOS checks the new version like any other one.
    private static func mark(_ file: URL, from address: URL) {
        var file = file, values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String, kLSQuarantineAgentNameKey as String: "R5C Remote", kLSQuarantineDataURLKey as String: address.absoluteString,
        ]
        try? file.setResourceValues(values)
    }

    /// One download with its progress. Only GitHub's own servers may answer.
    private final class Loader: NSObject, URLSessionDownloadDelegate {
        private let state: OSAllocatedUnfairLock<(done: CheckedContinuation<URL, any Error>?, file: URL?)>
        private let largest: Int
        private let progress: @Sendable (Double) -> Void

        private init(_ done: CheckedContinuation<URL, any Error>, largest: Int, progress: @escaping @Sendable (Double) -> Void) {
            state = OSAllocatedUnfairLock(uncheckedState: (done, nil))
            self.largest = largest
            self.progress = progress
        }

        static func load(_ address: URL, largest: Int, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
            try await withCheckedThrowingContinuation { done in
                let configuration = URLSessionConfiguration.ephemeral
                (configuration.timeoutIntervalForRequest, configuration.timeoutIntervalForResource) = (30, 1800)
                (configuration.httpShouldSetCookies, configuration.httpCookieAcceptPolicy, configuration.urlCache) = (false, .never, nil)
                let session = URLSession(configuration: configuration, delegate: Loader(done, largest: largest, progress: progress), delegateQueue: nil)
                var request = URLRequest(url: address)
                request.setValue("R5C-Remote", forHTTPHeaderField: "User-Agent")
                request.setValue("en", forHTTPHeaderField: "Accept-Language")
                session.downloadTask(with: request).resume()
                session.finishTasksAndInvalidate()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(UpdateCheck.isTrusted(request.url) ? request : nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64, totalBytesWritten total: Int64, totalBytesExpectedToWrite expected: Int64) {
            if total > largest { return downloadTask.cancel() }
            if expected > 0 { progress(Double(total) / Double(expected)) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
            // The file is gone as soon as this function returns.
            let kept = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-\(UUID().uuidString).dmg", directoryHint: .notDirectory)
            guard (try? FileManager.default.moveItem(at: location, to: kept)) != nil else { return }
            state.withLock { $0.file = kept }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (done, file) = state.withLockUnchecked { state in
                defer { state.done = nil }
                return (state.done, state.file)
            }
            let status = (task.response as? HTTPURLResponse)?.statusCode
            if let file { done?.resume(returning: file) } else { done?.resume(throwing: error != nil || status == nil ? Failure.unreachable : status == 200 ? Failure.full : Failure.refused(status ?? 0)) }
        }
    }

    /// Encrypted, and from GitHub or the servers where it keeps the files of releases.
    static func isTrusted(_ address: URL?) -> Bool {
        guard let address, address.scheme == "https", let host = address.host()?.lowercased() else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }
}

/// A new version on this Mac, ready to be installed by the user.
struct ReadyUpdate: Identifiable, Equatable {
    let version: AppVersion
    let file: URL
    var id: String { version.description }
}

/// A newer version on GitHub, and the one that is running.
struct AvailableUpdate: Identifiable, Equatable {
    let version: AppVersion
    let running: AppVersion
    var id: String { version.description }
    var page: URL { UpdateCheck.releasesPage }
}

/// Programs that can hold the USB connection of the camera, which talks to one program at a time.
enum CameraTakers {
    /// Canon's own tools, which R5C Remote does not need. EOS Webcam Utility runs as a service without a window.
    static func canonTools(in processes: [String]) -> [String] {
        var tools: [String] = []
        for process in processes {
            let tool: String? = if process.hasPrefix("EOS Webcam") || process.hasPrefix("EOSWebcam") { "EOS Webcam Utility" }
                else if process.hasPrefix("EOS Utility") || process.hasPrefix("EOSUtility") { "EOS Utility" }
                else { nil }
            if let tool, !tools.contains(tool) { tools.append(tool) }
        }
        return tools.sorted()
    }

    /// Names of all running processes, also of services that run for other users. The kernel keeps 16 characters of each.
    static func processNames() -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // Room for processes that start in between.
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = processes.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &processes, &size, nil, 0) == 0 else { return [] }
        return processes.prefix(size / MemoryLayout<kinfo_proc>.stride).map { process in
            withUnsafeBytes(of: process.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    /// What the app says before it connects over USB, or nil if no Canon tool is running.
    static func warning(for tools: [String]) -> String? {
        guard !tools.isEmpty else { return nil }
        let names = tools.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        var text = "\(names) \(tools.count == 1 ? "is" : "are") running. The camera talks to one program at a time, so Canon's tools can block R5C Remote. R5C Remote needs no Canon software: quit \(tools.count == 1 ? "it" : "them") first."
        if tools.contains("EOS Webcam Utility") {
            text += " EOS Webcam Utility runs in the background without a window. If the camera does not connect, turn it off under System Settings › General › Login Items & Extensions, or uninstall it."
        }
        return text
    }
}
