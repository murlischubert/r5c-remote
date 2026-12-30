import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Simulated R5 C. In VIDEO mode it offers what Canon's manual lists for Browser Remote. In PHOTO mode the values are examples.
public actor SimulatedCamera: CameraBackend {
    public nonisolated let displayName: String
    public private(set) var focusPosition = 0
    public private(set) var isRecording = false

    private let mode: CameraMode
    private let captureDuration: Duration
    private var table: [CameraSetting]
    private var isConnected = false
    private var shotCount = 0
    /// Look of each photo at the moment it was taken, so a later copy matches it.
    private struct Shot { let look: StudioScene.Look; let seconds: Double; let number: Int }
    private var shots: [String: Shot] = [:]
    private static let rememberedShots = 1000
    /// Focus position zero is on the large sphere.
    private static let startDistance: Float = 13.5
    private static let liveScene = StudioScene(width: 960, height: 540)
    private static let photoScene = StudioScene(width: 1440, height: 960)
    private var frameCount = 0
    private var film: SimulatedFilm?
    /// Set on the body of a real camera, not over the network.
    private var curve = SignalCurve.canonLog3
    private var space = SignalSpace.cinemaGamut
    private var frameRate = 25.0
    private var bodyMode = RecordingMode.normal
    /// Frames that frame recording takes before it stops by itself.
    private var framesAtPress = 1
    /// Timecode in “Rec Run”: it only runs while recording.
    private var recordedSeconds = 0.0
    private var recordingSince: ContinuousClock.Instant?
    /// While the release is held down: when it was pressed, and how many photos have been handed over.
    private var burst: (start: ContinuousClock.Instant, taken: Int)?
    private var unseen: [CapturedFile] = []
    /// A focus series that the camera takes by itself: when it began, how many photos it has and how many are taken.
    private var stack: (start: ContinuousClock.Instant, count: Int, taken: Int)?
    /// Where somebody has clicked last.
    private var touched: CGPoint?
    private static let stackRate = 10.0
    /// Light in front of the camera in stops, compared with the normal set, and how it changes with every photo, like at sunset.
    private var light = (stops: 0.0, perPhoto: 0.0)

    /// Whether the live view shows the exposure of the photo. Real cameras do this only with exposure simulation switched on.
    private let simulatesExposure: Bool

    public init(mode: CameraMode, captureDuration: Duration = .milliseconds(150), simulatesExposure: Bool = true) {
        self.mode = mode
        self.captureDuration = captureDuration
        self.simulatesExposure = simulatesExposure
        displayName = mode == .photo ? "Simulated R5 C (Photo)" : "Simulated R5 C (Video with WFT-R10)"
        table = mode == .photo ? Self.photoSettings : CinemaValues.settings(curve: .canonLog3, frameRate: 25)
    }

    /// Puts film on a light table in front of the camera, or takes it away again.
    public func setFilm(_ film: SimulatedFilm?) { self.film = film }

    public func setLight(stops: Double, perPhoto: Double = 0) { light = (stops, perPhoto) }

    /// Plays the part of the menus on the camera body.
    public func setOnBody(frameRate: Double, curve: SignalCurve, space: SignalSpace, recordingMode: RecordingMode = .normal, frames: Int = 1) {
        (bodyMode, framesAtPress) = (recordingMode, frames)
        guard mode == .video else { return }
        self.space = space
        if frameRate != self.frameRate {
            self.frameRate = frameRate
            let fresh = CinemaValues.shutter(mode: value(.shutterMode), frameRate: frameRate), old = value(.shutterSpeed)
            replace(fresh.choices.contains(old) ? fresh.with(value: old) : fresh)
        }
        guard curve != self.curve else { return }
        self.curve = curve
        let fresh = CinemaValues.settings(curve: curve, frameRate: frameRate)
        for key in [SettingKey.baseISO, .iso] { replace(fresh.first { $0.key == key }!) }
    }

    private var capabilities: CameraCapabilities {
        mode == .photo ? [.settings, .liveView, .focusDrive, .stillCapture, .fileTransfer, .burst, .bulb, .focusFrames, .touchFocus] : [.settings, .liveView, .focusDrive, .movieRecording]
    }

    public func connect() async throws -> CameraInfo {
        isConnected = true
        return CameraInfo(model: displayName, mode: mode, capabilities: capabilities)
    }

    public func disconnect() async {
        isConnected = false
        stopClock()
        isRecording = false
        burst = nil
        stack = nil
        touched = nil
    }

    public func settings() async throws -> [CameraSetting] {
        try requireConnection()
        return table
    }

    public func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        try requireConnection()
        guard let index = table.firstIndex(where: { $0.key == key }) else { throw CameraError.unsupported(key.rawValue) }
        let old = table[index]
        guard !old.isReadOnly else { throw CameraError.readOnly(key) }
        guard old.choices.contains(value) || old.choices.isEmpty && Int(value).map((2...999).contains) == true else { throw CameraError.invalidValue(key, value) }
        table[index] = old.with(value: value)
        if key == .exposureMode {
            let speed = value == "Bulb" ? table.first { $0.key == .shutterSpeed }?.with(value: "Bulb", isReadOnly: true) : Self.photoSettings.first { $0.key == .shutterSpeed }
            speed.map(replace)
        }
        if key == .shutterMode { replace(CinemaValues.shutter(mode: value, frameRate: frameRate)) }
        if key == .whiteBalance, let preset = CinemaValues.presets[value] {
            table = table.map { $0.key == .colorTemperature ? $0.with(value: preset) : $0 }
        }
        return table[index]
    }

    public func status() async throws -> CameraStatus? {
        try requireConnection()
        guard mode == .video else { return nil }
        finishFrames()
        return CameraStatus(recording: isRecording ? .recording : .standby, recordingText: [bodyMode.mark, isRecording ? "REC" : "STBY"].compactMap(\.self).joined(separator: " "), timecode: timecode, format: "XF-AVC",
                            slots: [.init(name: "A", state: .ready, minutes: max(0, 156 - Int(seconds / 60)), isSelected: true), .init(name: "B", state: .empty, minutes: nil, isSelected: false)])
    }

    public func capture(_ exposure: Exposure) async throws -> CaptureResult {
        try require(.stillCapture, "still capture")
        var seconds: Double?
        if case .bulb(let duration) = exposure {
            guard table.isBulb else { throw CameraError.deviceFailure("Turn the camera to BULB first.") }
            try await Task.sleep(for: duration)
            seconds = duration / .seconds(1)
        }
        try await Task.sleep(for: captureDuration)
        if seconds == nil, value(.focusBracketing) == "On", let count = Int(value(.focusBracketingShots)) { stack = (.now, count, 1) }
        return CaptureResult(files: [shoot(seconds: seconds)], date: Date())
    }

    /// Takes the photos of the camera's own focus series that are due. The focus moves away from the camera with every photo, and back at the end.
    private func shootStack() {
        guard let stack else { return }
        let step = Int(value(.focusBracketingIncrement)) ?? 1, due = min(stack.count, 1 + Int((ContinuousClock.now - stack.start) / .seconds(1) * Self.stackRate))
        for _ in stack.taken..<max(stack.taken, due) {
            focusPosition += step
            unseen.append(shoot())
        }
        self.stack?.taken = max(stack.taken, due)
        if due == stack.count {
            focusPosition -= step * (stack.count - 1)
            self.stack = nil
        }
    }

    private func shoot(seconds: Double? = nil) -> CapturedFile {
        shotCount += 1
        defer { light.stops += light.perPhoto }
        let name = String(format: "SIM_%04d.JPG", shotCount)
        shots[name] = Shot(look: mode == .photo ? photoLook(seconds: seconds) : videoLook, seconds: seconds ?? (mode == .photo ? exposure.seconds : ShutterSpeed.seconds(value(.shutterSpeed)) ?? 1), number: shotCount)
        if shotCount > Self.rememberedShots { shots[String(format: "SIM_%04d.JPG", shotCount - Self.rememberedShots)] = nil }
        return CapturedFile(folder: "/SIM", name: name)
    }

    public func startBurst() async throws {
        try require(.burst, "continuous shooting")
        burst = (.now, 1)
        unseen.append(shoot())
    }

    public func endBurst() async throws {
        try requireConnection()
        shootBurst()
        burst = nil
    }

    public func newFiles(within limit: Duration) async throws -> [CapturedFile] {
        try requireConnection()
        shootBurst()
        shootStack()
        if unseen.isEmpty, limit > .zero {
            try await Task.sleep(for: limit)
            shootBurst()
            shootStack()
        }
        defer { unseen = [] }
        return unseen
    }

    /// Takes the photos that are due at the speed of the drive mode.
    private func shootBurst() {
        guard let burst else { return }
        let rate = switch value(.driveMode) { case "Super high speed continuous shooting": 12.0; case "Continuous high speed": 8.0; case "Continuous low speed": 3.0; default: 0.0 }
        let due = 1 + Int((ContinuousClock.now - burst.start) / .seconds(1) * rate)
        for _ in burst.taken..<max(burst.taken, due) { unseen.append(shoot()) }
        self.burst?.taken = max(burst.taken, due)
    }

    public func download(_ file: CapturedFile, to destination: URL) async throws {
        try require(.fileTransfer, "file transfer")
        guard let shot = shots[file.name] else { throw CameraError.deviceFailure("\(file.name) is no longer on the card.") }
        try Self.photoScene.frame(shot.look).write(to: destination, as: .jpeg, properties: [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifExposureTime: shot.seconds, kCGImagePropertyExifFNumber: shot.look.aperture, kCGImagePropertyExifISOSpeedRatings: [Int(shot.look.iso)],
            ],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Simulator", kCGImagePropertyTIFFModel: "Simulated R5 C"],
        ])
    }

    public func setRecording(_ recording: Bool) async throws {
        try require(.movieRecording, "movie recording")
        finishFrames()
        if recording, !isRecording { recordingSince = .now }
        if !recording { stopClock() }
        isRecording = recording
    }

    public func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {
        try require(.focusDrive, "focus drive")
        let amount = switch size { case .small: 1; case .medium: 4; case .large: 12 }
        focusPosition += direction == .far ? amount : -amount
    }

    public func liveViewFrame() async throws -> PixelFrame {
        try require(.liveView, "live view")
        return Self.liveScene.frame(look)
    }

    /// The large sphere plays the subject that a camera finds by itself.
    private static let subject = CGRect(x: 0.23, y: 0.3, width: 0.235, height: 0.415)

    public func focusFrames() async -> [FocusFrame] {
        guard isConnected, mode == .photo, film == nil else { return [] }
        let isServo = value(.focusMode) == "AI Servo"
        if let touched {
            let size = CGSize(width: 0.06, height: 0.09), rect = CGRect(x: touched.x - size.width / 2, y: touched.y - size.height / 2, width: size.width, height: size.height)
            return [FocusFrame(rect: rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)), state: isServo ? .tracked : .focused)]
        }
        return value(SettingKey(rawValue: "subjectdetection")) == "None" ? [FocusFrame(rect: CGRect(x: 0.47, y: 0.455, width: 0.06, height: 0.09), state: .area)] : [FocusFrame(rect: Self.subject, state: isServo ? .tracked : .area)]
    }

    public func focus(at place: CGPoint) async throws {
        try require(.touchFocus, "focusing by a click")
        try await Task.sleep(for: captureDuration)
        touched = place
        focusPosition = Int((Self.liveScene.distance(x: place.x, y: place.y) - Self.startDistance).rounded())
    }

    // MARK: - Internals

    private func requireConnection() throws {
        guard isConnected else { throw CameraError.notConnected }
    }

    private func require(_ capability: CameraCapabilities, _ name: String) throws {
        try requireConnection()
        guard capabilities.contains(capability) else { throw CameraError.unsupported(name) }
    }

    private func replace(_ setting: CameraSetting) {
        if let index = table.firstIndex(where: { $0.key == setting.key }) { table[index] = setting }
    }

    private var seconds: Double { recordedSeconds + (recordingSince.map { (ContinuousClock.now - $0) / .seconds(1) } ?? 0) }

    /// Frame recording ends by itself, and the timecode only counts the frames.
    private func finishFrames() {
        guard bodyMode == .frame, isRecording, let since = recordingSince, ContinuousClock.now - since > .milliseconds(max(300, framesAtPress * 40)) else { return }
        recordedSeconds += Double(framesAtPress) / 25
        (recordingSince, isRecording) = (nil, false)
    }

    private func stopClock() {
        recordedSeconds = seconds
        recordingSince = nil
    }

    private var timecode: String {
        let total = 3600 + Int(seconds), frame = Int(seconds.truncatingRemainder(dividingBy: 1) * min(30, frameRate.rounded()))
        return String(format: "%02d:%02d:%02d:%02d", total / 3600 % 24, total / 60 % 60, total % 60, frame)
    }

    private func value(_ key: SettingKey) -> String { table.first { $0.key == key }?.value ?? "" }

    /// Exposure relative to ISO 400, f/4, 1/125 s. “Auto” counts as ISO 400.
    private var look: StudioScene.Look { mode == .photo ? photoLook(isLive: true) : videoLook }

    /// Exposure relative to the lower base ISO, f/4 and 180° at 25 frames.
    private var videoLook: StudioScene.Look {
        frameCount += 1
        let iso = Float(value(.iso)) ?? 800, aperture = Float(value(.aperture)) ?? 4
        let seconds = Float(CinemaValues.seconds(value(.shutterSpeed), mode: value(.shutterMode), frameRate: frameRate))
        let exposure = iso / (curve == .canonLog3 ? 800 : 400) * (16 / (aperture * aperture)) * seconds * 50
        // The set is lit with daylight. Colour shifts evenly on the mired scale, 3200 K is the reference.
        let kelvin = value(.whiteBalance) == "awb" ? 5600 : Float(value(.colorTemperature)) ?? 5600
        let shift = (1_000_000 / kelvin - 1_000_000 / 5600) / (1_000_000 / 3200 - 1_000_000 / 5600)
        let balance = SIMD3<Float>(pow(1.62, shift), 1, pow(0.62, shift))
        return StudioScene.Look(gain: balance * exposure, focus: Float(focusPosition) + Self.startDistance, aperture: aperture, iso: iso, seed: frameCount &* 9973, curve: curve, space: space)
    }

    /// Shutter speed and aperture as the camera sets them. In the automatic modes it measures the set and adds the exposure compensation.
    private var exposure: (seconds: Double, aperture: Double, iso: Double) {
        let iso = Double(value(.iso)) ?? 400, aperture = Double(value(.aperture)) ?? 4, seconds = ShutterSpeed.seconds(value(.shutterSpeed)) ?? 1.0 / 125
        // The right exposure of the set: 1/125 at f/4 and ISO 400.
        let light = exp2(Double(value(.exposureCompensation)) ?? 0) / 125 * 16 * 400
        return switch ExposureMode(value(.exposureMode)) {
        case .aperturePriority: (light * aperture * aperture / 16 / iso / 16, aperture, iso)
        case .shutterPriority: (seconds, (seconds * iso * 16 * 16 / light).squareRoot(), iso)
        case .program: (1.0 / 125 * exp2(Double(value(.exposureCompensation)) ?? 0) * 400 / iso, 4, iso)
        default: (seconds, aperture, iso)
        }
    }

    /// In BULB mode, a dark filter in front of the lens makes four seconds the normal exposure.
    private func photoLook(seconds: Double? = nil, isLive: Bool = false) -> StudioScene.Look {
        frameCount += 1
        let set = exposure, iso = Float(set.iso), aperture = Float(set.aperture)
        // Shutters work in exact thirds of a stop. Only the values written on them are rounded.
        let stops = seconds.map { log2($0 / 4) } ?? (log2(set.seconds * 128) * 3).rounded() / 3
        // Without exposure simulation, the live view always has the standard brightness.
        let exposure = isLive && !simulatesExposure ? 1 : iso / 400 * (16 / (aperture * aperture)) * Float(exp2(stops + light.stops))
        // Blue, green, red. The set is lit with daylight, so other presets shift its colours.
        let balance: SIMD3<Float> = switch value(.whiteBalance) {
        case "Shade": SIMD3(0.82, 1, 1.13)
        case "Cloudy": SIMD3(0.91, 1, 1.06)
        case "Tungsten": SIMD3(1.62, 1, 0.62)
        case "Fluorescent": SIMD3(1.3, 0.97, 0.8)
        case "Flash": SIMD3(0.95, 1, 1.03)
        default: SIMD3(repeating: 1)
        }
        return StudioScene.Look(gain: balance * exposure, focus: Float(focusPosition) + Self.startDistance, aperture: aperture, iso: iso, seed: frameCount &* 9973, film: film)
    }

    private static let photoSettings = [
        CameraSetting(key: .exposureMode, label: "Mode", group: "Exposure", value: "Manual", choices: ["Fv", "P", "TV", "AV", "Manual", "Bulb"]),
        CameraSetting(key: .exposureCompensation, label: "Compensation", group: "Exposure", value: "0",
                      choices: ["-3", "-2.6", "-2.3", "-2", "-1.6", "-1.3", "-1", "-0.6", "-0.3", "0", "0.3", "0.6", "1", "1.3", "1.6", "2", "2.3", "2.6", "3"], format: .stops),
        CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: "400",
                      choices: ["Auto", "100", "200", "400", "800", "1600", "3200", "6400", "12800", "25600", "51200"]),
        CameraSetting(key: .aperture, label: "Aperture", group: "Exposure", value: "4", choices: ["2.8", "4", "5.6", "8", "11", "16", "22"]),
        CameraSetting(key: .shutterSpeed, label: "Shutter", group: "Exposure", value: "1/125",
                      choices: ["30", "25", "20", "15", "13", "10", "8", "6", "5", "4", "3.2", "2.5", "2", "1.6", "1.3", "1", "0.8", "0.6", "0.5", "0.4", "0.3", "1/4", "1/5", "1/6",
                                "1/8", "1/10", "1/13", "1/15", "1/20", "1/25", "1/30", "1/40", "1/50", "1/60", "1/80", "1/100", "1/125", "1/160", "1/200", "1/250", "1/320", "1/400",
                                "1/500", "1/640", "1/800", "1/1000", "1/1250", "1/1600", "1/2000", "1/2500", "1/3200", "1/4000", "1/5000", "1/6400", "1/8000"], format: .shutter),
        CameraSetting(key: .driveMode, label: "Drive mode", group: "Drive", value: "Single",
                      choices: ["Single", "Super high speed continuous shooting", "Continuous high speed", "Continuous low speed"], format: .named(DriveMode.names)),
        CameraSetting(key: ShutterType.key, label: "Shutter mode", group: "Drive", value: ShutterType.firstCurtain, choices: [ShutterType.firstCurtain, ShutterType.mechanical, ShutterType.electronic], format: .named(ShutterType.names)),
        CameraSetting(key: .focusMode, label: "AF operation", group: "Focus", value: "One Shot", choices: ["One Shot", "AI Servo"]),
        CameraSetting(key: SettingKey(rawValue: "subjectdetection"), label: "Subject to detect", group: "Focus", value: "People", choices: ["None", "People", "Animals", "Vehicles"]),
        CameraSetting(key: SettingKey(rawValue: "eyedetection"), label: "Eye detection", group: "Focus", value: "Enable", choices: ["Disable", "Enable"]),
        CameraSetting(key: .focusBracketing, label: "In camera", group: "Focus Bracketing", value: "Off", choices: ["Off", "On"]),
        CameraSetting(key: .focusBracketingShots, label: "Shots", group: "Focus Bracketing", value: "20", choices: []),
        CameraSetting(key: .focusBracketingIncrement, label: "Increment", group: "Focus Bracketing", value: "4", choices: (1...10).map(String.init)),
        CameraSetting(key: .whiteBalance, label: "White balance", group: "Color", value: "Auto",
                      choices: ["Auto", "Daylight", "Shade", "Cloudy", "Tungsten", "Fluorescent", "Flash", "Manual"]),
        CameraSetting(key: .battery, label: "Battery", group: "Status", value: "100%", choices: [], isReadOnly: true),
    ]
}
