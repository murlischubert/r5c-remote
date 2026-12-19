import AVFoundation

/// HDMI capture card, or the R5 C as a USB webcam (UVC).
public final class CaptureDeviceSource: NSObject, VideoSource, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    public struct Device: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
    }

    public let name: String
    private let deviceID: String
    private let audioID: String?
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "r5c.capture.session")
    private let audioQueue = DispatchQueue(label: "r5c.capture.audio", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "r5c.capture.frames", qos: .userInteractive)
    /// Use on `frameQueue` only.
    private var onFrame: (@Sendable (VideoFrame) -> Void)?
    /// Use on `audioQueue` only.
    private var onAudio: (@Sendable (AudioChunk) -> Void)?
    /// Use on `sessionQueue` only.
    private var errorObserver: (any NSObjectProtocol)?

    public init(device: Device, audio: Device? = nil) {
        deviceID = device.id
        audioID = audio?.id
        name = device.name
    }

    /// External devices only, so the built-in camera never starts by accident.
    public static func availableDevices() -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// Sound inputs. Capture cards usually appear here under the same name as their picture.
    public static func availableAudioDevices() -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    public func start(onFrame: @escaping @Sendable (VideoFrame) -> Void,
                      onAudio: @escaping @Sendable (AudioChunk) -> Void,
                      onFailure: @escaping @Sendable (any Error) -> Void) async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw MonitorError.accessDenied }
        if audioID != nil, await !AVCaptureDevice.requestAccess(for: .audio) { throw MonitorError.audioAccessDenied }
        frameQueue.sync { self.onFrame = onFrame }
        audioQueue.sync { self.onAudio = onAudio }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            sessionQueue.async {
                do {
                    try self.configure()
                    self.errorObserver = NotificationCenter.default.addObserver(
                        forName: AVCaptureSession.runtimeErrorNotification, object: self.session, queue: nil
                    ) { note in
                        onFailure(note.userInfo?[AVCaptureSessionErrorKey] as? any Error ?? MonitorError.deviceUnavailable)
                    }
                    self.session.startRunning()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async {
                self.session.stopRunning()
                if let observer = self.errorObserver { NotificationCenter.default.removeObserver(observer) }
                self.errorObserver = nil
                self.frameQueue.sync { self.onFrame = nil }
                self.audioQueue.sync { self.onAudio = nil }
                continuation.resume()
            }
        }
    }

    private func configure() throws {
        guard session.inputs.isEmpty else { return }
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { throw MonitorError.deviceUnavailable }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input), session.canAddOutput(output) else { throw MonitorError.deviceUnavailable }
        session.sessionPreset = .high
        session.addInput(input)
        session.addOutput(output)
        if let audioID { try addAudio(audioID) }
    }

    private func addAudio(_ id: String) throws {
        guard let device = AVCaptureDevice(uniqueID: id) else { throw MonitorError.deviceUnavailable }
        let input = try AVCaptureDeviceInput(device: device), output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioChunk.sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        output.setSampleBufferDelegate(self, queue: audioQueue)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw MonitorError.deviceUnavailable }
        session.addInput(input)
        session.addOutput(output)
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureAudioDataOutput {
            if let chunk = AudioChunk(sampleBuffer) { onAudio?(chunk) }
            return
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(VideoFrame(pixelBuffer: buffer, time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
    }
}
