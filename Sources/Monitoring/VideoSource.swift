import CameraCore
import CoreMedia
import CoreVideo
import Foundation
import os

/// One video frame. The buffer is only read after it has been handed over.
public struct VideoFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    /// When the frame was captured, on the host clock.
    public let time: CMTime
    public var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    public var height: Int { CVPixelBufferGetHeight(pixelBuffer) }

    public init(pixelBuffer: CVPixelBuffer, time: CMTime) {
        self.pixelBuffer = pixelBuffer
        self.time = time
    }

    public init(_ frame: PixelFrame, time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) throws {
        let attributes: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        var created: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, frame.width, frame.height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &created)
        guard status == kCVReturnSuccess, let buffer = created else { throw MonitorError.pixelBuffer(status) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw MonitorError.pixelBuffer(kCVReturnError) }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        frame.bgra.withUnsafeBytes { source in
            for y in 0..<frame.height {
                memcpy(base + y * stride, source.baseAddress! + y * frame.width * 4, frame.width * 4)
            }
        }
        pixelBuffer = buffer
        self.time = time
    }
}

extension VideoFrame {
    /// A smaller copy for measuring, with every so many pixels left out. `expandsRange` as in `AnalysisOptions`.
    public func sample(maxPixelSize: Int, expandsRange: Bool = false) -> PixelFrame? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA, CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let step = max(1, (max(width, height) + maxPixelSize - 1) / maxPixelSize), rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let columns = (width + step - 1) / step, rows = (height + step - 1) / step
        let levels = (0..<256).map { UInt8(min(255, max(0, expandsRange ? (Double($0) - 16) * 255 / 219 : Double($0)))) }
        var bytes = [UInt8](repeating: 255, count: columns * rows * 4)
        for y in 0..<rows { for x in 0..<columns { for c in 0..<3 { bytes[(y * columns + x) * 4 + c] = levels[Int(base[y * step * rowBytes + x * step * 4 + c])] } } }
        return PixelFrame(width: columns, height: rows, bgra: bytes)
    }
}

extension VideoFrame {
    /// Average red, green and blue level from 0 to 1 around a place, given from 0 to 1 from the top left. The square measures an eightieth of the picture's width.
    public func level(x: Double, y: Double, expandsRange: Bool = false) -> SIMD3<Double>? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA, (0...1).contains(x), (0...1).contains(y), CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let reach = max(1, width / 160), rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer), centerX = min(width - 1, Int(x * Double(width))), centerY = min(height - 1, Int(y * Double(height)))
        // A photo of 45 megapixels does not need every pixel of the square.
        let step = max(1, reach / 8)
        var sum = SIMD3<Double>.zero, count = 0.0
        for row in stride(from: max(0, centerY - reach), through: min(height - 1, centerY + reach), by: step) {
            for column in stride(from: max(0, centerX - reach), through: min(width - 1, centerX + reach), by: step) {
                let pixel = base + row * rowBytes + column * 4
                sum += SIMD3(Double(pixel[2]), Double(pixel[1]), Double(pixel[0]))
                count += 1
            }
        }
        let level = sum / count / 255
        return expandsRange ? ((level * 255 - 16) / 219).clamped(lowerBound: .zero, upperBound: .one) : level
    }
}

public enum MonitorError: Error, LocalizedError {
    case metalUnavailable
    case gpu(String)
    case pixelBuffer(CVReturn)
    case accessDenied
    case audioAccessDenied
    case deviceUnavailable

    public var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is not available on this Mac."
        case .gpu(let reason): "GPU error: \(reason)"
        case .pixelBuffer(let code): "Could not create an image buffer (code \(code))."
        case .accessDenied: "No access to video devices. Allow it in System Settings › Privacy & Security › Camera."
        case .audioAccessDenied: "No access to sound. Allow it in System Settings › Privacy & Security › Microphone."
        case .deviceUnavailable: "The video device is not available."
        }
    }
}

/// Picture source for monitoring, independent of the control connection.
public protocol VideoSource: AnyObject, Sendable {
    var name: String { get }
    func start(onFrame: @escaping @Sendable (VideoFrame) -> Void,
               onAudio: @escaping @Sendable (AudioChunk) -> Void,
               onFailure: @escaping @Sendable (any Error) -> Void) async throws
    func stop() async
}

/// Fetches live view over the control connection.
public actor BackendLiveViewSource: VideoSource {
    public nonisolated let name: String
    private let camera: any CameraBackend
    private let interval: Duration
    private let hasTestTone: Bool
    private var task: Task<Void, Never>?
    /// Frames are processed here, because waiting for the GPU must not block the threads shared by all Swift tasks.
    private let frameQueue = DispatchQueue(label: "r5c.liveview.frames", qos: .userInteractive)

    /// `longestPause` is the longest wait between two attempts while the camera sends no pictures.
    /// While `isCameraWorking` says so, for example during a series, failed frames never count; otherwise live view gives up after a while.
    public init(camera: any CameraBackend, framesPerSecond: Int = 25, hasTestTone: Bool = false, longestPause: Duration = .seconds(2),
                isCameraWorking: @escaping @Sendable () -> Bool = { false }) {
        self.longestPause = longestPause
        self.isCameraWorking = isCameraWorking
        self.camera = camera
        name = "Live view: \(camera.displayName)"
        self.hasTestTone = hasTestTone
        interval = .nanoseconds(1_000_000_000 / max(1, framesPerSecond))
    }

    /// Closed as soon as the source stops, so nothing arrives late from a fetch that is still running.
    private final class Gate: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: true)
        var isOpen: Bool { state.withLock { $0 } }
        func close() { state.withLock { $0 = false } }
    }

    private var gate: Gate?
    /// Failed frames are normal, for example while the camera focuses, takes a series or writes it to its card.
    /// So live view never gives up because of them: it asks less often, and the viewer says that no new pictures arrive.
    /// Only a lost connection ends it.
    private let longestPause: Duration
    private let isCameraWorking: @Sendable () -> Bool
    /// Failed frames in a row while the camera is idle and not merely busy, for example in a mode without live view.
    private static let toleratedFailures = 15

    deinit { task?.cancel() }

    public func start(onFrame: @escaping @Sendable (VideoFrame) -> Void,
                      onAudio: @escaping @Sendable (AudioChunk) -> Void,
                      onFailure: @escaping @Sendable (any Error) -> Void) async throws {
        await stop()
        let gate = Gate()
        self.gate = gate
        // Returns once the frame has been handled, so a slow consumer lowers the rate instead of piling up work.
        let deliver: @Sendable (VideoFrame) async -> Void = { [frameQueue] frame in
            await withCheckedContinuation { done in
                frameQueue.async {
                    if gate.isOpen { onFrame(frame) }
                    done.resume()
                }
            }
        }
        await deliver(try VideoFrame(try await camera.liveViewFrame()))
        task = Task { [camera, interval, hasTestTone, longestPause, isCameraWorking] in
            do {
                let clock = ContinuousClock(), host = CMClockGetHostTimeClock()
                var next = clock.now, tone = TestTone(), toneTime = CMClockGetTime(host), failures = 0, counted = 0
                while true {
                    // Keeps the rate even when fetching a frame takes a while, without trying to catch up.
                    next = max(next.advanced(by: interval), clock.now)
                    try await clock.sleep(until: next)
                    do {
                        await deliver(try VideoFrame(try await camera.liveViewFrame()))
                        failures = 0
                        counted = 0
                    } catch let error as CameraError where error != .notConnected && !error.isConnectionLost {
                        failures += 1
                        if error != .busy, !isCameraWorking() {
                            counted += 1
                            if counted >= Self.toleratedFailures { throw error }
                        }
                        try await Task.sleep(for: min(longestPause, .milliseconds(200 * failures)))
                    }
                    if hasTestTone {
                        let count = Int((CMClockGetTime(host) - toneTime).seconds * AudioChunk.sampleRate)
                        if let chunk = tone.next(count: count, time: toneTime), gate.isOpen { onAudio(chunk) }
                        toneTime = toneTime + CMTime(value: CMTimeValue(count), timescale: CMTimeScale(AudioChunk.sampleRate))
                    }
                }
            } catch is CancellationError {
            } catch {
                if gate.isOpen { onFailure(error) }
            }
        }
    }

    public func stop() async {
        gate?.close()
        gate = nil
        task?.cancel()
        task = nil
        // Waits for a frame being processed, but not for the camera, which may be busy with a long exposure.
        await withCheckedContinuation { done in frameQueue.async { done.resume() } }
    }
}
