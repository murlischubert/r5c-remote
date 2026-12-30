import CoreGraphics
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
    func capture(_ exposure: Exposure) async throws -> CaptureResult
    /// Presses the release and keeps it down. The camera shoots at the speed of its drive mode until `endBurst`.
    func startBurst() async throws
    func endBurst() async throws
    /// Files saved since the last question that no `capture` has returned, also from photos taken with the button on the camera.
    /// Waits up to `limit` for the first one.
    func newFiles(within limit: Duration) async throws -> [CapturedFile]
    /// Copies a file from the card to `destination`, which must not exist yet.
    func download(_ file: CapturedFile, to destination: URL) async throws
    func setRecording(_ recording: Bool) async throws
    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws
    func liveViewFrame() async throws -> PixelFrame
    /// Where the camera focused in the latest live picture. Asks the camera nothing.
    func focusFrames() async -> [FocusFrame]
    /// Moves the focus point to a place in the live view, from 0 to 1 from the top left, and focuses there.
    func focus(at place: CGPoint) async throws
}

extension CameraBackend {
    public func step(_ key: SettingKey, up: Bool) async throws -> CameraSetting { throw CameraError.unsupported("steps for \(key.rawValue)") }
    public func reload() async throws {}
    public func status() async throws -> CameraStatus? { nil }
    public func capture() async throws -> CaptureResult { try await capture(.standard) }
    public func startBurst() async throws { throw CameraError.unsupported("continuous shooting") }
    public func endBurst() async throws {}
    public func newFiles(within limit: Duration) async throws -> [CapturedFile] { [] }

    public func download(_ file: CapturedFile, to destination: URL) async throws { throw CameraError.unsupported("file transfer") }

    public func focusFrames() async -> [FocusFrame] { [] }
    public func focus(at place: CGPoint) async throws { throw CameraError.unsupported("focusing by a click") }

    /// Live view over the control connection is optional. The main source for monitoring is a `VideoSource`.
    public func liveViewFrame() async throws -> PixelFrame { throw CameraError.unsupported("live view") }
}
