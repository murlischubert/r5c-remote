import CameraCore
import Foundation

/// Control in VIDEO mode through the web server of the camera, which Canon calls Browser Remote.
/// On the R5 C it needs the WFT-R10. The interface is not documented by Canon. What is known comes from
/// open-source projects for the C100 Mark II, XF405 and XF705, so every change is checked against what the camera reports.
public actor BrowserRemoteCamera: CameraBackend {
    public nonisolated let displayName = "EOS R5 C (Browser Remote)"

    private let transport: any RemoteTransport
    private let address: String
    private let log: ConnectionLog
    private let confirmation: Duration
    private let firstTimeout: Duration
    private let knockInterval: Duration
    private var cookies: [String: String] = [:]
    private var state = RemoteState()
    private var sequence = 0
    private var polling: Task<Void, Never>?
    private var failure: CameraError?
    private var isConnected = false
    private var isClosed = false
    private var isShowingLiveView = false
    private var liveViewStart = ContinuousClock.now
    private var watching: Task<Void, Never>?
    private var lastAnswer = ContinuousClock.now
    /// State of the modes when the lists were read. Another mode has other lists.
    private var listBasis: [String] = []

    private static let pollTimeout = Duration.seconds(40)
    /// The camera keeps an abandoned request open for about 30 seconds and refuses new ones until then.
    private static let busyLimit = Duration.seconds(35)
    private static let toleratedFailures = 3, firstAttempts = 5

    /// `confirmation` is how long the camera may take to report a change.
    public init(transport: any RemoteTransport, log: ConnectionLog, address: String = "this address", confirmation: Duration = .seconds(3), firstTimeout: Duration = .seconds(6), knockInterval: Duration = .seconds(5)) {
        self.transport = transport
        self.address = address
        self.log = log
        self.confirmation = confirmation
        self.firstTimeout = firstTimeout
        self.knockInterval = knockInterval
    }

    public init(access: RemoteAccess, log: ConnectionLog) {
        log.begin("App connects", hiding: [access.url.host() ?? "", access.user, access.password])
        self.init(transport: HTTPTransport(access: access, log: log), log: log, address: access.url.absoluteString)
    }

    // MARK: - Connection

    public func connect() async throws -> CameraInfo {
        try await logIn()
        try await readEverything()
        if state.refusesControl { throw Self.mediaMode }
        await readChoices()
        guard !isClosed else { throw CancellationError() }
        isConnected = true
        polling = Task { await self.poll() }
        watching = Task { await self.watchOver() }
        return CameraInfo(model: "Canon EOS R5 C", mode: .video, capabilities: [.settings, .movieRecording, .focusDrive, .liveView])
    }

    public func disconnect() async {
        isClosed = true
        polling?.cancel()
        polling = nil
        watching?.cancel()
        watching = nil
        let wasLoggedIn = cookies["acid"] != nil
        isConnected = false
        if isShowingLiveView { _ = try? await ask("cam/lv?cmd=stop", timeout: .seconds(2)) }
        isShowingLiveView = false
        // Frees the only session of the camera, otherwise the next connection has to wait.
        if wasLoggedIn { _ = try? await ask("acnt/logout", timeout: .seconds(2)) }
        cookies = [:]
        transport.close()
    }

    private func logIn() async throws {
        // The start page names the product, which the camera expects as a cookie later on.
        let page = try await firstAnswer()
        if page.status == 401 { throw CameraError.loginFailed }
        let html = String(decoding: page.body, as: UTF8.self)
        if let match = html.firstMatch(of: /\/wpd\/([A-Za-z0-9]+)\//) { cookies["productId"] = String(match.1) }

        // Known cameras differ here. The first way is the one a browser would use.
        var results: [String] = []
        for (query, credentials) in [("", Credentials.whenAsked), ("", .always), (transport.loginQuery, .always)] {
            let answer = try await request("/api/acnt/login" + query, credentials: credentials, timeout: .seconds(8))
            let result = answer.status == 401 || answer.status == 403 ? "refused" : JSONValue(answer.body)?["res"]?.text ?? "unknown"
            results.append(result)
            if result == "ok" { break }
        }
        guard results.last == "ok" else {
            if results.contains("errsession") || results.contains("busy") { throw CameraError.sessionTaken }
            throw results.contains("refused") ? CameraError.loginFailed : Self.notBrowserRemote
        }

        if let info = try? await ask("sys/getdevinfo") {
            if let product = info["productId"]?.text, !product.isEmpty { cookies["productId"] = product }
            if let language = info["lang"]?.text { cookies["brlang"] = language }
        }
        if cookies["brlang"] == nil { cookies["brlang"] = "0" }
    }

    /// On the first connection macOS asks whether the app may use the local network. Until that is answered, requests time out,
    /// so a timeout alone does not mean that there is no camera.
    private func firstAnswer() async throws -> RemoteResponse {
        for _ in 1..<Self.firstAttempts {
            do {
                let answer = try await transport.get("/", cookies: cookies, credentials: .whenAsked, timeout: firstTimeout)
                cookies.merge(answer.cookies) { $1 }
                return answer
            } catch let error as URLError where [.timedOut, .notConnectedToInternet, .networkConnectionLost].contains(error.code) {
                try await Task.sleep(for: .milliseconds(300))
            } catch is URLError { break }
            if isClosed { throw CancellationError() }
        }
        return try await request("/", credentials: .whenAsked, timeout: firstTimeout)
    }

    /// The first request returns all values. After a connection that has just ended, the camera can refuse it
    /// for up to 30 seconds, until it has given up the older request.
    private func readEverything() async throws {
        let deadline = ContinuousClock.now + Self.busyLimit
        while true {
            if isClosed { throw CancellationError() }
            do {
                take(try await ask("cam/getcurprop?seq=0", timeout: Self.pollTimeout))
                return
            } catch CameraError.sessionTaken where ContinuousClock.now < deadline {
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func readChoices() async {
        for control in RemoteState.controls where state.value(control) != nil {
            for property in control.properties {
                let list = try? await choices(of: property)
                // An old list would offer values that no longer exist.
                state.choices[property] = list
                if list != nil { break }
            }
        }
        listBasis = state.listBasis
    }

    public func reload() async throws {
        try requireConnection()
        await readChoices()
    }

    private func choices(of property: String) async throws -> [String]? {
        guard case .object(let answer) = try await ask("cam/getprop?r=\(property)") else { return nil }
        for value in answer.values {
            if case .array(let list)? = value["rv"], !list.isEmpty { return list.compactMap(\.text) }
        }
        return nil
    }

    // MARK: - Watching

    /// Keeps exactly one request open. Newer cameras hold it until something changes, older ones answer at once.
    private func poll() async {
        var failures = 0, busySince: ContinuousClock.Instant?
        while !Task.isCancelled, isConnected {
            let start = ContinuousClock.now
            do {
                take(try await ask("cam/getcurprop?seq=\(sequence)", timeout: Self.pollTimeout))
                failures = 0
                busySince = nil
                // Somebody has changed a mode on the camera, or the lens.
                if state.listBasis != listBasis { await readChoices() }
                if ContinuousClock.now - start < .milliseconds(200) { try await Task.sleep(for: .milliseconds(200)) }
            } catch is CancellationError {
                return
            } catch CameraError.sessionTaken where ContinuousClock.now - (busySince ?? .now) < Self.busyLimit {
                busySince = busySince ?? .now
                try? await Task.sleep(for: .seconds(1))
            } catch let error as URLError where error.code == .timedOut {
                // Nothing has changed for a long time.
                continue
            } catch {
                guard !Task.isCancelled, isConnected else { return }
                failures += 1
                guard failures >= Self.toleratedFailures || error as? CameraError == Self.expired else {
                    try? await Task.sleep(for: .milliseconds(700))
                    continue
                }
                fail(error as? CameraError == Self.expired ? Self.expired : Self.interrupted)
                return
            }
        }
    }

    private static let interrupted = CameraError.connectionLost("The network connection to the camera was interrupted.")
    private static let mediaMode = CameraError.deviceFailure("The camera does not accept control right now. Press its MEDIA button to return from MEDIA to CAMERA mode.")

    private func fail(_ error: CameraError) {
        guard failure == nil, isConnected else { return }
        log.add("Connection given up: \(error.localizedDescription)")
        failure = error
    }

    /// A camera without power or out of range does not say goodbye: the open request would simply never be answered.
    /// So the app knocks whenever it has not heard anything for a while. Any answer counts as a sign of life.
    private func watchOver() async {
        var silent = 0
        while !Task.isCancelled, failure == nil {
            try? await Task.sleep(for: knockInterval)
            guard !Task.isCancelled, ContinuousClock.now - lastAnswer >= knockInterval else { silent = 0; continue }
            let heard = (try? await transport.get("/api/sys/getdevinfo", cookies: cookies, credentials: .none, timeout: knockInterval)) != nil
            guard !Task.isCancelled else { return }
            if heard { lastAnswer = .now }
            silent = heard ? 0 : silent + 1
            if silent >= 2 { return fail(Self.interrupted) }
        }
    }

    private func take(_ answer: JSONValue) {
        if let next = answer["seq"]?.integer { sequence = next }
        state.merge(answer)
    }

    // MARK: - Requests

    private static let notBrowserRemote = CameraError.deviceFailure("Something answers at this address, but not the camera's Browser Remote. Check the address, and that the connection setting includes Browser Remote.")
    private static let expired = CameraError.connectionLost("The camera ended the session.")

    private static func error(for result: String) -> CameraError {
        switch result {
        case "busy", "errsession" : .sessionTaken
        case "rootredirect": expired
        case "failparam": .deviceFailure("The camera does not know this command.")
        default: .deviceFailure("The camera answered “\(result)”.")
        }
    }

    private func request(_ path: String, credentials: Credentials = .none, timeout: Duration) async throws -> RemoteResponse {
        do {
            let answer = try await transport.get(path, cookies: cookies, credentials: credentials, timeout: timeout)
            lastAnswer = .now
            cookies.merge(answer.cookies) { $1 }
            return answer
        } catch let error as URLError where !isConnected && error.code != .cancelled {
            switch error.code {
            case .appTransportSecurityRequiresSecureConnection:
                throw CameraError.deviceFailure("macOS only allows an unencrypted connection to addresses in the local network. Enter the IP address that the camera shows instead of a name.")
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .secureConnectionFailed:
                throw CameraError.deviceFailure("macOS does not trust the certificate of the camera. Use http:// instead of https://, or install the certificate that Canon's page offers under its settings.")
            default: throw CameraError.unreachable(address)
            }
        }
    }

    /// Sends a request below /api/ and checks the “res” field that every answer has.
    @discardableResult
    private func ask(_ path: String, timeout: Duration = .seconds(5)) async throws -> JSONValue {
        let answer = try await request("/api/" + path, timeout: timeout)
        return try check(answer)
    }

    /// For commands that must reach the camera once at most. Without an answer nobody knows whether they did,
    /// so the caller has to look at what the camera reports.
    private func command(_ path: String) async throws {
        guard let answer = try? await transport.send("/api/" + path, cookies: cookies, timeout: .seconds(5)) else { return }
        lastAnswer = .now
        _ = try check(answer)
    }

    private func check(_ answer: RemoteResponse) throws -> JSONValue {
        if answer.status == 401 || answer.status == 403 { throw Self.expired }
        guard answer.status == 200, let value = JSONValue(answer.body) else { throw CameraError.deviceFailure("The camera answered with an error (\(answer.status)).") }
        let result = value["res"]?.text ?? "ok"
        guard result == "ok" else { throw isConnected && result == "errsession" ? Self.expired : Self.error(for: result) }
        return value
    }

    private func requireConnection() throws {
        if let failure { throw failure }
        guard isConnected else { throw CameraError.notConnected }
    }

    private func requireControl() throws {
        try requireConnection()
        if state.refusesControl { throw Self.mediaMode }
    }

    // MARK: - Settings

    public func settings() async throws -> [CameraSetting] {
        try requireConnection()
        return state.settings
    }

    public func status() async throws -> CameraStatus? {
        try requireConnection()
        return state.status
    }

    public func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        try requireControl()
        let (control, current) = try control(for: key)
        guard !current.isReadOnly else { throw CameraError.readOnly(key) }
        guard current.choices.contains(value) else { throw CameraError.invalidValue(key, value) }
        let property = state.listedProperty(control) ?? control.properties[0]
        let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._"))) ?? value
        try await ask("cam/setprop?\(property)=\(encoded)")
        // The camera answers “ok” even to values it ignores. Only what it reports afterwards counts.
        guard await waits(for: { $0.value(control).map { RemoteState.isSame($0, value) } ?? false }) else {
            throw CameraError.deviceFailure("The camera did not change “\(current.label)” to \(current.format.text(value)). It may not be available with the current settings.")
        }
        // A new mode brings a new list of values, for example angles instead of speeds.
        if state.listBasis != listBasis { await readChoices() }
        return try self.control(for: key).setting
    }

    public func step(_ key: SettingKey, up: Bool) async throws -> CameraSetting {
        try requireControl()
        let (control, current) = try control(for: key)
        guard current.isStepped, !current.isReadOnly, var parameter = control.step else { throw CameraError.readOnly(key) }
        if key == .iso, current.format != .gain { parameter = "iso" }
        // For the iris, the camera's “plus” means more light, which is a lower number.
        try await command("cam/drivelens?\(parameter)=\(up != (key == .aperture) ? "plus" : "minus")")
        // At the end of the range nothing changes, which is not an error.
        _ = await waits(for: { $0.value(control) != current.value })
        return try self.control(for: key).setting
    }

    private func control(for key: SettingKey) throws -> (RemoteState.Control, setting: CameraSetting) {
        try requireConnection()
        guard let control = RemoteState.controls.first(where: { $0.key == key }), let setting = state.setting(control) else { throw CameraError.unsupported(key.rawValue) }
        return (control, setting)
    }

    private func waits(for condition: (RemoteState) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + confirmation
        while !condition(state) {
            guard ContinuousClock.now < deadline, failure == nil, (try? await Task.sleep(for: .milliseconds(30))) != nil else { return false }
        }
        return true
    }

    // MARK: - Recording, focus, live view

    /// The only command is a toggle, so it is sent only if the camera reports the opposite state.
    public func setRecording(_ recording: Bool) async throws {
        try requireControl()
        let target: CameraStatus.Recording = recording ? .recording : .standby
        let now = state.status.recording
        guard now != target else { return }
        guard now != .unknown else { throw CameraError.deviceFailure("The camera reports an unknown recording state, so nothing was sent. Use the button on the camera.") }
        let before = state.status
        try await command("cam/rec?cmd=trig")
        if recording, RecordingMode.reported(before.recordingText) == .frame {
            // The camera takes a few frames and stops by itself, often before anybody has asked. The timecode has moved on then.
            guard before.timecode != nil else { return }
            guard await waits(for: { $0.status.recording == .recording || $0.status.timecode != before.timecode }) else {
                throw CameraError.deviceFailure("The camera did not report a new frame. Check the card, the key lock and the messages on its screen.")
            }
            return
        }
        guard await waits(for: { $0.status.recording == target }) else {
            throw CameraError.deviceFailure(recording ? "The camera did not start the clip. Check the card, the key lock and the messages on its screen." : "The camera did not report that recording has stopped. Check it on the camera.")
        }
    }

    public func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {
        try requireControl()
        let step = switch size { case .small: 1; case .medium: 2; case .large: 3 }
        try await command("cam/drivelens?fl=\(direction == .near ? "near" : "far")\(step)")
    }

    /// Small and slow: 680 × 383 at 5 to 10 pictures per second on a C100 Mark II.
    public func liveViewFrame() async throws -> PixelFrame {
        try requireConnection()
        if !isShowingLiveView {
            try await ask("cam/lv?cmd=start&sz=l")
            isShowingLiveView = true
            liveViewStart = .now
        }
        let time = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)\(secondFraction: .fractional(3))", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        var answer = try await request("/api/cam/lvgetimg?d=\(time)", timeout: .seconds(5))
        // 503 means that the first picture is not ready yet.
        while answer.status == 503, ContinuousClock.now - liveViewStart < .seconds(6) {
            try await Task.sleep(for: .milliseconds(150))
            answer = try await request("/api/cam/lvgetimg?d=\(time)", timeout: .seconds(5))
        }
        guard answer.status == 200, let frame = PixelFrame(imageData: answer.body) else {
            isShowingLiveView = false
            throw CameraError.deviceFailure("Live view returned no picture.")
        }
        return frame
    }

    public func capture(_ exposure: Exposure) async throws -> CaptureResult { throw CameraError.unsupported("still capture") }
}
