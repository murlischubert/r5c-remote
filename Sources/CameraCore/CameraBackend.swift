import Foundation

/// Common interface of all control connections (simulator, USB, later the WFT-R10).
/// One actor per camera, so device state is never changed concurrently.
public protocol CameraBackend: Actor {
    nonisolated var displayName: String { get }

    func connect() async throws -> CameraInfo
    func disconnect() async
    func settings() async throws -> [CameraSetting]
    /// Sets a value and returns the state the camera reports afterwards.
    func set(_ key: SettingKey, to value: String) async throws -> CameraSetting
    func capture() async throws -> CaptureResult
    /// Copies a file from the card to `destination`, which must not exist yet.
    func download(_ file: CapturedFile, to destination: URL) async throws
    func setRecording(_ recording: Bool) async throws
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws
    func liveViewFrame() async throws -> PixelFrame
}

extension CameraBackend {
    public func download(_ file: CapturedFile, to destination: URL) async throws { throw CameraError.unsupported("file transfer") }

    /// Live view over the control connection is optional. The main source for monitoring is a `VideoSource`.
    public func liveViewFrame() async throws -> PixelFrame { throw CameraError.unsupported("live view") }
}
