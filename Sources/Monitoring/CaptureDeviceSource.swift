import AVFoundation

/// HDMI capture card, or the R5 C as a USB webcam (UVC).
public final class CaptureDeviceSource: NSObject, VideoSource, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    public struct Device: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
    }

    public let name: String
    /// `nil` for sound only.
    private let deviceID: String?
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

    /// Only a microphone, for a picture that comes from somewhere else.
    public init(sound: Device) {
        deviceID = nil
        audioID = sound.id
        name = sound.name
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
        if deviceID != nil, await !AVCaptureDevice.requestAccess(for: .video) { throw MonitorError.accessDenied }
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
        guard let deviceID else {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            if let audioID { try addAudio(audioID) }
            return
        }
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

    /// Without a picture, the clock of the microphone sets the pace. The live view of the camera runs on the clock of the Mac, so the sound has to follow it.
    private func onHostClock(_ buffer: CMSampleBuffer) -> CMSampleBuffer {
        guard deviceID == nil, let clock = session.synchronizationClock, clock !== CMClockGetHostTimeClock() else { return buffer }
        var timing = CMSampleTimingInfo(), copy: CMSampleBuffer?
        guard CMSampleBufferGetSampleTimingInfo(buffer, at: 0, timingInfoOut: &timing) == noErr else { return buffer }
        timing.presentationTimeStamp = CMSyncConvertTime(timing.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock())
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: buffer, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr else { return buffer }
        return copy ?? buffer
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureAudioDataOutput {
            if let chunk = AudioChunk(onHostClock(sampleBuffer)) { onAudio?(chunk) }
            return
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(VideoFrame(pixelBuffer: buffer, time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
    }
}

/// The live view of a camera has no sound, so a microphone on this Mac adds it.
public final class SourceWithSound: VideoSource, Sendable {
    public let name: String
    private let picture: any VideoSource
    private let sound: any VideoSource
    private let onSilence: @Sendable (any Error) -> Void

    /// `onSilence` is called if the sound does not start or ends. The picture goes on without it.
    public init(picture: any VideoSource, sound: any VideoSource, onSilence: @escaping @Sendable (any Error) -> Void = { _ in }) {
        self.picture = picture
        self.sound = sound
        self.onSilence = onSilence
        name = picture.name
    }

    public func start(onFrame: @escaping @Sendable (VideoFrame) -> Void, onAudio: @escaping @Sendable (AudioChunk) -> Void, onFailure: @escaping @Sendable (any Error) -> Void) async throws {
        do { try await sound.start(onFrame: { _ in }, onAudio: onAudio, onFailure: onSilence) } catch {
            await sound.stop()
            onSilence(error)
        }
        do { try await picture.start(onFrame: onFrame, onAudio: { _ in }, onFailure: onFailure) } catch {
            await sound.stop()
            throw error
        }
    }

    public func stop() async {
        await picture.stop()
        await sound.stop()
    }
}
