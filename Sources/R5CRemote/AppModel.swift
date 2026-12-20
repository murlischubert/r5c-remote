import AppKit
import AVFoundation
import BrowserRemote
import CameraCore
import Monitoring
import Observation
import UniformTypeIdentifiers
import USBLink

enum ConnectionChoice: String, CaseIterable, Identifiable {
    case none, usbPhoto, networkVideo, simulatedPhoto, simulatedVideo
    var id: Self { self }

    /// The switch position this connection needs. The app cannot read the switch itself.
    var mode: CameraMode? {
        switch self {
        case .none: nil
        case .usbPhoto, .simulatedPhoto: .photo
        case .networkVideo, .simulatedVideo: .video
        }
    }

    var label: String {
        switch self {
        case .none: "Not connected"
        case .usbPhoto: "USB: Photo"
        case .networkVideo: "Network: Video (WFT-R10)"
        case .simulatedPhoto: "Simulator: Photo"
        case .simulatedVideo: "Simulator: Video"
        }
    }

    /// For the top bar, where the mode bar below already names the side of the camera.
    var shortLabel: String {
        switch self {
        case .usbPhoto: "USB"
        case .networkVideo: "Network"
        default: label
        }
    }

    /// Real cameras are never connected without being asked, see `AppModel.select(connection:)`.
    var isHardware: Bool { self == .usbPhoto || self == .networkVideo }
}

enum VideoChoice: Hashable {
    case none, backend, device(CaptureDeviceSource.Device)
}

enum Tool: String, CaseIterable, Identifiable {
    case camera = "Camera", cinema = "Cinema Setup", exposure = "Exposure & Focus Aids", look = "Look", framing = "Framing", automation = "Automation", session = "Session"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .camera: "camera.aperture"
        case .cinema: "movieclapper"
        case .exposure: "circle.lefthalf.filled"
        case .look: "camera.filters"
        case .framing: "rectangle.dashed"
        case .automation: "square.stack.3d.down.right"
        case .session: "folder"
        }
    }
}

enum BottomPanel: String, CaseIterable, Codable, Identifiable {
    case scopes = "Scopes", browser = "Browser", hidden = "Hidden"
    var id: Self { self }
}

/// What the viewer shows: the live picture, the last frame before freezing, or a file.
enum Viewing: Equatable {
    case live, frozen, item(SessionItem.ID)
}

struct LUTFile: Codable, Hashable, Identifiable {
    let path: String
    var id: String { path }
    var name: String { isBuiltIn ? "Canon Log 3 to Rec.709 (built in)" : URL(filePath: path).deletingPathExtension().lastPathComponent }
    var isBuiltIn: Bool { self == .canonLog3 }

    static let canonLog3 = LUTFile(path: "built-in:canon-log-3")
}

@MainActor
@Observable
final class AppModel {
    // Connections
    private(set) var connection = ConnectionChoice.none
    private(set) var video = VideoChoice.none
    private(set) var devices: [CaptureDeviceSource.Device] = []
    private(set) var audioDevices: [CaptureDeviceSource.Device] = []
    /// Sound input that is recorded with a capture device, `nil` for silent.
    private(set) var audio: CaptureDeviceSource.Device?
    private(set) var info: CameraInfo?
    private var reported: [CameraSetting] = []
    /// Values that have been chosen but not confirmed by the camera yet.
    private var requested: [SettingKey: String] = [:]
    /// Shows chosen values right away, so quick steps add up instead of repeating the same one.
    var settings: [CameraSetting] { requested.isEmpty ? reported : reported.map { item in requested[item.key].map(item.with(value:)) ?? item } }
    private(set) var status = "Ready"
    var isConfirmingUSB = false
    var isConnectingNetwork = false
    /// Explains how to turn the switch on the camera to the other mode.
    var modeGuide: CameraMode?
    /// What the camera reports by itself in VIDEO mode.
    private(set) var cameraStatus: CameraStatus?
    /// Conversation with the camera over the network, for a connection report.
    let connectionLog = ConnectionLog()
    let network: NetworkSettings
    /// Where the window with Canon's own page connects to.
    var webAccess: RemoteAccess?
    let takes: TakeLog
    var project = ShootProject() {
        didSet {
            store(project, "project")
            if project != oldValue { configureSimulator() }
            if project.curve != oldValue.curve { followCurve() }
        }
    }
    var errorText: String?
    /// Section of the help that explains `errorText`.
    private(set) var errorTopic: HelpTopic?
    var helpTopic: HelpTopic?

    // Capture
    let session: SessionStore
    private(set) var isCapturing = false
    private(set) var isSequenceRunning = false
    /// The sequence has been cancelled and is cleaning up, for example driving focus back.
    private(set) var isCancelling = false
    private(set) var isSwitchingRecording = false
    private(set) var progress: SequenceProgress?
    private(set) var recordingStart: Date?
    private(set) var macRecordingStart: Date?
    var stackPlan = FocusStackPlan()
    var stackSettleSeconds = 0.5
    var intervalFrames = 100
    var intervalSeconds = 5.0
    var bracketPlan = BracketPlan()

    // Picture
    /// Size of the picture in the viewer, `nil` without one.
    private(set) var imageSize: CGSize?
    private(set) var framesPerSecond: Double?
    private(set) var scopes: ScopeImages?
    /// `nil` without sound.
    private(set) var audioLevels: AudioLevels?
    /// The source delivers pictures, even if the viewer currently shows a still.
    private(set) var isLive = false { didSet { updateActivity() } }
    /// The source is connected, but no new frame has arrived for a while.
    private(set) var isStalled = false
    private(set) var viewing = Viewing.live
    private(set) var referenceName: String?
    private(set) var luts: [LUTFile] = [] { didSet { store(luts, "luts") } }
    private(set) var activeLUT: LUTFile?
    var options = AnalysisOptions() { didSet { store(options, "analysis"); configurePump() } }
    var waveformMode = WaveformMode.parade { didSet { store(waveformMode, "waveform"); configurePump() } }
    var viewer = ViewerSettings() {
        didSet {
            store(viewer, "viewer")
            if viewer.zoom != oldValue.zoom { loadFullPhotoIfNeeded() }
        }
    }
    var pan = CGSize.zero
    var isComparing = false
    var wipe = 0.5
    /// Set while the clean output window is open.
    var showsCleanOutput = false { didSet { pump.setWantsClean(showsCleanOutput) } }

    // Layout
    var tool = Tool.camera
    var bottomPanel = BottomPanel.scopes { didSet { store(bottomPanel, "bottomPanel") } }
    var bottomHeight = 200.0 { didSet { store(bottomHeight, "bottomHeight") } }
    var isImportingLUT = false

    @ObservationIgnored let renderer: MonitorRenderer
    @ObservationIgnored private let processor: MonitorProcessor
    @ObservationIgnored private let pump: FramePump
    @ObservationIgnored private let defaults: UserDefaults
    /// Replaces the real cameras in tests.
    @ObservationIgnored private let makeBackend: (@MainActor (ConnectionChoice) -> (any CameraBackend)?)?
    @ObservationIgnored private var access: RemoteAccess?
    @ObservationIgnored private var watching: Task<Void, Never>?
    /// Number of the latest choice. Results of earlier attempts no longer count.
    @ObservationIgnored private var connectionToken = 0
    /// A camera that is still being connected.
    @ObservationIgnored private var connecting: (any CameraBackend)?
    @ObservationIgnored private var camera: (any CameraBackend)?
    @ObservationIgnored private var source: (any VideoSource)?
    @ObservationIgnored private var sequence: Task<Void, Never>?
    @ObservationIgnored private var sequenceControl = SequenceControl()
    @ObservationIgnored private var sequenceToken = 0
    @ObservationIgnored private var lastSettingsRead = ContinuousClock.now
    /// An earlier camera that is still completing its last command.
    @ObservationIgnored private var releasing: Task<Void, Never>?
    @ObservationIgnored private var savingMovie: Task<Void, Never>?
    @ObservationIgnored private var background: Task<Void, Never>?
    @ObservationIgnored private var lutCache: [LUTFile: (modified: Date?, lut: CubeLUT)] = [:]
    @ObservationIgnored private var lutToken = 0
    @ObservationIgnored private var lastLUT: LUTFile?
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var copying: Task<Void, Never>?
    @ObservationIgnored private var videoToken = 0
    @ObservationIgnored private var still: VideoFrame?
    @ObservationIgnored private var stillToken = 0
    @ObservationIgnored private var isRenderingStill = false
    @ObservationIgnored private var stillIsOutdated = false
    @ObservationIgnored private var macRecorder: MovieRecorder?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    private static let connectionKey = "connection"
    private nonisolated static let pollInterval = Duration.seconds(5)
    private static let watchInterval = Duration.milliseconds(200)
    private static let stallLimit = Duration.seconds(2)
    /// Recording on the Mac stops before the disk is completely full.
    private static let reservedBytes: Int64 = 2_000_000_000

    init(defaults: UserDefaults = .standard, makeBackend: (@MainActor (ConnectionChoice) -> (any CameraBackend)?)? = nil) throws {
        self.defaults = defaults
        self.makeBackend = makeBackend
        session = SessionStore(defaults: defaults)
        network = NetworkSettings(defaults: defaults)
        takes = TakeLog(defaults: defaults)
        processor = try MonitorProcessor()
        renderer = try MonitorRenderer(processor: processor)
        pump = FramePump(processor: processor)
        options = load("analysis") ?? options
        waveformMode = load("waveform") ?? waveformMode
        viewer = load("viewer") ?? viewer
        bottomPanel = load("bottomPanel") ?? bottomPanel
        bottomHeight = load("bottomHeight") ?? bottomHeight
        luts = load("luts") ?? luts
        project = load("project") ?? project
        configurePump()
    }

    private func backend(for choice: ConnectionChoice) -> (any CameraBackend)? {
        if let makeBackend { return makeBackend(choice) }
        switch choice {
        case .none: return nil
        case .usbPhoto: return USBCamera(helper: Bundle.main.bundleURL.appending(path: "Contents/MacOS/r5c-usb-helper"))
        case .networkVideo: return access.map { BrowserRemoteCamera(access: $0, log: connectionLog) }
        case .simulatedPhoto: return SimulatedCamera(mode: .photo)
        case .simulatedVideo: return SimulatedCamera(mode: .video)
        }
    }

    /// False colour has to know the curve of the incoming picture. The simulator also shows log the way people expect to see it.
    private func followCurve() {
        let curve = mode == .photo ? .rec709 : project.curve
        if options.curve != curve { options.curve = curve }
        if curve == .rec709, activeLUT == .canonLog3 { apply(lut: nil) }
        if curve == .canonLog3, connection == .simulatedVideo, activeLUT == nil { apply(lut: .canonLog3) }
    }

    /// The simulator follows the project. On a real camera the same values have to be set in its menus.
    private func configureSimulator() {
        guard let simulator = camera as? SimulatedCamera else { return }
        let rate = project.framesPerSecond, curve = project.curve
        Task { await simulator.setOnBody(frameRate: rate, curve: curve) }
    }

    private func store(_ value: some Encodable, _ key: String) { defaults.set(try? JSONEncoder().encode(value), forKey: key) }

    private func load<Value: Decodable>(_ key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    func has(_ capability: CameraCapabilities) -> Bool { info?.capabilities.contains(capability) ?? false }
    var isSimulated: Bool { connection == .simulatedPhoto || connection == .simulatedVideo }
    var isIdle: Bool { !isCapturing && !isSequenceRunning }
    var isRecording: Bool { recordingStart != nil }
    var isRecordingOnMac: Bool { macRecordingStart != nil }
    /// PHOTO or VIDEO, as needed by the current connection.
    var mode: CameraMode? { info?.mode ?? connection.mode }
    var hasPicture: Bool { imageSize != nil }

    func setting(_ key: SettingKey) -> CameraSetting? { settings.first { $0.key == key } }

    /// Exposure at a glance, for example “ISO 400 · 1/125 · f/4”.
    private func exposureSummary(shutterSpeed: String? = nil) -> String {
        let balance = mode == .video ? (setting(.whiteBalance)?.value == "awb" ? "AWB" : setting(.colorTemperature)?.displayValue) : nil
        let iso = setting(.iso).map { $0.format == .gain ? $0.displayValue : "ISO \($0.value)" }
        return [iso, shutterSpeed ?? setting(.shutterSpeed)?.displayValue, setting(.aperture)?.displayValue, balance].compactMap(\.self).joined(separator: " · ")
    }

    /// Runs independently of any window, because other windows may stay open without the main one.
    func begin() {
        guard background == nil else { return }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareForSleep() }
        }
        background = Task { await run() }
    }

    /// Restores the last connection, then watches devices, signal and disk space.
    private func run() async {
        if let saved = defaults.string(forKey: Self.connectionKey).flatMap(ConnectionChoice.init), saved != .none, !saved.isHardware {
            select(connection: saved)
        }
        refreshDevices()
        await withTaskGroup(of: Void.self) { group in
            for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
                group.addTask {
                    for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) { await self.refreshDevices() }
                }
            }
            group.addTask {
                while (try? await Task.sleep(for: Self.pollInterval)) != nil { await self.poll() }
            }
            group.addTask {
                var second = 0
                while (try? await Task.sleep(for: .seconds(1))) != nil {
                    await self.checkSignal()
                    if second.isMultiple(of: 5) { await self.checkDisk() }
                    second += 1
                }
            }
        }
    }

    /// Dials on the camera and the battery change without the app, and a pulled cable shows up here too.
    private func poll() async {
        guard connection == .usbPhoto, isIdle, requested.isEmpty, let camera else { return }
        do {
            let current = try await camera.settings()
            if isCurrent(camera), requested.isEmpty { update(current) }
        } catch {
            if case CameraError.connectionLost = error, isCurrent(camera) { report(error) }
        }
    }

    private func update(_ current: [CameraSetting]) {
        if reported != current { reported = current }
        lastSettingsRead = .now
    }

    /// Follows a camera in VIDEO mode, which reports changes itself. Recording may also be started on its body.
    private func watch(_ camera: any CameraBackend) {
        watching = Task { [weak self] in
            while !Task.isCancelled, await self?.look(at: camera) == true { try? await Task.sleep(for: Self.watchInterval) }
        }
    }

    /// Returns whether it makes sense to look again.
    private func look(at camera: any CameraBackend) async -> Bool {
        guard isCurrent(camera) else { return false }
        do {
            if let status = try await camera.status(), isCurrent(camera) { update(status) }
            let current = try await camera.settings()
            if isCurrent(camera), requested.isEmpty { update(current) }
        } catch {
            guard !Task.isCancelled, isCurrent(camera) else { return false }
            if case CameraError.connectionLost = error {
                report(error)
                return false
            }
        }
        return true
    }

    private func update(_ status: CameraStatus) {
        guard status != cameraStatus else { return }
        cameraStatus = status
        switch status.recording {
        case .recording where recordingStart == nil:
            takes.begin(project, timecode: status.timecode, exposure: exposureSummary())
            recordingStart = takes.takes.first?.start ?? Date()
            self.status = "Recording in the camera"
        case .standby:
            takes.end(timecode: recordingStart == nil ? nil : status.timecode, isSeen: recordingStart != nil)
            guard recordingStart != nil else { break }
            recordingStart = nil
            self.status = "Recording stopped"
        default: break
        }
    }

    private func isCurrent(_ camera: any CameraBackend) -> Bool { self.camera === camera }

    /// A USB session that is cut off by sleep can leave the camera blocked.
    private func prepareForSleep() {
        guard connection.isHardware, let camera else { return }
        // macOS waits for this handler before it sleeps, so it has to block until the camera is closed.
        let closed = DispatchSemaphore(value: 0)
        Task.detached {
            await camera.disconnect()
            closed.signal()
        }
        _ = closed.wait(timeout: .now() + 10)
        select(connection: .none)
        errorText = "The camera was disconnected because the Mac went to sleep. Connect it again to continue."
        errorTopic = nil
    }

    private func refreshDevices() {
        devices = CaptureDeviceSource.availableDevices()
        audioDevices = CaptureDeviceSource.availableAudioDevices()
        if let active = audio, !audioDevices.contains(active) { select(audio: nil) }
        if case .device(let active) = video, !devices.contains(active) {
            select(video: .none)
            errorText = "“\(active.name)” was disconnected."
            errorTopic = .picture
        }
    }

    private func checkSignal() {
        let stalled = isLive && (pump.timeSinceNewestFrame ?? .zero) > Self.stallLimit
        if isStalled != stalled { isStalled = stalled }
    }

    private func checkDisk() async {
        guard isRecordingOnMac, let free = await session.freeBytes(), free < Self.reservedBytes else { return }
        await stopMacRecording(because: CameraError.deviceFailure("The disk is almost full, so the recording was stopped. The movie is saved."))
    }

    /// Keeps the Mac awake while something is running, and the display while a live picture is shown.
    private func updateActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        // Sleep would end the connection to a real camera, and recordings would no longer be noted.
        guard isLive || isSequenceRunning || isRecordingOnMac || (info != nil && connection.isHardware) else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, isLive ? .idleDisplaySleepDisabled : .idleSystemSleepDisabled], reason: "Monitoring, capturing or controlling a camera")
    }

    /// Ends everything in an orderly way before the app quits.
    func shutdown(finishingCopies: Bool = false) async {
        await stopSequence()
        await stopMacRecording()
        await savingMovie?.value
        await source?.stop()
        if finishingCopies { await copying?.value }
        await camera?.disconnect()
        await releasing?.value
    }

    /// Photos that have not arrived on this Mac yet.
    var waitingCopies: Int { session.items.count { $0.state == .copying } }

    // MARK: - Connections

    /// A USB camera is only connected after the user has confirmed the switch position, and it is never
    /// restored at launch: remote control commands can freeze the R5 C while it is in VIDEO mode.
    func select(connection choice: ConnectionChoice) {
        switch choice {
        case .usbPhoto: isConfirmingUSB = true
        case .networkVideo: isConnectingNetwork = true
        default: start(choice)
        }
    }

    /// Browser Remote in VIDEO mode. The address and login are shown in the camera's network settings.
    func connectNetwork(_ access: RemoteAccess) {
        self.access = access
        start(.networkVideo)
    }

    func connectConfirmedUSB() { start(.usbPhoto) }

    private func start(_ choice: ConnectionChoice) {
        connection = choice
        connectionToken += 1
        let token = connectionToken
        // An attempt that is still waiting for an answer would hold up the next one.
        if let connecting { Task { await connecting.disconnect() } }
        defaults.set(choice.isHardware ? ConnectionChoice.none.rawValue : choice.rawValue, forKey: Self.connectionKey)
        enqueue { await self.apply(connection: choice, token: token) }
    }

    func select(video choice: VideoChoice) {
        video = choice
        enqueue { await self.apply(video: choice) }
    }

    func select(audio choice: CaptureDeviceSource.Device?) {
        guard audio != choice else { return }
        audio = choice
        if case .device = video { select(video: video) }
    }

    /// Connection changes run strictly one after another, even when switching quickly.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = transition
        transition = Task {
            await previous?.value
            await operation()
        }
    }

    private func apply(connection choice: ConnectionChoice, token: Int) async {
        await stopSequence()
        if video == .backend {
            video = .none
            await apply(video: .none)
        }
        // Commands still waiting for the old camera may fail now, which must not affect the new one.
        if let previous = camera {
            let earlier = releasing
            releasing = Task {
                await earlier?.value
                await previous.disconnect()
            }
        }
        watching?.cancel()
        cameraStatus = nil
        camera = nil
        info = nil
        reported = []
        requested = [:]
        progress = nil
        recordingStart = nil
        isCapturing = false
        isSwitchingRecording = false
        status = "Not connected"
        updateActivity()
        guard token == connectionToken, let backend = backend(for: choice) else { return }
        status = choice == .networkVideo ? "Connecting, which can take half a minute. Allow access to the local network if macOS asks." : "Connecting…"
        // The same camera can only be opened again once its last session has ended.
        if choice.isHardware { await releasing?.value }
        connecting = backend
        defer { connecting = nil }
        do {
            let connected = try await backend.connect(), current = try await backend.settings()
            guard token == connectionToken else { return await backend.disconnect() }
            update(current)
            camera = backend
            info = connected
            status = "Connected: \(connected.model)"
            updateActivity()
            followCurve()
            if connected.mode == .video {
                configureSimulator()
                watch(backend)
            }
            // USB live view is unconfirmed for the R5 C, so there it only starts on request.
            if connected.capabilities.contains(.liveView) && video == .none && !choice.isHardware {
                video = .backend
                await apply(video: .backend)
            }
        } catch {
            await backend.disconnect()
            // Only reset if nothing else has been selected in the meantime.
            guard token == connectionToken else { return }
            connection = .none
            status = "Not connected"
            report(error, during: choice)
        }
    }

    private func apply(video choice: VideoChoice) async {
        videoToken += 1
        let token = videoToken
        await stopMacRecording()
        await source?.stop()
        source = nil
        isLive = false
        isStalled = false
        framesPerSecond = nil
        audioLevels = nil
        pump.reset()
        showLive()
        renderer.show(clean: nil)
        let next: (any VideoSource)? = switch choice {
        case .none: nil
        case .backend: camera.map { BackendLiveViewSource(camera: $0, hasTestTone: connection == .simulatedVideo) }
        case .device(let device): CaptureDeviceSource(device: device, audio: audio)
        }
        guard let next else { return }
        // Weak, so a model that is no longer used also ends its source.
        let fail: @Sendable (any Error) -> Void = { [weak self] error in
            Task { @MainActor in self?.videoFailed(error, choice: choice, token: token) }
        }
        do {
            try await next.start(onFrame: { [pump, weak self] frame in
                do { try pump.handle(frame) { [weak self] in self?.show($0, token: token) } } catch { fail(error) }
            }, onAudio: { [pump, weak self] chunk in
                pump.handle(chunk) { [weak self] levels in if let self, token == self.videoToken { self.audioLevels = levels } }
            }, onFailure: fail)
            source = next
        } catch {
            await next.stop()
            videoFailed(error, choice: choice, token: token)
        }
    }

    private func videoFailed(_ error: any Error, choice: VideoChoice, token: Int) {
        guard token == videoToken, video == choice else { return }
        report(error)
        select(video: .none)
    }

    private func show(_ delivery: FrameDelivery, token: Int) {
        guard token == videoToken else { return }
        if !isLive { isLive = true }
        if isStalled { isStalled = false }
        if let clean = delivery.clean { renderer.show(clean: clean) }
        if let rate = delivery.framesPerSecond { framesPerSecond = rate }
        if viewing == .live { show(delivery) }
    }

    private func show(_ delivery: FrameDelivery) {
        guard let texture = delivery.texture else { return }
        let size = CGSize(width: texture.width, height: texture.height)
        if imageSize != size { imageSize = size }
        renderer.show(monitor: texture)
        if let images = delivery.scopes { scopes = images }
    }

    // MARK: - Stills

    func toggleFreeze() {
        if viewing != .live { return showLive() }
        guard isLive, let frame = pump.newestFrame else { return }
        present(still: frame, as: .frozen)
    }

    /// Shows a photo or grabbed still in the viewer, with all aids and scopes. Movies open in their default app.
    func show(_ item: SessionItem) {
        guard let url = item.url else { return }
        guard item.kind != .movie else {
            NSWorkspace.shared.open(url)
            return
        }
        stillToken += 1
        let token = stillToken
        Task {
            let frame = await Self.load(url, maxPixelSize: viewer.zoom == .fit ? Self.previewSize : Self.fullSize)
            guard token == stillToken else { return }
            if let frame { present(still: frame, as: .item(item.id)) } else { cannotDisplay(item) }
        }
    }

    /// Moves to the next newer (`-1`) or older (`1`) picture that is on this Mac.
    func showNeighbor(_ offset: Int) {
        let pictures = session.items.filter { $0.url != nil && $0.kind != .movie }
        guard !pictures.isEmpty else { return }
        if case .item(let id) = viewing, let index = pictures.firstIndex(where: { $0.id == id }) {
            if pictures.indices.contains(index + offset) { show(pictures[index + offset]) }
        } else {
            show(pictures[0])
        }
    }

    func showLive() {
        stillToken += 1
        still = nil
        viewing = .live
        pump.setPaused(false)
        pump.releaseStill()
        guard !isLive else { return }
        imageSize = nil
        scopes = nil
        pan = .zero
        renderer.show(monitor: nil)
    }

    /// Saves the current picture with the LUT but without aids, and makes it the reference for comparisons.
    func grabStill() {
        guard let frame = still ?? pump.newestFrame else { return }
        let processor = processor, look = AnalysisOptions(lutStrength: options.lutStrength, expandsRange: options.expandsRange)
        Task {
            do {
                let picture = try await Task.detached(priority: .userInitiated) {
                    PixelFrame(try processor.process(frame, options: look, isStill: true).texture)
                }.value
                let url = try session.destination(for: "Still_\(Self.timestamp).png")
                try await Task.detached(priority: .userInitiated) { try picture.write(to: url, as: .png) }.value
                session.add(.still, name: url.lastPathComponent, detail: exposureSummary(), state: .onMac(url))
                renderer.setReference(try picture.makeTexture(device: renderer.device))
                referenceName = url.lastPathComponent
                status = "Saved \(url.lastPathComponent)"
            } catch {
                report(error)
            }
        }
    }

    private func cannotDisplay(_ item: SessionItem) {
        errorText = "macOS cannot display “\(item.name)”."
        errorTopic = nil
    }

    func useAsReference(_ item: SessionItem) {
        guard let url = item.url else { return }
        Task {
            guard let picture = await Task.detached(priority: .userInitiated, operation: { PixelFrame.load(url, maxPixelSize: 4096) }).value else {
                cannotDisplay(item)
                return
            }
            do {
                renderer.setReference(try picture.makeTexture(device: renderer.device))
                referenceName = item.name
                isComparing = true
            } catch {
                report(error)
            }
        }
    }

    /// Enough for a fitted picture on any screen. Full resolution takes several hundred megabytes, so it is only loaded for 1:1.
    private static let previewSize = 4096
    private static let fullSize = 16384

    private func loadFullPhotoIfNeeded() {
        guard viewer.zoom != .fit, case .item(let id) = viewing, let still, max(still.width, still.height) == Self.previewSize,
              let item = session.items.first(where: { $0.id == id }) else { return }
        show(item)
    }

    private static func load(_ url: URL, maxPixelSize: Int) async -> VideoFrame? {
        await Task.detached(priority: .userInitiated) { PixelFrame.load(url, maxPixelSize: maxPixelSize).flatMap { try? VideoFrame($0) } }.value
    }

    private func present(still frame: VideoFrame, as kind: Viewing) {
        stillToken += 1
        still = frame
        viewing = kind
        pump.setPaused(true)
        renderStill()
    }

    /// Renders in the background. Changes made meanwhile lead to exactly one more pass.
    private func renderStill() {
        guard let frame = still else { return }
        guard !isRenderingStill else {
            stillIsOutdated = true
            return
        }
        isRenderingStill = true
        stillIsOutdated = false
        let token = stillToken, pump = pump
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try pump.render(still: frame) } }.value
            isRenderingStill = false
            if token == stillToken {
                switch result {
                case .success(let delivery): show(delivery)
                case .failure(let error): report(error)
                }
            }
            if stillIsOutdated || (token != stillToken && still != nil) { renderStill() }
        }
    }

    private func configurePump() {
        pump.configure(options: options, waveformMode: waveformMode)
        renderStill()
    }

    // MARK: - Recording on the Mac

    func toggleMacRecording() {
        if isRecordingOnMac {
            Task { await stopMacRecording() }
            return
        }
        guard isLive else { return }
        do {
            let recorder = try MovieRecorder(url: session.destination(for: "R5C_\(Self.timestamp).mov"), codec: session.codec, hasAudio: audioLevels != nil)
            macRecorder = recorder
            macRecordingStart = Date()
            updateActivity()
            status = "Recording on this Mac"
            pump.setRecorder(recorder) { [weak self] error in Task { @MainActor in await self?.stopMacRecording(because: error) } }
        } catch {
            report(error)
        }
    }

    private func stopMacRecording(because reason: (any Error)? = nil) async {
        guard let recorder = macRecorder else { return }
        macRecorder = nil
        pump.setRecorder(nil)
        macRecordingStart = nil
        updateActivity()
        let saving = Task { await save(recorder, reason: reason) }
        savingMovie = saving
        await saving.value
    }

    private func save(_ recorder: MovieRecorder, reason: (any Error)?) async {
        do {
            let summary = try await recorder.finish()
            let length = Duration.seconds(summary.duration).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
            let drops = summary.dropped > 0 ? " · \(summary.dropped) frames dropped" : ""
            session.add(.movie, name: recorder.url.lastPathComponent, detail: length + drops, state: .onMac(recorder.url))
            status = "Saved \(recorder.url.lastPathComponent)"
        } catch {
            report(reason ?? error)
            return
        }
        if let reason { report(reason) }
    }

    private static var timestamp: String {
        Date().formatted(Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                                  timeZone: .current, calendar: .current))
    }

    // MARK: - Camera commands

    /// Sends only the newest of several quick changes to the same setting.
    func set(_ setting: CameraSetting, to value: String) {
        guard let camera else { return }
        let key = setting.key, isSending = requested[key] != nil
        requested[key] = value
        guard !isSending else { return }
        Task {
            do {
                while isCurrent(camera), let value = requested[key] {
                    let updated = try await camera.set(key, to: value)
                    guard isCurrent(camera), requested[key] == value else { continue }
                    // One setting can change others, for example the mode changes which apertures are available.
                    let current = try await camera.settings()
                    guard isCurrent(camera), requested[key] == value else { continue }
                    update(current)
                    requested[key] = nil
                    status = "\(updated.label): \(updated.displayValue)"
                }
            } catch {
                guard isCurrent(camera) else { return }
                requested[key] = nil
                report(error)
            }
        }
    }

    func refreshSettings() {
        perform { camera in
            try await camera.reload()
            let current = try await camera.settings()
            if self.isCurrent(camera) { self.update(current) }
        }
    }

    func capture() {
        guard isIdle, camera != nil else { return }
        isCapturing = true
        perform { camera in
            defer { if self.isCurrent(camera) { self.isCapturing = false } }
            let result = try await camera.capture()
            guard self.isCurrent(camera) else { return }
            // The dials may have been turned since the last update, and the list should show the real exposure.
            if let current = try? await camera.settings(), self.isCurrent(camera) { self.update(current) }
            self.status = "Captured \(result.fileName)"
            self.record(result)
        }
    }

    func toggleRecording() {
        guard !isSwitchingRecording, camera != nil else { return }
        isSwitchingRecording = true
        let target = !isRecording
        perform { camera in
            defer { if self.isCurrent(camera) { self.isSwitchingRecording = false } }
            try await camera.setRecording(target)
            // The take starts when the camera reports it, see `update(_ status:)`.
            let status = try await camera.status() ?? CameraStatus(recording: target ? .recording : .standby, recordingText: target ? "REC" : "STBY")
            if self.isCurrent(camera) { self.update(status) }
        }
    }

    // MARK: - Studio standards

    /// Compares the camera with the project, for example the shutter angle that belongs to the frame rate.
    var studioChecks: [StudioCheck] { StudioCheck.all(for: project, settings: settings) }

    func apply(_ check: StudioCheck) {
        for change in check.changes { if let setting = setting(change.key) { set(setting, to: change.value) } }
    }

    /// One after another, because a new mode brings a new list of values.
    func applyStudioStandards() {
        perform { camera in
            var tried: Set<StudioCheck.Kind> = []
            while true {
                let current = try await camera.settings()
                guard self.isCurrent(camera) else { return }
                self.update(current)
                guard let check = self.studioChecks.first(where: { !$0.changes.isEmpty && !tried.contains($0.kind) }) else { break }
                tried.insert(check.kind)
                for change in check.changes { _ = try await camera.set(change.key, to: change.value) }
            }
            let current = try await camera.settings()
            if self.isCurrent(camera) {
                self.update(current)
                self.status = self.studioChecks.allSatisfy { $0.state != .differs } ? "Studio standards set" : "Some values could not be set"
            }
        }
    }

    func askForTakes() { save("Camera Report \(Self.timestamp).csv") { self.exportTakes(to: $0) } }
    func askForReport() { save("R5C Connection Report \(Self.timestamp).txt") { self.exportConnectionReport(to: $0) } }

    private func save(_ name: String, _ write: (URL) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if panel.runModal() == .OK, let url = panel.url { write(url) }
    }

    func exportTakes(to url: URL) {
        do {
            try Data(([0xEF, 0xBB, 0xBF] as [UInt8]) + Array(takes.report().utf8)).write(to: url)
            status = "Saved \(url.lastPathComponent)"
        } catch { report(error) }
    }

    func exportConnectionReport(to url: URL) {
        do {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
            let heading = "R5C Remote \(version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(Date().formatted(.iso8601.year().month().day()))"
            try Data(connectionLog.report(heading: heading).utf8).write(to: url)
            status = "Saved \(url.lastPathComponent)"
        } catch { report(error) }
    }

    /// For cameras that only know “one step up” and “one step down”.
    func step(_ setting: CameraSetting, up: Bool) {
        perform { camera in
            let updated = try await camera.step(setting.key, up: up), current = try await camera.settings()
            guard self.isCurrent(camera) else { return }
            self.update(current)
            self.status = "\(updated.label): \(updated.displayValue)"
        }
    }

    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) {
        perform { try await $0.driveFocus(direction, size) }
    }

    private func perform(_ action: @escaping @MainActor (any CameraBackend) async throws -> Void) {
        guard let camera else { return }
        Task {
            do { try await action(camera) } catch { if isCurrent(camera) { report(error) } }
        }
    }

    // MARK: - Copying photos

    private func record(_ result: CaptureResult, shutterSpeed: String? = nil) {
        let copies = session.copiesPhotos && has(.fileTransfer)
        for file in result.files {
            let id = session.add(.photo, name: file.name, date: result.date, detail: exposureSummary(shutterSpeed: shutterSpeed), file: file, state: copies ? .copying : .onCard)
            if copies { copy(file, id: id) }
        }
    }

    /// Tries again for a photo that is only on the card.
    func copyToMac(_ item: SessionItem) {
        guard let file = item.file, item.url == nil, item.state != .copying, has(.fileTransfer) else { return }
        session.update(item.id, .copying)
        copy(file, id: item.id)
    }

    /// One after another in the background. A file only gets its final name once it is complete.
    private func copy(_ file: CapturedFile, id: SessionItem.ID) {
        guard let camera else { return }
        let previous = copying
        copying = Task {
            await previous?.value
            do {
                let url = try session.destination(for: file.name)
                defer { session.release(url) }
                let partial = url.appendingPathExtension("part")
                try? FileManager.default.removeItem(at: partial)
                do {
                    try await camera.download(file, to: partial)
                    try FileManager.default.moveItem(at: partial, to: url)
                } catch {
                    try? FileManager.default.removeItem(at: partial)
                    throw error
                }
                session.update(id, .onMac(url))
                if session.showsNewPhotos, let item = session.items.first(where: { $0.id == id }) { show(item) }
            } catch {
                session.update(id, .failed(error.localizedDescription))
                if case CameraError.connectionLost = error, isCurrent(camera) { report(error) }
            }
        }
    }

    // MARK: - Automation

    func startFocusStack() {
        var plan = stackPlan
        plan.settle = .seconds(stackSettleSeconds)
        let control = SequenceControl()
        sequenceControl = control
        startSequence(named: "Focus stack") { [plan] in try await SequenceRunner.run(plan, on: $0, control: control, progress: $1) }
    }

    func startInterval() {
        let plan = IntervalPlan(frameCount: intervalFrames, interval: .seconds(intervalSeconds))
        startSequence(named: "Interval") { try await SequenceRunner.run(plan, on: $0, progress: $1) }
    }

    func startBracket() {
        let plan = bracketPlan
        startSequence(named: "Exposure bracket") { try await SequenceRunner.run(plan, on: $0, progress: $1) }
    }

    /// A second call also skips returning to the start.
    func cancelSequence() {
        guard isSequenceRunning else { return }
        if isCancelling { sequenceControl.skipReturn() }
        isCancelling = true
        sequence?.cancel()
    }

    /// Gives the sequence time to clean up, but never lets a camera that hangs hold up the app.
    private func stopSequence() async {
        guard let sequence, isSequenceRunning else { return }
        cancelSequence()
        if await sequence.finishes(within: .seconds(8)) { return }
        sequenceControl.skipReturn()
        if await sequence.finishes(within: .seconds(2)) { return }
        // The task ends by itself when its camera is released. Until then its results are ignored.
        sequenceToken += 1
        isSequenceRunning = false
        isCancelling = false
        updateActivity()
    }

    private func startSequence(
        named name: String,
        _ body: @escaping @Sendable (any CameraBackend, @escaping SequenceRunner.ProgressHandler) async throws -> [CaptureResult]
    ) {
        guard let camera, isIdle else { return }
        isSequenceRunning = true
        isCancelling = false
        updateActivity()
        progress = nil
        status = "\(name) running"
        sequenceToken += 1
        let token = sequenceToken
        sequence = Task {
            do {
                let shots = try await body(camera) { progress in await self.sequenceAdvanced(progress, token: token, camera: camera) }
                guard token == sequenceToken else { return }
                let missed = (progress?.total ?? shots.count) - shots.count
                status = "\(name) finished: \(shots.count) frames" + (missed > 0 ? ", \(missed) failed" : "")
            } catch is CancellationError {
                guard token == sequenceToken else { return }
                status = "\(name) cancelled after \(progress?.completed ?? 0) frames"
            } catch {
                guard token == sequenceToken else { return }
                status = "\(name) failed"
                if isCurrent(camera) { report(error) }
            }
            isSequenceRunning = false
            isCancelling = false
            updateActivity()
        }
    }

    private func sequenceAdvanced(_ progress: SequenceProgress, token: Int, camera: any CameraBackend) async {
        guard token == sequenceToken else { return }
        // Battery and dials also change during long sequences.
        if ContinuousClock.now - lastSettingsRead > Self.pollInterval, requested.isEmpty, let current = try? await camera.settings() {
            guard token == sequenceToken else { return }
            update(current)
        }
        self.progress = progress
        record(progress.last, shutterSpeed: progress.shutterSpeed)
    }

    // MARK: - LUTs

    /// Adds LUT files to the list and applies the last one. Files that cannot be read are reported and left out.
    func importLUTs(_ urls: [URL]) {
        Task {
            for url in urls {
                let file = LUTFile(path: url.path(percentEncoded: false))
                if await load(lut: file), !luts.contains(file) { luts.append(file) }
            }
        }
    }

    /// `nil` switches the LUT off.
    func apply(lut file: LUTFile?) { Task { await load(lut: file) } }

    /// Large files take a moment to read, so that happens in the background. The last choice wins.
    @discardableResult
    private func load(lut file: LUTFile?) async -> Bool {
        lutToken += 1
        let token = lutToken
        do {
            let lut = try await file.asyncMap(cube(for:))
            guard token == lutToken else { return true }
            try processor.setLUT(lut)
            activeLUT = file
            if let file { lastLUT = file }
            renderStill()
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func cube(for file: LUTFile) async throws -> CubeLUT {
        if file.isBuiltIn { return await Task.detached(priority: .userInitiated) { .canonLog3ToRec709 }.value }
        let url = URL(filePath: file.path), modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let entry = lutCache[file], entry.modified == modified { return entry.lut }
        let lut = try await Task.detached(priority: .userInitiated) { try CubeLUT(parsing: Data(contentsOf: url)) }.value
        if lutCache.count >= 4 { lutCache.removeAll() }
        lutCache[file] = (modified, lut)
        return lut
    }

    func toggleLUT() {
        if activeLUT != nil { apply(lut: nil) } else if let file = lastLUT ?? luts.first { apply(lut: file) } else if project.curve == .canonLog3 { apply(lut: .canonLog3) } else { isImportingLUT = true }
    }

    func remove(lut file: LUTFile) {
        if activeLUT == file { apply(lut: nil) }
        if lastLUT == file { lastLUT = nil }
        lutCache[file] = nil
        luts.removeAll { $0 == file }
    }

    /// `choice` is the connection the error belongs to, if it is not the current one any more.
    func report(_ error: any Error, during choice: ConnectionChoice? = nil) {
        errorText = error.localizedDescription
        errorTopic = HelpTopic(error)
        if errorTopic == .stopped || errorTopic == nil, (choice ?? connection) == .networkVideo { errorTopic = .network }
        if case CameraError.inUse = error, let names = Self.appsUsingCameras, !names.isEmpty { errorText = "\(names) may be using the camera. Quit it, then connect again." }
        if case CameraError.connectionLost = error, connection != .none { select(connection: .none) }
    }
}

extension AppModel {
    /// Running apps that are known to take over cameras.
    fileprivate static var appsUsingCameras: String? {
        let known = ["Photos", "Image Capture", "Preview", "EOS Utility", "EOS Webcam Utility", "Capture One", "Adobe Lightroom", "Cascable"]
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.deletingPathExtension().lastPathComponent }
        let names = known.filter { name in running.contains { $0.hasPrefix(name) } }
        return names.formatted(.list(type: .or).locale(Locale(identifier: "en_US")))
    }
}

/// Anchors in docs/help/index.html.
enum HelpTopic: String, CaseIterable {
    case notFound = "not-found", inUse = "in-use", stopped, access, usb, picture, network, modes, cinema

    init?(_ error: any Error) {
        switch error {
        case CameraError.notFound: self = .notFound
        case CameraError.inUse: self = .inUse
        case CameraError.connectionLost: self = .stopped
        case CameraError.sessionTaken, CameraError.loginFailed, CameraError.unreachable: self = .network
        case MonitorError.accessDenied, MonitorError.audioAccessDenied: self = .access
        case MonitorError.deviceUnavailable: self = .picture
        default: return nil
        }
    }
}

extension Task where Success == Void, Failure == Never {
    /// Waits for the task, but not longer than `limit`.
    fileprivate func finishes(within limit: Duration) async -> Bool {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        Task<Void, Never> {
            await value
            continuation.yield(true)
        }
        let timer = Task<Void, Never> {
            try? await Task<Never, Never>.sleep(for: limit)
            continuation.yield(false)
        }
        defer { timer.cancel() }
        return await stream.first { _ in true } ?? false
    }
}

extension Optional where Wrapped: Sendable {
    fileprivate func asyncMap<Value>(_ transform: (Wrapped) async throws -> Value) async rethrows -> Value? {
        guard let self else { return nil }
        return try await transform(self)
    }
}
