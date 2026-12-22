import Foundation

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
        case unreachable, refused(Int), unreadable

        var errorDescription: String? {
            switch self {
            case .unreachable: "GitHub could not be reached. Check the internet connection. On the camera's Wi-Fi, the Mac may have no internet."
            case .refused(let status): "GitHub did not answer the question right now (status \(status)). Try again later, or look at Help › Releases."
            case .unreadable: "The answer from GitHub could not be read. Look at Help › Releases."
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

    static func fetchLatest() async throws -> AppVersion {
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
        return try version(from: data)
    }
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
