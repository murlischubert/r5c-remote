import Foundation
import UniformTypeIdentifiers

/// Simulated R5 C. The value lists are examples, not read from a real camera.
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

    public init(mode: CameraMode, captureDuration: Duration = .milliseconds(150)) {
        self.mode = mode
        self.captureDuration = captureDuration
        displayName = mode == .photo ? "Simulated R5 C (Photo)" : "Simulated R5 C (Video with WFT-R10)"
        table = Self.defaultSettings(for: mode)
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
        table[index] = CameraSetting(key: key, label: old.label, group: old.group, value: value, choices: old.choices)
        return table[index]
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

    private func value(_ key: SettingKey) -> String { table.first { $0.key == key }?.value ?? "" }

    /// Exposure relative to ISO 400, f/4, 1/125 s. “Auto” counts as ISO 400.
    private var look: StudioScene.Look {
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

    private static func defaultSettings(for mode: CameraMode) -> [CameraSetting] {
        let shutter = mode == .photo
            ? ["1/8000", "1/4000", "1/2000", "1/1000", "1/500", "1/250", "1/125", "1/60", "1/30", "1/15", "1/8", "1/4", "1/2", "1"]
            : ["1/2000", "1/1000", "1/500", "1/250", "1/125", "1/100", "1/60", "1/50", "1/25"]
        return [
            CameraSetting(key: .iso, label: "ISO", group: "Exposure", value: "400",
                          choices: ["Auto", "100", "200", "400", "800", "1600", "3200", "6400", "12800", "25600", "51200"]),
            CameraSetting(key: .aperture, label: "Aperture", group: "Exposure", value: "4",
                          choices: ["2.8", "4", "5.6", "8", "11", "16", "22"]),
            CameraSetting(key: .shutterSpeed, label: "Shutter", group: "Exposure", value: "1/125", choices: shutter),
            CameraSetting(key: .whiteBalance, label: "White balance", group: "Color", value: "Auto",
                          choices: ["Auto", "Daylight", "Shade", "Cloudy", "Tungsten", "Fluorescent", "Flash", "Manual"]),
            CameraSetting(key: .battery, label: "Battery", group: "Status", value: "100%",
                          choices: [], isReadOnly: true),
        ]
    }
}
