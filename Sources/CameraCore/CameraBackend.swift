import Foundation

/// Common interface of all control connections: simulator, USB, and Browser Remote over the WFT-R10.
/// One actor per camera, so device state is never changed concurrently.
public protocol CameraBackend: Actor {
    nonisolated var displayName: String { get }

    func connect() async throws -> CameraInfo
    func disconnect() async
    func settings() async throws -> [CameraSetting]
    /// Sets a value and returns the state the camera reports afterwards.
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting
    /// One step up or down, for settings with `isStepped`.
    func step(_ key: SettingKey, up: Bool) async throws -> CameraSetting
    /// Asks for the lists of values again, if the camera does not announce changes by itself.
    func reload() async throws
    /// `nil` if the camera does not report its state.
    func status() async throws -> CameraStatus?
    func capture() async throws -> CaptureResult
    /// Copies a file from the card to `destination`, which must not exist yet.
    func download(_ file: CapturedFile, to destination: URL) async throws
    func setRecording(_ recording: Bool) async throws
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws
    func liveViewFrame() async throws -> PixelFrame
}

extension CameraBackend {
    public func step(_ key: SettingKey, up: Bool) async throws -> CameraSetting { throw CameraError.unsupported("steps for \(key.rawValue)") }
    public func reload() async throws {}
    public func status() async throws -> CameraStatus? { nil }

    public func download(_ file: CapturedFile, to destination: URL) async throws { throw CameraError.unsupported("file transfer") }

    /// Live view over the control connection is optional. The main source for monitoring is a `VideoSource`.
    public func liveViewFrame() async throws -> PixelFrame { throw CameraError.unsupported("live view") }
}
