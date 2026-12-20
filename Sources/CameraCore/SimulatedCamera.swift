import Foundation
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
    private var shots: [String: StudioScene.Look] = [:]
    private static let rememberedShots = 1000
    /// Focus position zero is on the large sphere.
    private static let startDistance: Float = 13.5
    private static let liveScene = StudioScene(width: 960, height: 540)
    private static let photoScene = StudioScene(width: 1440, height: 960)
    private var frameCount = 0
    /// Set on the body of a real camera, not over the network.
    private var curve = SignalCurve.canonLog3
    private var frameRate = 25.0
    /// Timecode in “Rec Run”: it only runs while recording.
    private var recordedSeconds = 0.0
    private var recordingSince: ContinuousClock.Instant?

    public init(mode: CameraMode, captureDuration: Duration = .milliseconds(150)) {
        self.mode = mode
        self.captureDuration = captureDuration
        displayName = mode == .photo ? "Simulated R5 C (Photo)" : "Simulated R5 C (Video with WFT-R10)"
        table = mode == .photo ? Self.photoSettings : CinemaValues.settings(curve: .canonLog3, frameRate: 25)
    }

    /// Plays the part of the menus on the camera body.
    public func setOnBody(frameRate: Double, curve: SignalCurve) {
        guard mode == .video else { return }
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
        mode == .photo ? [.settings, .liveView, .focusDrive, .stillCapture, .fileTransfer] : [.settings, .liveView, .focusDrive, .movieRecording]
    }

    public func connect() async throws -> CameraInfo {
        isConnected = true
        return CameraInfo(model: displayName, mode: mode, capabilities: capabilities)
    }

    public func disconnect() async {
        isConnected = false
        stopClock()
        isRecording = false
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
        guard old.choices.contains(value) else { throw CameraError.invalidValue(key, value) }
        table[index] = old.with(value: value)
        if key == .shutterMode { replace(CinemaValues.shutter(mode: value, frameRate: frameRate)) }
        if key == .whiteBalance, let preset = CinemaValues.presets[value] {
            table = table.map { $0.key == .colorTemperature ? $0.with(value: preset) : $0 }
        }
        return table[index]
    }

    public func status() async throws -> CameraStatus? {
        try requireConnection()
        guard mode == .video else { return nil }
        return CameraStatus(recording: isRecording ? .recording : .standby, recordingText: isRecording ? "REC" : "STBY", timecode: timecode, format: "XF-AVC",
                            slots: [.init(name: "A", state: .ready, minutes: max(0, 156 - Int(seconds / 60)), isSelected: true), .init(name: "B", state: .empty, minutes: nil, isSelected: false)])
    }

    public func capture() async throws -> CaptureResult {
        try require(.stillCapture, "still capture")
        try await Task.sleep(for: captureDuration)
        shotCount += 1
        let name = String(format: "SIM_%04d.JPG", shotCount)
        shots[name] = look
        if shotCount > Self.rememberedShots { shots[String(format: "SIM_%04d.JPG", shotCount - Self.rememberedShots)] = nil }
        return CaptureResult(files: [CapturedFile(folder: "/SIM", name: name)], date: Date())
    }

    public func download(_ file: CapturedFile, to destination: URL) async throws {
        try require(.fileTransfer, "file transfer")
        guard let shot = shots[file.name] else { throw CameraError.deviceFailure("\(file.name) is no longer on the card.") }
        try Self.photoScene.frame(shot).write(to: destination, as: .jpeg)
    }

    public func setRecording(_ recording: Bool) async throws {
        try require(.movieRecording, "movie recording")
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
    private var look: StudioScene.Look { mode == .photo ? photoLook : videoLook }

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
        return StudioScene.Look(gain: balance * exposure, focus: Float(focusPosition) + Self.startDistance, aperture: aperture, iso: iso, seed: frameCount &* 9973, curve: curve)
    }

    private var photoLook: StudioScene.Look {
        frameCount += 1
        let iso = Float(value(.iso)) ?? 400, aperture = Float(value(.aperture)) ?? 4
        let seconds = Float(ShutterSpeed.seconds(value(.shutterSpeed)) ?? 1 / 125)
        let exposure = iso / 400 * (16 / (aperture * aperture)) * (seconds * 125)
        // Blue, green, red. The set is lit with daylight, so other presets shift its colours.
        let balance: SIMD3<Float> = switch value(.whiteBalance) {
        case "Shade": SIMD3(0.82, 1, 1.13)
        case "Cloudy": SIMD3(0.91, 1, 1.06)
        case "Tungsten": SIMD3(1.62, 1, 0.62)
        case "Fluorescent": SIMD3(1.3, 0.97, 0.8)
        case "Flash": SIMD3(0.95, 1, 1.03)
        default: SIMD3(repeating: 1)
        }
        return StudioScene.Look(gain: balance * exposure, focus: Float(focusPosition) + Self.startDistance, aperture: aperture, iso: iso, seed: frameCount &* 9973)
    }

    private static let photoSettings = [
        CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: "400",
                      choices: ["Auto", "100", "200", "400", "800", "1600", "3200", "6400", "12800", "25600", "51200"]),
        CameraSetting(key: .aperture, label: "Aperture", group: "Exposure", value: "4", choices: ["2.8", "4", "5.6", "8", "11", "16", "22"]),
        CameraSetting(key: .shutterSpeed, label: "Shutter", group: "Exposure", value: "1/125",
                      choices: ["1/8000", "1/4000", "1/2000", "1/1000", "1/500", "1/250", "1/125", "1/60", "1/30", "1/15", "1/8", "1/4", "1/2", "1"]),
        CameraSetting(key: .whiteBalance, label: "White balance", group: "Color", value: "Auto",
                      choices: ["Auto", "Daylight", "Shade", "Cloudy", "Tungsten", "Fluorescent", "Flash", "Manual"]),
        CameraSetting(key: .battery, label: "Battery", group: "Status", value: "100%", choices: [], isReadOnly: true),
    ]
}
