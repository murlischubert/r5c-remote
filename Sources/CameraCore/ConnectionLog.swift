import Foundation
import os

/// Keeps the conversation with the camera, so unknown firmware answers can be analysed later.
/// Of a long session, the beginning and the end are kept: how the camera answered at first, and what went wrong at last.
/// Never contains cookies, passwords, names, serial numbers or addresses.
public final class ConnectionLog: Sendable {
    /// Repeated status requests would push out everything else, so they have a small share of their own.
    public enum Kind: Sendable { case event, poll }

    private struct Entry { let number: Int; let time: TimeInterval; let text: String }
    private struct State {
        var firstEvents: [Entry] = []
        var latestEvents: [Entry] = []
        var hasDroppedEvents = false
        var firstPolls: [Entry] = []
        var latestPolls: [Entry] = []
        var count = 0
        var start = ContinuousClock.now
        var hiddenWords: Set<String> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let firstEventLimit = 1000, latestEventLimit = 2000, firstPollLimit = 60, latestPollLimit = 200, bodyLimit = 20_000
    private static let privateKeys = "serial|serialnum|serialnumber|camid|nickname|nname|mac|macaddr|ssid|uname|user|username|pw|pass|password|passwd|acid|owner|artist|copyright|email"

    public init() {}

    public var isEmpty: Bool { state.withLock { $0.count == 0 } }

    /// Marks a new attempt. Earlier ones stay, because the report is often saved after trying something else.
    /// `hiding` are words that must never appear, such as the address and user name.
    public func begin(_ title: String, hiding words: [String]) {
        state.withLock { state in
            for word in words where word.count > 1 {
                state.hiddenWords.insert(word)
                state.hiddenWords.insert(word.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? word)
            }
        }
        add("===== \(title) =====")
    }

    public func add(_ text: String, kind: Kind = .event) {
        state.withLock { state in
            let seconds = (ContinuousClock.now - state.start) / .seconds(1)
            let entry = Entry(number: state.count, time: seconds, text: Self.clean(text, hiding: state.hiddenWords))
            state.count += 1
            switch kind {
            case .event where state.firstEvents.count < Self.firstEventLimit: state.firstEvents.append(entry)
            case .event:
                state.latestEvents.append(entry)
                if state.latestEvents.count > Self.latestEventLimit {
                    state.latestEvents.removeFirst()
                    state.hasDroppedEvents = true
                }
            case .poll where state.firstPolls.count < Self.firstPollLimit: state.firstPolls.append(entry)
            case .poll:
                state.latestPolls.append(entry)
                if state.latestPolls.count > Self.latestPollLimit { state.latestPolls.removeFirst(state.latestPolls.count - Self.latestPollLimit) }
            }
        }
    }

    public func add(path: String, status: Int, headers: [String: String], duration: Duration, body: Data) {
        let known = headers.filter { ["server", "www-authenticate", "location", "content-type"].contains($0.key.lowercased()) }.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        // Unexpected pages are the most telling part of a failed login.
        let text = String(data: body.prefix(Self.bodyLimit), encoding: .utf8) ?? "<\(body.count) bytes>"
        add((["GET \(path) → \(status) in \(Int(duration / .milliseconds(1))) ms"] + known + [text]).joined(separator: "\n"), kind: path.contains("getcurprop") && !path.contains("seq=0") ? .poll : .event)
    }

    /// `heading` names the app and system versions.
    public func report(heading: String = "") -> String {
        let (entries, count, dropped) = state.withLock { state in
            ((state.firstEvents + state.latestEvents + state.firstPolls + state.latestPolls).sorted { $0.number < $1.number }, state.count,
             state.hasDroppedEvents ? (state.firstEvents.last?.number ?? 0)...(state.latestEvents.first?.number ?? 0) : nil)
        }
        var previous = -1
        let lines = entries.map { entry in
            defer { previous = entry.number }
            let missing = entry.number - previous - 1, isMixed = dropped.map { previous >= $0.lowerBound && entry.number <= $0.upperBound } ?? false
            return (missing > 0 ? "… \(missing) \(isMixed ? "entries from the middle of the session" : "repeated status requests") left out …\n\n" : "") + String(format: "[%9.3f] ", entry.time) + entry.text
        }
        return ([heading, "\(count) entries, times in seconds since the app was started"].filter { !$0.isEmpty } + lines).joined(separator: "\n\n") + "\n"
    }

    public static func clean(_ text: String, hiding words: Set<String>) -> String {
        var result = text
        // Values of private fields in JSON, and parameters in addresses.
        for (pattern, replacement) in [
            (#"("(?:\#(privateKeys))"\s*:\s*)("(?:[^"\\]|\\.)*"|[^,}\]\s]+)"#, #"$1"removed""#),
            (#"((?:^|[?&\s])(?:\#(privateKeys))=)[^&\s]*"#, "$1removed"),
            (#"\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b"#, "removed"),
        ] {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        for word in words.sorted(by: { $0.count > $1.count }) { result = result.replacingOccurrences(of: word, with: "removed") }
        return result
    }
}
