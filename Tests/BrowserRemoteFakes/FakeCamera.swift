import CameraCore
import Foundation
import Network
import os
import BrowserRemote

/// Answers like the cameras described by open-source projects. Nobody has published answers of an R5 C yet.
final class FakeCamera: Sendable {
    /// `flat` follows the C100 Mark II, `nested` the XF705.
    enum Dialect: CaseIterable { case flat, nested }

    struct State {
        var sequence = 1
        var values: [String: String] = [:]
        var isRecording = false
        /// Frame recording: a press takes this many frames and ends by itself, before anybody has asked.
        var framesAtPress: Int?
        var framesTaken = 0
        var timecode: String { String(format: "02:29:%02d:%02d", 22 + (14 + framesTaken) / 25, (14 + framesTaken) % 25) }
        var session: String?
        var isLiveViewOn = false
        var changed: Set<String> = []
        var requests: [String] = []
        /// Values that are answered with “ok” and then ignored.
        var ignored: Set<String> = []
        var failsNextPolls = 0
        /// An older request is still open.
        var busyPolls = 0
        var ignoresRecording = false
        var isTaken = false
        var mode = "Ctrl"
        /// Pictures that are answered with “not ready yet”.
        var latePictures = 0
        /// Expects user name and password as parameters, like the dashboard project sends them.
        var wantsLoginQuery = false
        var logins = 0
    }

    let dialect: Dialect
    let state: OSAllocatedUnfairLock<State>
    static let lists = [
        "gcv": ["800", "1600", "3200", "6400"], "gcm": ["iso", "gain"], "ssm": ["speed", "angle", "cls", "slow", "off"],
        "av": ["2.8", "4.0", "5.6", "8.0"], "wbm": ["awb", "kelvin", "daylight", "tungsten"], "wbv": ["3200", "5600", "6300"],
    ]
    static let shutterLists = ["angle": ["360.00", "180.00", "90.00"], "speed": ["1/50", "1/100"]]

    init(_ dialect: Dialect) {
        self.dialect = dialect
        state = OSAllocatedUnfairLock(initialState: State(values: [
            "gcv": "800", "gcm": "iso", "ssv": "180.00", "ssm": "angle", "av": dialect == .flat ? "4.0" : "F4.0", "wbm": "kelvin", "wbv": "5600",
        ]))
    }

    var requests: [String] { state.withLock(\.requests) }

    func change(_ key: String, _ value: String) {
        state.withLock { $0.values[key] = value; $0.changed.insert(key); $0.sequence += 1 }
    }

    /// Returns status, body and cookies.
    func answer(_ path: String, cookies: [String: String]) -> (Int, Data, [String: String]) {
        let parts = URLComponents(string: path)!
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        return state.withLock { state in
            state.requests.append(path)
            func json(_ body: String) -> (Int, Data, [String: String]) { (200, Data(body.utf8), [:]) }
            switch parts.path {
            case "/": return (200, Data(Self.page.utf8), [:])
            case "/api/acnt/login":
                state.logins += 1
                if state.isTaken || (state.wantsLoginQuery && (query["uname"] != "Full" || query["pw"] != "p&ss w")) { return json(#"{"res":"errsession"}"#) }
                state.session = "2ee"
                return (200, Data(#"{"res":"ok"}"#.utf8), ["acid": "2ee", "authlevel": "full"])
            default: break
            }
            guard cookies["acid"] == state.session, state.session != nil else { return json(#"{"res":"errsession"}"#) }
            switch parts.path {
            case "/api/acnt/logout":
                state.session = nil
                return json(#"{"res":"ok"}"#)
            case "/api/sys/getdevinfo": return json(#"{"res":"ok","modelName":"","serialNum":"0123456789","lang":0,"mode":1,"productId":"VXXX00"}"#)
            case "/api/cam/getcurprop":
                guard cookies["productId"] == "VXXX00", cookies["brlang"] == "0" else { return json(#"{"res":"rootredirect"}"#) }
                if state.busyPolls > 0 {
                    state.busyPolls -= 1
                    return json(#"{"res":"busy"}"#)
                }
                if state.failsNextPolls > 0 {
                    state.failsNextPolls -= 1
                    return (500, Data(), [:])
                }
                let all = query["seq"] == "0"
                let keys = all ? Set(state.values.keys).union(["rec"]) : state.changed
                state.changed = []
                return (200, try! JSONSerialization.data(withJSONObject: Self.report(keys, state, dialect, all: all)), [:])
            case "/api/cam/getprop":
                let name = query["r"] ?? ""
                let list = name == "ssv" ? Self.shutterLists[state.values["ssm"]!] ?? [] : Self.lists[name]
                // The newer cameras are only known to step these values.
                guard let list, dialect == .flat || !["gcv", "ssv", "av"].contains(name) else { return json(#"{"res":"failparam"}"#) }
                return (200, try! JSONSerialization.data(withJSONObject: ["res": "ok", "O\(name)": ["pv": state.values[name]!, "en": 1, "rvn": list.count, "rv": list]]), [:])
            case "/api/cam/setprop":
                for (name, value) in query where !state.ignored.contains(value) {
                    state.values[name] = value
                    state.changed.insert(name)
                    if name == "ssm" {
                        state.values["ssv"] = Self.shutterLists[value]?.first ?? "off"
                        state.changed.insert("ssv")
                    }
                    state.sequence += 1
                }
                return json(#"{"res":"ok"}"#)
            case "/api/cam/drivelens":
                if let direction = query["iris"] { state.values["av"] = direction == "plus" ? "F2.8" : "F5.6"; state.changed.insert("av"); state.sequence += 1 }
                if let direction = query["iso"], let index = Self.lists["gcv"]!.firstIndex(of: state.values["gcv"]!) {
                    let next = index + (direction == "plus" ? 1 : -1)
                    if Self.lists["gcv"]!.indices.contains(next) { state.values["gcv"] = Self.lists["gcv"]![next] }
                    state.changed.insert("gcv")
                }
                return json(#"{"res":"ok"}"#)
            case "/api/cam/rec":
                if !state.ignoresRecording {
                    if let frames = state.framesAtPress {
                        state.framesTaken += frames
                        state.changed.insert("tc")
                    } else { state.isRecording.toggle() }
                }
                state.changed.insert("rec")
                return json(#"{"res":"ok"}"#)
            case "/api/cam/lv":
                state.isLiveViewOn = query["cmd"] == "start"
                return json(#"{"res":"ok"}"#)
            case "/api/cam/lvgetimg":
                if state.latePictures > 0 { state.latePictures -= 1; return (503, Data(), [:]) }
                return state.isLiveViewOn ? (200, Self.picture, [:]) : (503, Data(), [:])
            default: return (404, Data(), [:])
            }
        }
    }

    private static func report(_ keys: Set<String>, _ state: State, _ dialect: Dialect, all: Bool) -> [String: Any] {
        var result: [String: Any] = ["res": "ok", "seq": state.sequence, "com": 1]
        let rec = state.isRecording ? "Rec" : "Stby"
        if keys.contains("rec") { result["rec"] = state.framesAtPress != nil ? "frm_\(rec.lowercased())" : dialect == .flat ? rec : rec.lowercased() }
        if keys.contains("tc") || all { result["tc"] = dialect == .flat ? state.timecode : state.timecode.replacing(":", with: "") }
        func node(_ key: String) -> [String: Any] { ["pv": state.values[key]!, "en": 1] }
        switch dialect {
        case .flat:
            for key in keys where state.values[key] != nil { result["O\(key)"] = node(key) }
            if keys.contains("mode") { result["mode"] = state.mode }
            if all { result.merge(["batt": 3, "camid": "SECRETNAME  ", "Ocf": ["sel": "A", "artime": 130, "brtime": -1], "mode": state.mode]) { $1 } }
        case .nested:
            for (info, value, mode) in [("Oisogaininfo", "gcv", "gcm"), ("Oshutterinfo", "ssv", "ssm"), ("Oirisinfo", "av", "am")] {
                var object: [String: Any] = [:]
                if keys.contains(value) { object["Ovalue"] = node(value) }
                if keys.contains(mode), state.values[mode] != nil { object["Omode"] = node(mode) }
                if !object.isEmpty { result[info] = object }
            }
            var balance: [String: Any] = [:]
            if keys.contains("wbm") { balance["Omode"] = node("wbm") }
            if keys.contains("wbv") { balance["Ovalue"] = ["kelvinvalue": state.values["wbv"]!, "ccvalue": "0"] }
            if !balance.isEmpty { result["Owbinfo"] = balance }
            if all {
                result.merge(["recfmt": "xf-avc", "camid": "SECRETNAME", "mode": state.mode, "Opower": ["Obatt": ["percent": "80", "rtime": 95]],
                              "Omedia": ["Osda": ["state": "normal", "select": 1, "rtime": 42], "Osdb": ["state": "n", "select": 0, "rtime": -1]],
                              "Onew": ["pv": "surprise", "en": 1]]) { $1 }
            }
        }
        return result
    }

    /// Asks for its data like Canon's page does.
    static let page = """
    <html><head><title>Remote</title><script src="/wpd/VXXX00/js/rc/common.js"></script></head><body><script>
    document.cookie = 'productId=VXXX00'; document.cookie = 'brlang=0';
    const ask = (path, next) => { const r = new XMLHttpRequest(); r.open('GET', path); r.onload = () => next && next(); r.send(); };
    ask('/api/acnt/login', () => ask('/api/cam/getcurprop?seq=0', () => ask('/api/cam/setprop?gcv=3200', () => { document.title = 'done'; })));
    </script></body></html>
    """

    /// A grey JPEG of 4 × 4 pixels.
    static let picture: Data = {
        let url = FileManager.default.temporaryDirectory.appending(path: "r5c-remote-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try! PixelFrame(width: 4, height: 4, bgra: .init(repeating: 128, count: 64)).write(to: url, as: .jpeg)
        return try! Data(contentsOf: url)
    }()
}

struct FakeTransport: RemoteTransport {
    let camera: FakeCamera

    var loginQuery: String { "?uname=Full&pw=p%26ss%20w" }

    func send(_ path: String, cookies: [String: String], timeout: Duration) async throws -> RemoteResponse { try await get(path, cookies: cookies, credentials: .none, timeout: timeout) }

    func get(_ path: String, cookies: [String: String], credentials: Credentials, timeout: Duration) async throws -> RemoteResponse {
        try Task.checkCancellation()
        let (status, body, set) = camera.answer(path, cookies: cookies)
        return RemoteResponse(status: status, body: body, cookies: set)
    }

    func close() {}
}

/// The same camera behind a real web server that asks for a password.
final class FakeServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "r5c.tests.server")
    let port: UInt16

    /// Faults of real networks.
    struct Faults: Sendable {
        /// Carries out the command, then closes the connection instead of answering.
        var dropsAnswerTo: String?
        /// Accepts connections but never answers.
        var isSilent = false
        var redirect: String?
    }

    let faults: OSAllocatedUnfairLock<Faults>
    let received = OSAllocatedUnfairLock(initialState: [String]())

    init(_ camera: FakeCamera, password: String, faults: Faults = Faults()) async throws {
        self.faults = OSAllocatedUnfairLock(initialState: faults)
        let faults = self.faults, received = received
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        let queue = queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.serve(connection, camera, "Basic " + Data("Full:\(password)".utf8).base64EncodedString(), faults, received)
        }
        port = await withCheckedContinuation { done in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume(returning: listener.port!.rawValue) } }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private static func serve(_ connection: NWConnection, _ camera: FakeCamera, _ expected: String, _ faults: OSAllocatedUnfairLock<Faults>, _ log: OSAllocatedUnfairLock<[String]>, _ received: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            let received = received + (data ?? Data())
            guard let end = received.range(of: Data("\r\n\r\n".utf8)) else {
                if !isComplete, error == nil { serve(connection, camera, expected, faults, log, received) } else { connection.cancel() }
                return
            }
            let lines = String(decoding: received[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let path = String(lines[0].split(separator: " ")[1]), fault = faults.withLock { $0 }
            log.withLock { $0.append(path + (lines.contains { $0.lowercased().hasPrefix("authorization:") } ? " +password" : "")) }
            if fault.isSilent { return }
            if let target = fault.redirect {
                connection.send(content: Data("HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\n\r\n".utf8), completion: .contentProcessed { _ in serve(connection, camera, expected, faults, log) })
                return
            }
            func header(_ name: String) -> String? { lines.first { $0.lowercased().hasPrefix(name + ":") }.map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) } }
            let cookies = Dictionary((header("cookie") ?? "").components(separatedBy: "; ").compactMap { part -> (String, String)? in
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                return pair.count == 2 ? (pair[0], pair[1]) : nil
            }, uniquingKeysWith: { $1 })
            let (status, body, set): (Int, Data, [String: String])
            if cookies["acid"] == nil, header("authorization") != expected { (status, body, set) = (401, Data(), [:]) } else { (status, body, set) = camera.answer(path, cookies: cookies) }
            if let dropped = fault.dropsAnswerTo, path.contains(dropped) { return connection.cancel() }
            var head = "HTTP/1.1 \(status) X\r\nContent-Length: \(body.count)\r\n"
            if status == 401 { head += "WWW-Authenticate: Basic realm=\"Camera\"\r\n" }
            for (name, value) in set { head += "Set-Cookie: \(name)=\(value); path=/\r\n" }
            connection.send(content: Data((head + "\r\n").utf8) + body, completion: .contentProcessed { _ in serve(connection, camera, expected, faults, log) })
        }
    }
}
