import CameraCore
import CoreGraphics
import Foundation

/// Photo control over USB. Only connect while the camera's switch is on PHOTO:
/// in VIDEO the R5 C has been reported to freeze (libgphoto2 issue 984).
public actor USBCamera: CameraBackend {
    public nonisolated let displayName = "USB camera"
    private let makeTransport: @Sendable () throws -> any HelperTransport
    private let log: ConnectionLog?
    private let claimPause: Duration
    private var transport: (any HelperTransport)?
    /// Name of the connected camera, for lists that libgphoto2 does not take from the camera.
    private var model: String?
    private var dialect = BrandDialect(brand: .canon)
    /// While the shutter is open or the release is held down, everything else waits.
    private enum Hold { case none, burst, bulb }
    private var hold = Hold.none
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Files that arrived together with a long exposure, but belong to other photos.
    private var late: [CapturedFile] = []
    private var sensor: CGSize?
    private var focusList: [FocusFrame] = []
    /// The live view shows all of the sensor, so its places are those of the sensor.
    private var showsAll = false

    /// macOS opens every new camera itself for a moment, so the first attempts may find it taken.
    private static let claimAttempts = 6
    /// If the app stops answering, the helper lets go of the release after this time.
    private static let burstLimit = 60.0
    /// Longer than the helper can take for pressing or letting go, including a USB transfer that hangs for 20 s.
    private static let patience = Duration.seconds(75)

    public init(log: ConnectionLog? = nil, claimPause: Duration = .milliseconds(1500), transport: @escaping @Sendable () throws -> any HelperTransport) {
        self.log = log
        self.claimPause = claimPause
        makeTransport = transport
    }

    public init(helper: URL, log: ConnectionLog? = nil, waitingRoom: URL = WaitingRoom.standard) { self.init(log: log) { try HelperProcess(executable: helper, arguments: [waitingRoom.path(percentEncoded: false)]) } }

    public func connect() async throws -> CameraInfo {
        await disconnect()
        log?.begin("USB", hiding: [])
        transport = try makeTransport()
        do {
            let camera = try await open()
            model = camera.model
            let brand = CameraBrand(model: camera.model) ?? .canon
            dialect = BrandDialect(brand: brand)
            sensor = brand == .canon ? EOSModel.sensor(camera.model) : nil
            let (settings, features) = try await readSettings()
            log?.add("Offers: \(features.map(\.rawValue).sorted().joined(separator: ", "))\n" + Self.summary(settings))
            let serial = ["eosserialnumber", "serialnumber"].lazy.compactMap { name in settings.first { $0.name == name }?.value }.first { !$0.isEmpty }, identity = serial.map { (camera.model + $0).hashValue }
            guard brand == .canon else {
                // Everything else needs to know the camera better than the driver does.
                return CameraInfo(model: brand.displayName(camera.model), mode: .photo, capabilities: features.contains(.preview) ? [.settings, .stillCapture, .fileTransfer, .liveView] : [.settings, .stillCapture, .fileTransfer], identity: identity)
            }
            var capabilities: CameraCapabilities = [.settings, .stillCapture, .liveView, .fileTransfer]
            if features.contains(.focusDrive) { capabilities.insert(.focusDrive) }
            if features.contains(.release) { capabilities.insert(.burst) }
            if !features.isDisjoint(with: [.bulb, .release]) { capabilities.insert(.bulb) }
            // Without the size of the sensor, nobody knows which part of the picture a frame belongs to.
            if sensor != nil {
                if features.contains(.focusFrames) { capabilities.insert(.focusFrames) }
                if features.contains(.touchFocus) { capabilities.insert(.touchFocus) }
            }
            return CameraInfo(model: EOSModel.displayName(camera.model), mode: .photo, capabilities: capabilities, identity: identity)
        } catch {
            await disconnect()
            throw error
        }
    }

    /// Asking again is harmless: nothing is sent to a camera that another program holds.
    private func open() async throws -> HelperCamera {
        var attempt = 1
        while true {
            guard case .cameras(let cameras) = try await send(.detect, timeout: .seconds(15)).reply else { throw Self.unexpected }
            // The order of the bus says nothing. Among equals the first one stays the first, as before.
            let known = (0...2).flatMap { rank in cameras.filter { CameraBrand(model: $0.model) != nil && CameraBrand.rank($0.model) == rank } }
            guard let camera = known.first(where: { !CameraBrand.isStorage($0.model) }) else {
                if let reader = known.first, let brand = CameraBrand(model: reader.model) { throw CameraError.deviceFailure("\(CameraError.notFound.localizedDescription) (\(brand.displayName(reader.model)) is there, but only as a card reader. \(brand.usbHint))") }
                throw CameraError.notFound
            }
            do {
                try await expectDone(.open(camera), timeout: .seconds(30))
                return camera
            } catch CameraError.inUse where attempt < Self.claimAttempts {
                attempt += 1
                try await Task.sleep(for: claimPause)
            }
        }
    }

    public func disconnect() async {
        setHold(.none)
        late = []
        (focusList, showsAll) = ([], false)
        guard let transport else { return }
        self.transport = nil
        await transport.finish()
    }

    public func settings() async throws -> [CameraSetting] {
        await untilReleased()
        return SettingCatalog.settings(dialect.settings(try await readSettings().settings), model: model)
    }

    public func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        await untilReleased()
        let native = dialect.native(key.rawValue, value)
        guard case .setting(let item) = try await send(.set(name: native.name, value: native.value), timeout: .seconds(15)).reply else { throw Self.unexpected }
        return SettingCatalog.setting(dialect.setting(item))
    }

    public func capture(_ exposure: Exposure) async throws -> CaptureResult {
        await untilReleased()
        if case .bulb(let duration) = exposure { return try await expose(for: duration) }
        let focus: HelperFocus = switch exposure { case .keepingFocus: .keep; case .lockedFocus: .lock; default: .usual }
        // libgphoto2 gives up by itself after 90 s, and the helper may try two ways. Ending it before that could block the camera.
        guard case .files(let files, _) = try await send(.capture(focus), timeout: .seconds(240)).reply else { throw Self.unexpected }
        return CaptureResult(files: files, date: Date())
    }

    /// Cancelling closes the shutter early. The photo is kept.
    private func expose(for duration: Duration) async throws -> CaptureResult {
        setHold(.bulb)
        defer { setHold(.none) }
        let start = ContinuousClock.now
        try await press(.bulb, limit: duration / .seconds(1) + 60)
        let opened = ContinuousClock.now
        try? await Task.sleep(until: opened + duration)
        try await letGo()
        let exposed = ContinuousClock.now - start, date = Date()
        // To remove noise, the camera may take a second, dark picture of the same length before it saves anything.
        let deadline = ContinuousClock.now + exposed + .seconds(60)
        var files: [CapturedFile] = []
        while files.isEmpty {
            guard ContinuousClock.now < deadline else { throw CameraError.deviceFailure("No photo arrived after the exposure. Check that the camera is in BULB mode and that its card has space.") }
            files = try await askForFiles(within: .seconds(1))
        }
        files += try await askForFiles(within: .seconds(2))
        late += files.filter { $0.stem != files[0].stem }
        return CaptureResult(files: files.filter { $0.stem == files[0].stem }, date: date)
    }

    public func startBurst() async throws {
        await untilReleased()
        setHold(.burst)
        do { try await press(.burst, limit: Self.burstLimit) } catch {
            setHold(.none)
            throw error
        }
    }

    public func endBurst() async throws {
        guard hold == .burst else { return }
        defer { setHold(.none) }
        try await letGo()
    }

    /// Files that were announced before belong to earlier photos.
    private func press(_ hold: HelperHold, limit: Double) async throws {
        guard case .files(let files, _) = try await send(.press(hold, limit: limit), timeout: Self.patience).reply else { throw Self.unexpected }
        late += files
    }

    private func letGo() async throws {
        do { try await expectDone(.release, timeout: Self.patience) } catch CameraError.deviceFailure {
            // The helper goes on trying by itself, also if this fails again.
            try await expectDone(.release, timeout: Self.patience)
        }
    }

    public func newFiles(within limit: Duration) async throws -> [CapturedFile] {
        while hold == .bulb { await withCheckedContinuation { waiting.append($0) } }
        // More files may come in while the camera is being asked, and none may get lost if it does not answer.
        let files = try await askForFiles(within: late.isEmpty ? limit : .zero)
        defer { late = [] }
        return late + files
    }

    private func askForFiles(within limit: Duration) async throws -> [CapturedFile] {
        guard case .files(let files, _) = try await send(.newFiles(limit: limit / .seconds(1)), timeout: limit + .seconds(30)).reply else { throw Self.unexpected }
        return files
    }

    public func download(_ file: CapturedFile, to destination: URL) async throws {
        if let path = file.localPath { return try WaitingRoom.deliver(path, to: destination) }
        await untilReleased()
        // RAW files of the R5 C have around 50 MB, and a USB 2 cable may be in use.
        try await expectDone(.download(file, path: destination.path(percentEncoded: false)), timeout: .seconds(120))
    }

    public func setRecording(_ recording: Bool) async throws { throw CameraError.unsupported("movie recording") }

    public func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {
        await untilReleased()
        let step = switch size { case .small: 1; case .medium: 2; case .large: 3 }
        try await expectDone(.focus("\(direction == .near ? "Near" : "Far") \(step)"), timeout: .seconds(15))
    }

    public func liveViewFrame() async throws -> PixelFrame {
        await untilReleased()
        let (reply, jpeg) = try await send(.preview, timeout: .seconds(10))
        guard case .picture(let focus) = reply, let frame = PixelFrame(imageData: jpeg) else { throw CameraError.deviceFailure("Live view returned no picture.") }
        if let sensor { showsAll = !isCropped && abs(Double(frame.width) / Double(max(1, frame.height)) / (sensor.width / sensor.height) - 1) < 0.02 }
        if !showsAll { focusList = [] } else if let focus, let sensor { focusList = FocusFrame.list(focus, sensor: sensor) }
        return frame
    }

    /// Set to the crop of 1.6, the camera shows a part of the sensor in the same shape as the whole.
    private var isCropped = false

    public func focusFrames() async -> [FocusFrame] { focusList }

    public func focus(at place: CGPoint) async throws {
        guard let sensor else { throw CameraError.unsupported("focusing by a click") }
        guard showsAll else { throw CameraError.deviceFailure("The live view shows only a part of the sensor, and the camera does not say which. Set the aspect ratio to 3:2 without a crop to focus by a click.") }
        await untilReleased()
        let x = min(1, max(0, place.x)) * (sensor.width - 1), y = min(1, max(0, place.y)) * (sensor.height - 1)
        try await expectDone(.touchFocus(x: Int(x.rounded()), y: Int(y.rounded())), timeout: .seconds(20))
        // What was sharp before says nothing about the new place.
        focusList = []
    }

    // MARK: - Internals

    private static let unexpected = CameraError.deviceFailure("Unexpected reply from the USB helper.")

    /// Requests run one after another. A copy of 50 MB ahead of the release would mean unwanted photos or a longer exposure.
    private func untilReleased() async { while hold != .none { await withCheckedContinuation { waiting.append($0) } } }

    private func setHold(_ new: Hold) {
        hold = new
        guard new == .none else { return }
        let resumed = waiting
        waiting = []
        for continuation in resumed { continuation.resume() }
    }

    private func send(_ request: HelperRequest, timeout: Duration) async throws -> (reply: HelperReply, payload: Data) {
        guard let transport else { throw CameraError.notConnected }
        let start = ContinuousClock.now
        do {
            let answer = try await transport.send(request, timeout: timeout)
            note(request, answer.reply, ContinuousClock.now - start)
            if case .failure(let reason) = answer.reply { throw CameraError.deviceFailure(reason) }
            if answer.reply == .inUse { throw CameraError.inUse }
            if answer.reply == .busy { throw CameraError.busy }
            if answer.reply == .lost {
                await disconnect()
                throw CameraError.connectionLost("The USB connection to the camera was interrupted.")
            }
            return answer
        } catch CameraError.connectionLost(let reason) {
            log?.add("\(Self.name(request)): \(reason)")
            throw CameraError.connectionLost(reason)
        }
    }

    private func expectDone(_ request: HelperRequest, timeout: Duration) async throws {
        guard try await send(request, timeout: timeout).reply == .done else { throw Self.unexpected }
    }

    private func readSettings() async throws -> (settings: [HelperSetting], features: Set<HelperFeature>) {
        guard case .settings(let items, let features) = try await send(.settings, timeout: .seconds(30)).reply else { throw Self.unexpected }
        isCropped = items.contains { $0.name == "aspectratio" && $0.value.contains("1.6") }
        return (items, features)
    }

    // MARK: - Report

    /// Live pictures and unchanged settings would only fill the report.
    private func note(_ request: HelperRequest, _ reply: HelperReply, _ duration: Duration) {
        guard let log else { return }
        let result: String, isRoutine: Bool
        switch reply {
        case .done: (result, isRoutine) = ("ok", false)
        case .cameras(let cameras): (result, isRoutine) = (cameras.map(\.model).joined(separator: ", "), false)
        case .settings(let items, _): (result, isRoutine) = ("\(items.count) settings", true)
        case .setting(let item): (result, isRoutine) = (SettingCatalog.personal.contains(item.name) ? "ok" : item.value, false)
        case .files(let files, let missed):
            (result, isRoutine) = ((files.isEmpty ? "none" : files.map(\.name).joined(separator: ", ")) + (missed > 0 ? " (\(missed) without details)" : ""), files.isEmpty && missed == 0)
        case .picture: return
        case .failure(let reason): (result, isRoutine) = ("failed: \(reason)", false)
        case .busy: (result, isRoutine) = ("busy", false)
        case .inUse: (result, isRoutine) = ("in use by macOS or another app", false)
        case .lost: (result, isRoutine) = ("connection lost", false)
        }
        log.add("\(Self.name(request)) → \(result) in \(Int(duration / .milliseconds(1))) ms", kind: isRoutine ? .poll : .event)
    }

    private static func name(_ request: HelperRequest) -> String {
        switch request {
        case .detect: "detect"
        case .open: "open"
        case .settings: "settings"
        case .set(let name, let value): "set \(name) to \(SettingCatalog.personal.contains(name) ? "a new text" : value)"
        case .capture(let focus): focus == .usual ? "capture" : "capture without focusing (\(focus.rawValue))"
        case .press(let hold, _): "press for \(hold.rawValue)"
        case .release: "release"
        case .newFiles: "new files"
        case .download(let file, _): "copy \(file.name)"
        case .focus(let move): "focus \(move)"
        case .touchFocus(let x, let y): "focus at \(x), \(y)"
        case .preview: "live view"
        }
    }

    private static func summary(_ settings: [HelperSetting]) -> String {
        settings.filter { !SettingCatalog.personal.contains($0.name) }.map { item in
            "\(item.name) = \(item.value)" + (item.isReadOnly ? " (read-only)" : "") + (item.choices.isEmpty ? "" : "\n    \(item.choices.joined(separator: " | "))")
        }.joined(separator: "\n")
    }
}
