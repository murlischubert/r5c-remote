import CameraCore
import Foundation
import os
import Testing
@testable import BrowserRemote
@testable import BrowserRemoteFakes

private func connected(_ fake: FakeCamera, log: ConnectionLog = ConnectionLog()) async throws -> BrowserRemoteCamera {
    let camera = BrowserRemoteCamera(transport: FakeTransport(camera: fake), log: log, confirmation: .seconds(2))
    let info = try await camera.connect()
    #expect(info.mode == .video && info.capabilities.contains(.movieRecording) && !info.capabilities.contains(.stillCapture))
    return camera
}

private func setting(_ key: SettingKey, _ camera: BrowserRemoteCamera) async throws -> CameraSetting {
    try #require(try await camera.settings().first { $0.key == key })
}

/// Waits until the camera object knows about a change.
private func eventually(_ what: Comment, _ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while try await !condition() {
        try #require(ContinuousClock.now < deadline, what)
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Test(arguments: FakeCamera.Dialect.allCases)
func readsBothDialects(_ dialect: FakeCamera.Dialect) async throws {
    let camera = try await connected(FakeCamera(dialect))
    #expect(try await setting(.iso, camera).value == "800")
    #expect(try await setting(.shutterSpeed, camera).displayValue == "180°")
    #expect(try await setting(.shutterMode, camera).displayValue == "Angle")
    #expect(try await setting(.aperture, camera).displayValue == "f/4.0")
    #expect(try await setting(.whiteBalance, camera).displayValue == "Kelvin")
    #expect(try await setting(.colorTemperature, camera).displayValue == "5600 K")
    #expect(try await setting(.battery, camera).value == (dialect == .flat ? "75%" : "80% · 95 min"))
    let status = try #require(try await camera.status())
    #expect(status.recording == .standby && status.recordingText == "STBY" && status.timecode == "02:29:22:14")
    #expect(status.slots.map(\.state) == [.ready, .empty] && status.slots[0].isSelected && status.slots[0].minutes == (dialect == .flat ? 130 : 42))
    if dialect == .nested {
        #expect(status.format == "XF-AVC")
        // Unknown values are shown instead of being dropped.
        #expect(try await setting(SettingKey(rawValue: "Onew"), camera).value == "surprise")
    }
    await camera.disconnect()
}

@Test func setsValuesAndChecksTheAnswer() async throws {
    let fake = FakeCamera(.flat), camera = try await connected(fake)
    #expect(try await setting(.iso, camera).choices == ["800", "1600", "3200", "6400"])
    #expect(try await camera.set(.iso, to: "1600").value == "1600")
    // A new shutter mode brings its own values.
    #expect(try await camera.set(.shutterMode, to: "speed").value == "speed")
    #expect(try await setting(.shutterSpeed, camera).choices == ["1/50", "1/100"])
    #expect(try await camera.set(.shutterSpeed, to: "1/100").displayValue == "1/100")
    #expect(fake.requests.contains("/api/cam/setprop?ssv=1%2F100"))
    await #expect(throws: CameraError.invalidValue(.iso, "50")) { try await camera.set(.iso, to: "50") }
    await camera.disconnect()
}

@Test func reportsValuesTheCameraIgnores() async throws {
    let fake = FakeCamera(.flat)
    fake.state.withLock { _ = $0.ignored.insert("6400") }
    let camera = BrowserRemoteCamera(transport: FakeTransport(camera: fake), log: ConnectionLog(), confirmation: .milliseconds(400))
    _ = try await camera.connect()
    await #expect { try await camera.set(.iso, to: "6400") } throws: { ($0 as? CameraError)?.errorDescription?.contains("did not change") == true }
    #expect(try await setting(.iso, camera).value == "800")
    await camera.disconnect()
}

@Test func stepsWhereTheCameraGivesNoList() async throws {
    let fake = FakeCamera(.nested), camera = try await connected(fake)
    let iso = try await setting(.iso, camera)
    #expect(iso.isStepped && iso.choices.isEmpty && !iso.isReadOnly)
    #expect(try await camera.step(.iso, up: true).value == "1600")
    #expect(try await camera.step(.iso, up: false).value == "800")
    #expect(fake.requests.contains("/api/cam/drivelens?iso=plus"))
    await #expect(throws: CameraError.readOnly(.whiteBalance)) { try await camera.step(.whiteBalance, up: true) }
    await camera.disconnect()
}

@Test(arguments: FakeCamera.Dialect.allCases)
func recordingFollowsTheCamera(_ dialect: FakeCamera.Dialect) async throws {
    let fake = FakeCamera(dialect), camera = try await connected(fake)
    try await camera.setRecording(true)
    #expect(try await camera.status()?.recording == .recording)
    // The command is a toggle: asking for the same state again must not stop the recording.
    try await camera.setRecording(true)
    #expect(fake.requests.count { $0.contains("cmd=trig") } == 1)
    // Somebody presses the button on the camera.
    fake.state.withLock { $0.isRecording = false; $0.changed.insert("rec"); $0.sequence += 1 }
    try await eventually("stop on the camera") { try await camera.status()?.recording == .standby }
    await camera.disconnect()
}

/// The camera takes its frames faster than anybody asks. Each press is one command, and none is an error.
@Test(arguments: FakeCamera.Dialect.allCases)
func framesAreTakenOneAfterAnother(_ dialect: FakeCamera.Dialect) async throws {
    let fake = FakeCamera(dialect), camera = try await connected(fake)
    fake.state.withLock { $0.framesAtPress = 3; $0.changed.insert("rec"); $0.sequence += 1 }
    try await eventually("in the mode") { try await camera.status()?.recordingText == "FRM STBY" }
    for press in 1...3 {
        try await camera.setRecording(true)
        #expect(fake.requests.count { $0.contains("cmd=trig") } == press && fake.state.withLock { $0.framesTaken } == press * 3)
    }
    #expect(try await camera.status()?.recording == .standby)
    await camera.disconnect()
}

@Test func aFrameThatIsNotTakenIsSaid() async throws {
    let fake = FakeCamera(.flat)
    fake.state.withLock { ($0.framesAtPress, $0.ignoresRecording) = (1, true) }
    let camera = BrowserRemoteCamera(transport: FakeTransport(camera: fake), log: ConnectionLog(), confirmation: .milliseconds(300))
    _ = try await camera.connect()
    await #expect { try await camera.setRecording(true) } throws: { ($0 as? CameraError)?.errorDescription?.contains("new frame") == true }
    await camera.disconnect()
}

@Test func reportsARecordingThatDoesNotStart() async throws {
    let fake = FakeCamera(.flat)
    fake.state.withLock { $0.ignoresRecording = true }
    let camera = BrowserRemoteCamera(transport: FakeTransport(camera: fake), log: ConnectionLog(), confirmation: .milliseconds(300))
    _ = try await camera.connect()
    await #expect { try await camera.setRecording(true) } throws: { ($0 as? CameraError)?.errorDescription?.contains("did not start") == true }
    await camera.disconnect()
}

@Test func changesOnTheCameraArrive() async throws {
    let fake = FakeCamera(.nested), camera = try await connected(fake)
    fake.change("wbv", "3200")
    try await eventually("new temperature") { try await setting(.colorTemperature, camera).value == "3200" }
    // Neighbouring values of the same object survive.
    #expect(try await setting(.whiteBalance, camera).value == "kelvin")
    await camera.disconnect()
}

@Test func survivesSingleErrorsAndReportsLostConnections() async throws {
    let fake = FakeCamera(.flat), camera = try await connected(fake)
    fake.state.withLock { $0.failsNextPolls = 1 }
    try await eventually("failed request") { fake.state.withLock { $0.failsNextPolls == 0 } }
    fake.change("gcv", "3200")
    try await eventually("recovered") { try await setting(.iso, camera).value == "3200" }
    // Another device takes over the session.
    fake.state.withLock { $0.session = "other" }
    try await eventually("loss reported") {
        do { _ = try await camera.status(); return false } catch CameraError.connectionLost { return true }
    }
    await camera.disconnect()
}

@Test func explainsWhyItCannotConnect() async throws {
    let taken = FakeCamera(.flat)
    taken.state.withLock { $0.isTaken = true }
    await #expect(throws: CameraError.sessionTaken) { try await connected(taken) }
    let media = FakeCamera(.nested)
    media.state.withLock { $0.mode = "nonctrl" }
    await #expect { try await connected(media) } throws: { ($0 as? CameraError)?.errorDescription?.contains("MEDIA") == true }
}

@Test func waitsUntilAnOlderRequestHasEnded() async throws {
    let fake = FakeCamera(.nested)
    fake.state.withLock { $0.busyPolls = 1 }
    let camera = try await connected(fake)
    #expect(try await setting(.iso, camera).value == "800")
    await camera.disconnect()
}

@Test func freesTheSessionWhenDisconnecting() async throws {
    let fake = FakeCamera(.flat), camera = try await connected(fake)
    _ = try await camera.liveViewFrame()
    await camera.disconnect()
    #expect(fake.state.withLock { $0.session } == nil)
    #expect(fake.state.withLock { $0.isLiveViewOn } == false)
    await #expect(throws: CameraError.notConnected) { try await camera.settings() }
}

@Test func focusAndLiveView() async throws {
    let fake = FakeCamera(.flat), camera = try await connected(fake)
    try await camera.driveFocus(.near, .large)
    try await camera.driveFocus(.far, .small)
    #expect(fake.requests.contains("/api/cam/drivelens?fl=near3") && fake.requests.contains("/api/cam/drivelens?fl=far1"))
    #expect(try await camera.liveViewFrame().width == 4)
    await camera.disconnect()
}

// MARK: - Over a real network connection

@Test func worksOverHTTPWithPassword() async throws {
    let fake = FakeCamera(.flat), server = try await FakeServer(fake, password: "12345678"), log = ConnectionLog()
    defer { server.stop() }
    let access = try #require(RemoteAccess(address: "127.0.0.1:\(server.port)", user: "Full", password: "12345678"))
    let camera = BrowserRemoteCamera(access: access, log: log)
    _ = try await camera.connect()
    #expect(try await camera.set(.iso, to: "3200").value == "3200")
    try await camera.setRecording(true)
    #expect(try await camera.liveViewFrame().width == 4)
    await camera.disconnect()
    let report = log.report()
    #expect(report.contains("Ossv") && report.contains("setprop?gcv=3200"))
    for secret in ["12345678", "2ee", "SECRETNAME", "0123456789", "127.0.0.1", "Basic "] { #expect(!report.contains(secret), "\(secret)") }
}

@Test func wrongPasswordAndWrongAddress() async throws {
    let server = try await FakeServer(FakeCamera(.flat), password: "right")
    defer { server.stop() }
    let wrong = try #require(RemoteAccess(address: "http://127.0.0.1:\(server.port)", user: "Full", password: "wrong"))
    await #expect(throws: CameraError.loginFailed) { try await BrowserRemoteCamera(access: wrong, log: ConnectionLog()).connect() }
    let closed = try #require(RemoteAccess(address: "127.0.0.1:1", user: "a", password: "b"))
    await #expect(throws: CameraError.unreachable("http://127.0.0.1:1")) { try await BrowserRemoteCamera(access: closed, log: ConnectionLog()).connect() }
}

/// Answers only after a while, like a Mac whose user has not yet allowed access to the local network.
private final class LateTransport: RemoteTransport {
    private let fake = FakeTransport(camera: FakeCamera(.flat)), attempts = OSAllocatedUnfairLock(initialState: 0)
    private let refused: Int, code: URLError.Code
    var count: Int { attempts.withLock { $0 } }
    init(refused: Int, code: URLError.Code = .timedOut) { self.refused = refused; self.code = code }
    var loginQuery: String { "" }
    func send(_ path: String, cookies: [String: String], timeout: Duration) async throws -> RemoteResponse { try await get(path, cookies: cookies, credentials: .none, timeout: timeout) }
    func get(_ path: String, cookies: [String: String], credentials: Credentials, timeout: Duration) async throws -> RemoteResponse {
        if attempts.withLock({ $0 += 1; return $0 }) <= refused { throw URLError(code) }
        return try await fake.get(path, cookies: cookies, credentials: credentials, timeout: timeout)
    }
    func close() {}
}

@Test func waitsForTheLocalNetworkPermission() async throws {
    let late = LateTransport(refused: 3)
    let camera = BrowserRemoteCamera(transport: late, log: ConnectionLog())
    #expect(try await camera.connect().mode == .video)
    await camera.disconnect()
    let silent = LateTransport(refused: .max)
    await #expect(throws: CameraError.unreachable("this address")) { try await BrowserRemoteCamera(transport: silent, log: ConnectionLog()).connect() }
    #expect(silent.count == 5)
    // Somebody answers and refuses: there is nothing to wait for.
    let closed = LateTransport(refused: .max, code: .cannotConnectToHost)
    await #expect(throws: CameraError.unreachable("this address")) { try await BrowserRemoteCamera(transport: closed, log: ConnectionLog()).connect() }
    #expect(closed.count == 2)
}

// MARK: - Faults found in the review

/// URLSession repeats a request whose connection breaks. For a toggle that would stop the recording again.
@Test func recordIsSentOnceEvenIfTheAnswerIsLost() async throws {
    let fake = FakeCamera(.flat), server = try await FakeServer(fake, password: "12345678", faults: .init(dropsAnswerTo: "cmd=trig"))
    defer { server.stop() }
    let camera = BrowserRemoteCamera(access: try #require(RemoteAccess(address: "127.0.0.1:\(server.port)", user: "Full", password: "12345678")), log: ConnectionLog())
    _ = try await camera.connect()
    try await camera.setRecording(true)
    #expect(fake.requests.count { $0.contains("cmd=trig") } == 1)
    #expect(try await camera.status()?.recording == .recording)
    await camera.disconnect()
}

/// Answers until it is switched off, then stays silent like a camera without power.
private final class DyingTransport: RemoteTransport {
    private let fake: FakeTransport, isDead = OSAllocatedUnfairLock(initialState: false)
    init(_ camera: FakeCamera) { fake = FakeTransport(camera: camera) }
    var loginQuery: String { "" }
    func die() { isDead.withLock { $0 = true } }
    func send(_ path: String, cookies: [String: String], timeout: Duration) async throws -> RemoteResponse { try await get(path, cookies: cookies, credentials: .none, timeout: timeout) }
    func get(_ path: String, cookies: [String: String], credentials: Credentials, timeout: Duration) async throws -> RemoteResponse {
        if isDead.withLock({ $0 }) {
            try await Task.sleep(for: timeout)
            throw URLError(.timedOut)
        }
        return try await fake.get(path, cookies: cookies, credentials: credentials, timeout: timeout)
    }
    func close() {}
}

@Test func silentCameraIsNoticed() async throws {
    let transport = DyingTransport(FakeCamera(.flat))
    let camera = BrowserRemoteCamera(transport: transport, log: ConnectionLog(), knockInterval: .milliseconds(150))
    _ = try await camera.connect()
    transport.die()
    try await eventually("loss reported") {
        do { _ = try await camera.status(); return false } catch CameraError.connectionLost { return true }
    }
    await #expect(throws: CameraError.self) { try await camera.setRecording(true) }
}

@Test func triesTheOtherWaysToLogIn() async throws {
    let fake = FakeCamera(.nested)
    fake.state.withLock { $0.wantsLoginQuery = true }
    let camera = try await connected(fake)
    #expect(fake.state.withLock { $0.logins } == 3)
    await camera.disconnect()
}

@Test func passwordStaysWithTheCamera() async throws {
    let other = try await FakeServer(FakeCamera(.flat), password: "12345678")
    let server = try await FakeServer(FakeCamera(.flat), password: "12345678", faults: .init(redirect: "http://localhost:\(other.port)/"))
    defer { server.stop(); other.stop() }
    let access = try #require(RemoteAccess(address: "127.0.0.1:\(server.port)", user: "Full", password: "12345678"))
    await #expect(throws: CameraError.self) { try await BrowserRemoteCamera(access: access, log: ConnectionLog()).connect() }
    #expect(other.received.withLock { $0 }.isEmpty)
}

@Test func firstPictureMayTakeAMoment() async throws {
    let fake = FakeCamera(.flat), camera = try await connected(fake)
    fake.state.withLock { $0.latePictures = 3 }
    #expect(try await camera.liveViewFrame().width == 4)
    await camera.disconnect()
}

@Test func listsFollowTheModeOfTheBody() async throws {
    let fake = FakeCamera(.flat), camera = try await connected(fake)
    #expect(try await setting(.shutterSpeed, camera).choices.contains("180.00"))
    fake.change("ssv", "1/50")
    fake.change("ssm", "speed")
    try await eventually("speeds offered") { try await setting(.shutterSpeed, camera).choices == ["1/50", "1/100"] }
    _ = try await camera.set(.shutterMode, to: "off")
    try await eventually("nothing to choose") { let shutter = try await setting(.shutterSpeed, camera); return shutter.choices.isEmpty }
    await camera.disconnect()
}

@Test func mediaModeIsExplained() async throws {
    let fake = FakeCamera(.flat), camera = try await connected(fake)
    fake.state.withLock { $0.mode = "nonctrl"; $0.changed.insert("mode"); $0.sequence += 1 }
    try await eventually("mode shown") { try await camera.status()?.recordingText == "MEDIA" }
    await #expect { try await camera.setRecording(true) } throws: { ($0 as? CameraError)?.errorDescription?.contains("MEDIA button") == true }
    #expect(!fake.requests.contains { $0.contains("cmd=trig") })
    await camera.disconnect()
}

@Test func higherMeansAHigherNumberForTheIris() async throws {
    let fake = FakeCamera(.nested), camera = try await connected(fake)
    #expect(try await camera.step(.aperture, up: true).displayValue == "f/5.6")
    #expect(try await camera.step(.aperture, up: false).displayValue == "f/2.8")
    await camera.disconnect()
}

@Test func reportKeepsWhatMatters() {
    let log = ConnectionLog()
    log.begin("First attempt", hiding: ["Anna Müller"])
    log.add(path: "/", status: 401, headers: ["WWW-Authenticate": "Digest realm=\"Canon\"", "X-Other": "1"], duration: .zero, body: Data("<html>Login for Anna%20M%C3%BCller</html>".utf8))
    for number in 0..<1000 { log.add(path: "/api/cam/getcurprop?seq=\(number + 1)", status: 200, headers: [:], duration: .zero, body: Data(#"{"res":"ok"}"#.utf8)) }
    log.add(path: "/api/cam/setprop?gcv=800", status: 200, headers: [:], duration: .zero, body: Data())
    log.begin("Second attempt", hiding: [])
    let report = log.report(heading: "R5C Remote 1.0")
    #expect(report.hasPrefix("R5C Remote 1.0") && report.contains("First attempt") && report.contains("Second attempt"))
    #expect(report.contains("Digest realm") && report.contains("<html>Login for removed</html>") && !report.contains("X-Other"))
    #expect(report.contains("setprop?gcv=800") && report.contains("seq=2)") == false && report.contains("seq=1000 ") && report.contains("740 repeated status requests left out"))
}

/// The end of a long session matters most in a report.
@Test func longReportsKeepTheLatestEvents() {
    let log = ConnectionLog()
    log.begin("First", hiding: [])
    for number in 0..<5000 { log.add("event \(number)") }
    log.add("the error at the end")
    let report = log.report()
    #expect(report.contains("===== First") && report.contains("event 10\n") && report.contains("event 4999\n") && report.contains("the error at the end"))
    #expect(report.contains("… 2002 entries from the middle of the session left out …") && !report.contains("repeated status requests"))
}

// MARK: - Details

@Test func readsAddresses() {
    func url(_ text: String) -> String? { RemoteAccess(address: text, user: "", password: "")?.url.absoluteString }
    #expect(url("192.168.0.80") == "http://192.168.0.80")
    #expect(url(" http://192.168.0.80:8080/ ") == "http://192.168.0.80:8080")
    #expect(url("https://camera.local/login") == "https://camera.local")
    for wrong in ["", "   ", "ftp://192.168.0.80", "two words", "http://user:pw@192.168.0.80", "192.168.0.80:80800", "192.168.0.80:0"] { #expect(url(wrong) == nil, "\(wrong)") }
}

@Test func understandsRecordingWords() {
    for word in ["Rec", "rec", "pre_rec_rec", "FrmRec", "frm_rec", "IntRec", "SFRec", "sf_rec"] { #expect(RemoteState.recording(word) == .recording, "\(word)") }
    for word in ["Stby", "stby", "pre_rec", "pre_rec_stby", "frm_stby", "int", "sf_off", "sf_stby", "off"] { #expect(RemoteState.recording(word) == .standby, "\(word)") }
    // Between two frames of an interval, which is not the end of the clip.
    for word in ["int_wait", "IntRecWait", "wait"] { #expect(RemoteState.recording(word) == .recording, "\(word)") }
    #expect(RemoteState.recordingLabel("int_wait") == "INT WAIT" && RecordingMode.reported("INT WAIT") == .interval)
    #expect(RemoteState.recording("") == .unknown && RemoteState.recording("warning") == .unknown)
    #expect(RemoteState.recordingLabel("sf_stby") == "S&F STBY" && RemoteState.recordingLabel("pre_rec_rec") == "PRE REC")
}

@Test func comparesValuesLikeThePeopleWhoReadThem() {
    #expect(RemoteState.isSame("[850]", "850") && RemoteState.isSame("F2.8", "2.8") && RemoteState.isSame("180.00", "180") && RemoteState.isSame("5600K", "5600"))
    #expect(!RemoteState.isSame("1/50", "1/5") && !RemoteState.isSame("off", "on") && !RemoteState.isSame("800", "8000"))
}

@Test func reportHidesPersonalData() {
    let text = #"{"serialNum":"123","camid":"My \"Cam\"","nickname":"Anna","mac":"AA:BB:CC:DD:EE:FF","Oav":{"pv":"2.8"}} /login?uname=Full&pw=secret at 10.0.0.5"#
    let clean = ConnectionLog.clean(text, hiding: ["10.0.0.5"])
    for secret in ["123", "Cam", "Anna", "AA:BB", "Full", "secret", "10.0.0.5"] { #expect(!clean.contains(secret), "\(secret)") }
    #expect(clean.contains(#""Oav":{"pv":"2.8"}"#))
}
