import CameraCore
import Foundation

/// Photo control over USB. Only connect while the camera's switch is on PHOTO:
/// in VIDEO the R5 C has been reported to freeze (libgphoto2 issue 984).
public actor USBCamera: CameraBackend {
    public nonisolated let displayName = "USB camera"
    private let makeTransport: @Sendable () throws -> any HelperTransport
    private var transport: (any HelperTransport)?

    public init(transport: @escaping @Sendable () throws -> any HelperTransport) { makeTransport = transport }

    public init(helper: URL) { self.init { try HelperProcess(executable: helper) } }

    public func connect() async throws -> CameraInfo {
        await disconnect()
        transport = try makeTransport()
        do {
            guard case .cameras(let cameras) = try await send(.detect, timeout: .seconds(15)).reply else { throw Self.unexpected }
            guard let camera = cameras.first(where: { $0.model.hasPrefix("Canon EOS") }) else { throw CameraError.notFound }
            try await expectDone(.open(camera), timeout: .seconds(30))
            let (_, canDriveFocus) = try await readSettings()
            var capabilities: CameraCapabilities = [.settings, .stillCapture, .liveView, .fileTransfer]
            if canDriveFocus { capabilities.insert(.focusDrive) }
            return CameraInfo(model: camera.model, mode: .photo, capabilities: capabilities)
        } catch {
            await disconnect()
            throw error
        }
    }

    public func disconnect() async {
        guard let transport else { return }
        self.transport = nil
        await transport.finish()
    }

    public func settings() async throws -> [CameraSetting] { try await readSettings().settings }

    public func set(_ key: SettingKey, to value: String) async throws -> CameraSetting {
        guard case .setting(let item) = try await send(.set(name: key.rawValue, value: value), timeout: .seconds(15)).reply else { throw Self.unexpected }
        return SettingCatalog.setting(item)
    }

    public func capture() async throws -> CaptureResult {
        // libgphoto2 gives up by itself after 90 s. Ending the helper before that could block the camera.
        guard case .files(let files) = try await send(.capture, timeout: .seconds(150)).reply else { throw Self.unexpected }
        return CaptureResult(files: files, date: Date())
    }

    public func download(_ file: CapturedFile, to destination: URL) async throws {
        // RAW files of the R5 C have around 50 MB, and a USB 2 cable may be in use.
        try await expectDone(.download(file, path: destination.path(percentEncoded: false)), timeout: .seconds(120))
    }

    public func setRecording(_ recording: Bool) async throws { throw CameraError.unsupported("movie recording") }

    public func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) async throws {
        let step = switch size { case .small: 1; case .medium: 2; case .large: 3 }
        try await expectDone(.focus("\(direction == .near ? "Near" : "Far") \(step)"), timeout: .seconds(15))
    }

    public func liveViewFrame() async throws -> PixelFrame {
        let (reply, jpeg) = try await send(.preview, timeout: .seconds(10))
        guard reply == .picture, let frame = PixelFrame(imageData: jpeg) else { throw CameraError.deviceFailure("Live view returned no picture.") }
        return frame
    }

    // MARK: - Internals

    private static let unexpected = CameraError.deviceFailure("Unexpected reply from the USB helper.")

    private func send(_ request: HelperRequest, timeout: Duration) async throws -> (reply: HelperReply, payload: Data) {
        guard let transport else { throw CameraError.notConnected }
        let answer = try await transport.send(request, timeout: timeout)
        if case .failure(let reason) = answer.reply { throw CameraError.deviceFailure(reason) }
        if answer.reply == .inUse { throw CameraError.inUse }
        if answer.reply == .lost {
            await disconnect()
            throw CameraError.connectionLost("The USB connection to the camera was interrupted.")
        }
        return answer
    }

    private func expectDone(_ request: HelperRequest, timeout: Duration) async throws {
        guard try await send(request, timeout: timeout).reply == .done else { throw Self.unexpected }
    }

    private func readSettings() async throws -> (settings: [CameraSetting], canDriveFocus: Bool) {
        guard case .settings(let items, let canDriveFocus) = try await send(.settings, timeout: .seconds(30)).reply else { throw Self.unexpected }
        return (SettingCatalog.settings(items), canDriveFocus)
    }
}
