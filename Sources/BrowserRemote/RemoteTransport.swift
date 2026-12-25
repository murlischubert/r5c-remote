import CameraCore
import Foundation
import Network
import os

/// Address and login of the camera's Browser Remote.
public struct RemoteAccess: Hashable, Sendable {
    public let url: URL
    public let user: String
    public let password: String

    /// Accepts what the camera shows (“http://192.168.0.80:8080”) and what people type (“192.168.0.80”).
    public init?(address: String, user: String, password: String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace),
              let parts = URLComponents(string: text.contains("://") ? text : "http://" + text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = parts.host, !host.isEmpty, parts.user == nil,
              // A typing mistake such as :80800 is no address.
              (1...65535).contains(parts.port ?? 80) else { return nil }
        var base = URLComponents()
        base.scheme = scheme
        base.host = host
        base.port = parts.port
        guard let url = base.url else { return nil }
        self.url = url
        self.user = user
        self.password = password
    }
}

public struct RemoteResponse: Sendable {
    public let status: Int
    public let body: Data
    /// Cookies set by this answer.
    public let cookies: [String: String]

    public init(status: Int, body: Data, cookies: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.cookies = cookies
    }
}

/// When to send the user name and password. After the login the session cookie is enough,
/// and some cameras open a second session for every request that still carries the password.
public enum Credentials: Sendable {
    case none
    /// Answers a password request of the camera.
    case whenAsked
    /// Sends them along without being asked.
    case always
}

public protocol RemoteTransport: Sendable {
    func get(_ path: String, cookies: [String: String], credentials: Credentials, timeout: Duration) async throws -> RemoteResponse
    /// For commands that must not be repeated, such as the toggle for recording. Throws if no answer arrives;
    /// the command may have reached the camera nevertheless.
    func send(_ path: String, cookies: [String: String], timeout: Duration) async throws -> RemoteResponse
    /// `login?uname=…&pw=…`, the way some cameras expect the login.
    var loginQuery: String { get }
    func close()
}

/// Plain HTTP on the local network. The camera encrypts only if HTTPS has been set up on it.
public final class HTTPTransport: NSObject, RemoteTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private let access: RemoteAccess
    private let log: ConnectionLog
    private let session: URLSession
    private let isClosed = OSAllocatedUnfairLock(initialState: false)

    public init(access: RemoteAccess, log: ConnectionLog) {
        self.access = access
        self.log = log
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration, delegate: SameHostOnly(access), delegateQueue: nil)
    }

    public var loginQuery: String {
        func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        return "?uname=\(encoded(access.user))&pw=\(encoded(access.password))"
    }

    /// Ends running requests. The session itself is only invalidated once nobody uses this object any more,
    /// because a request on an invalidated session ends the app.
    public func close() {
        isClosed.withLock { $0 = true }
        session.getAllTasks { tasks in for task in tasks { task.cancel() } }
    }

    deinit { session.invalidateAndCancel() }

    public func get(_ path: String, cookies: [String: String], credentials: Credentials, timeout: Duration) async throws -> RemoteResponse {
        guard let url = URL(string: path, relativeTo: access.url) else { throw CameraError.deviceFailure("Invalid request: \(path)") }
        if isClosed.withLock({ $0 }) { throw URLError(.cancelled) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout / .seconds(1))
        for (name, value) in headers(cookies) { request.setValue(value, forHTTPHeaderField: name) }
        if credentials == .always { request.setValue("Basic " + Data("\(access.user):\(access.password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization") }
        let start = ContinuousClock.now
        do {
            let (body, answer) = try await session.data(for: request, delegate: credentials == .none ? nil : PasswordAnswer(access))
            guard let http = answer as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let fields = http.allHeaderFields as? [String: String] ?? [:]
            let set = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !path.contains("lvgetimg") { log.add(path: path, status: http.statusCode, headers: fields, duration: ContinuousClock.now - start, body: body) }
            if !set.isEmpty { log.add("Cookies set: \(set.map(\.name).sorted().joined(separator: ", "))") }
            return RemoteResponse(status: http.statusCode, body: body, cookies: Dictionary(set.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 }))
        } catch {
            if (error as? URLError)?.code != .cancelled, !(path.contains("getcurprop") && (error as? URLError)?.code == .timedOut) { log.add("GET \(path) failed after \(Int((ContinuousClock.now - start) / .milliseconds(1))) ms: \((error as? URLError).map { "URL error \($0.code.rawValue)" } ?? "\(error)")") }
            throw error
        }
    }
}

extension HTTPTransport {
    private func headers(_ cookies: [String: String]) -> [(String, String)] {
        var result = [("Accept", "*/*"), ("Referer", access.url.absoluteString + "/"),
                      // The camera's own page sends this too, against outdated answers from a cache.
                      ("If-Modified-Since", "Thu, 01 Jun 1970 00:00:00 GMT")]
        if !cookies.isEmpty { result.append(("Cookie", cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "))) }
        return result
    }

    /// URLSession silently repeats a request whose connection breaks before the answer. That would start and stop a recording,
    /// so these commands go over a plain connection of their own, exactly once.
    public func send(_ path: String, cookies: [String: String], timeout: Duration) async throws -> RemoteResponse {
        guard let host = access.url.host(percentEncoded: false) else { throw URLError(.badURL) }
        let isSecure = access.url.scheme == "https", port = UInt16(access.url.port ?? (isSecure ? 443 : 80))
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: isSecure ? .tls : .tcp)
        let authority = access.url.port.map { "\(host):\($0)" } ?? host
        let head = (["GET \(path) HTTP/1.1", "Host: \(authority)", "Connection: close"] + headers(cookies).map { "\($0.0): \($0.1)" }).joined(separator: "\r\n") + "\r\n\r\n"
        let start = ContinuousClock.now
        do {
            let answer = try await SingleRequest(connection).run(Data(head.utf8), timeout: timeout)
            log.add(path: path + "  (sent once)", status: answer.status, headers: [:], duration: ContinuousClock.now - start, body: answer.body)
            return answer
        } catch {
            log.add("GET \(path)  (sent once) failed after \(Int((ContinuousClock.now - start) / .milliseconds(1))) ms: \(error)")
            throw error
        }
    }
}

/// One request on one connection, without any repetition.
private final class SingleRequest: Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "r5c.network.command", qos: .userInitiated)
    private let waiting = OSAllocatedUnfairLock<CheckedContinuation<RemoteResponse, any Error>?>(initialState: nil)

    init(_ connection: NWConnection) { self.connection = connection }

    func run(_ request: Data, timeout: Duration) async throws -> RemoteResponse {
        try await withCheckedThrowingContinuation { continuation in
            waiting.withLock { $0 = continuation }
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    connection.send(content: request, completion: .contentProcessed { [self] error in if let error { finish(.failure(error)) } })
                    receive(Data())
                case .failed(let error), .waiting(let error): finish(.failure(error))
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout / .seconds(1)) { [self] in finish(.failure(URLError(.timedOut))) }
        }
    }

    private func receive(_ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            let received = received + (data ?? Data())
            if let answer = Self.parse(received, isComplete: isComplete) { return finish(.success(answer)) }
            if let error { return finish(.failure(error)) }
            if isComplete { return finish(.failure(URLError(.networkConnectionLost))) }
            receive(received)
        }
    }

    private func finish(_ result: Result<RemoteResponse, any Error>) {
        waiting.withLock { waiting in
            waiting?.resume(with: result)
            waiting = nil
        }
        connection.cancel()
    }

    /// `nil` until the answer is complete. Answers to commands are tiny, so chunked ones are only cut to their JSON object.
    static func parse(_ data: Data, isComplete: Bool) -> RemoteResponse? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        guard let status = lines[0].split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { return nil }
        let body = data[end.upperBound...]
        func header(_ name: String) -> String? { lines.first { $0.lowercased().hasPrefix(name + ":") }.map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) } }
        if let length = header("content-length").flatMap({ Int($0) }), length >= 0 { return body.count >= length ? RemoteResponse(status: status, body: Data(body.prefix(length))) : nil }
        if header("transfer-encoding")?.lowercased() == "chunked" {
            guard body.range(of: Data("0\r\n\r\n".utf8)) != nil || isComplete else { return nil }
            guard let first = body.firstIndex(of: UInt8(ascii: "{")), let last = body.lastIndex(of: UInt8(ascii: "}")), first < last else { return RemoteResponse(status: status, body: Data(body)) }
            return RemoteResponse(status: status, body: Data(body[first...last]))
        }
        return isComplete ? RemoteResponse(status: status, body: Data(body)) : nil
    }
}

/// Cookies and passwords belong to the camera. If it sends the app somewhere else, the app stays.
private final class SameHostOnly: NSObject, URLSessionTaskDelegate {
    private let access: RemoteAccess
    init(_ access: RemoteAccess) { self.access = access }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        request.url?.host() == access.url.host() ? request : nil
    }
}

/// Answers one password request, so a wrong password fails instead of being sent again and again.
private final class PasswordAnswer: NSObject, URLSessionTaskDelegate {
    private let access: RemoteAccess
    init(_ access: RemoteAccess) { self.access = access }

    // The delegate of a task takes the place of the session's, also for redirects.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        request.url?.host() == access.url.host() ? request : nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(method), challenge.protectionSpace.host == access.url.host(),
              challenge.previousFailureCount == 0 else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(user: access.user, password: access.password, persistence: .none))
    }
}
