import Foundation
import Metal
import Monitoring

struct FrameDelivery: @unchecked Sendable {
    /// `nil` while the viewer shows a still and only the clean output is live.
    var texture: (any MTLTexture)?
    var clean: (any MTLTexture)?
    /// Only set when the scopes or the frame rate were refreshed with this frame.
    var scopes: ScopeImages?
    var framesPerSecond: Double?
}

/// Processes frames off the main thread and always passes on only the newest result.
final class FramePump: @unchecked Sendable {
    private let processor: MonitorProcessor
    private let lock = NSLock()
    // Everything below is guarded by `lock`.
    private var options = AnalysisOptions()
    private var waveformMode = WaveformMode.parade
    private var wantsClean = false
    private var isPaused = false
    private var recorder: MovieRecorder?
    private var onRecordingError: (@Sendable (any Error) -> Void)?
    private var newest: VideoFrame?
    private var newestArrival: ContinuousClock.Instant?
    private var pending: FrameDelivery?
    private var pendingLevels: AudioLevels?
    private var lastScopes: ContinuousClock.Instant?
    private var rateStart: ContinuousClock.Instant?
    private var rateFrames = 0

    init(processor: MonitorProcessor) { self.processor = processor }

    func configure(options: AnalysisOptions, waveformMode: WaveformMode) {
        lock.withLock {
            self.options = options
            self.waveformMode = waveformMode
            lastScopes = nil
        }
    }

    func setWantsClean(_ value: Bool) { lock.withLock { wantsClean = value } }
    /// While paused, live frames are still recorded and sent to the clean output, but not shown in the viewer.
    func setPaused(_ value: Bool) { lock.withLock { isPaused = value } }

    func setRecorder(_ recorder: MovieRecorder?, onError: (@Sendable (any Error) -> Void)? = nil) {
        lock.withLock {
            self.recorder = recorder
            onRecordingError = onError
        }
    }

    var newestFrame: VideoFrame? { lock.withLock { newest } }
    var timeSinceNewestFrame: Duration? { lock.withLock { newestArrival.map { ContinuousClock.now - $0 } } }

    /// Call when the source changes.
    func reset() {
        lock.withLock {
            lastScopes = nil
            rateStart = nil
            rateFrames = 0
            newest = nil
            newestArrival = nil
            pending = nil
            pendingLevels = nil
        }
        processor.releaseBuffers()
    }

    func handle(_ frame: VideoFrame, deliver: @escaping @MainActor @Sendable (FrameDelivery) -> Void) throws {
        let now = ContinuousClock.now
        let (recorder, onError) = lock.withLock {
            newest = frame
            newestArrival = now
            return (self.recorder, onRecordingError)
        }
        if let recorder {
            do { try recorder.append(frame) } catch {
                lock.withLock { if self.recorder === recorder { self.recorder = nil } }
                onError?(error)
            }
        }
        let (options, mode, clean, paused, scopesDue, rate) = lock.withLock { () -> (AnalysisOptions, WaveformMode, Bool, Bool, Bool, Double?) in
            let due = !isPaused && (lastScopes.map { now - $0 > .milliseconds(80) } ?? true)
            if due { lastScopes = now }
            return (self.options, waveformMode, wantsClean, isPaused, due, measureRate(now))
        }
        guard !paused || clean else { return }
        let result = try processor.process(frame, options: options, wantsClean: clean)
        var delivery = FrameDelivery(texture: paused ? nil : result.texture, clean: result.clean, framesPerSecond: rate)
        if scopesDue { delivery.scopes = ScopeImages(result.scopes, mode: mode, options: options, vectorSpace: result.vectorSpace) }
        let mustSchedule = lock.withLock {
            let isFirst = pending == nil
            // A skipped frame must not swallow its scope update.
            delivery.scopes = delivery.scopes ?? pending?.scopes
            delivery.framesPerSecond = delivery.framesPerSecond ?? pending?.framesPerSecond
            pending = delivery
            return isFirst
        }
        guard mustSchedule else { return }
        Task { @MainActor in
            if let latest = self.takePending() { deliver(latest) }
        }
    }

    func handle(_ chunk: AudioChunk, deliver: @escaping @MainActor @Sendable (AudioLevels) -> Void) {
        let (recorder, onError) = lock.withLock { (self.recorder, onRecordingError) }
        if let recorder {
            do { try recorder.append(chunk) } catch {
                lock.withLock { if self.recorder === recorder { self.recorder = nil } }
                onError?(error)
            }
        }
        // Loudest level since the last delivery, so no peak is missed.
        let mustSchedule = lock.withLock {
            defer {
                pendingLevels = pendingLevels.map { AudioLevels(left: max($0.left, chunk.levels.left), right: max($0.right, chunk.levels.right)) } ?? chunk.levels
            }
            return pendingLevels == nil
        }
        guard mustSchedule else { return }
        Task { @MainActor in
            let levels = self.lock.withLock {
                defer { self.pendingLevels = nil }
                return self.pendingLevels
            }
            if let levels { deliver(levels) }
        }
    }

    /// Processes a frozen frame or a photo. `options` are the current ones, as far as they fit the picture.
    func render(still frame: VideoFrame, options: AnalysisOptions, usesFilm: Bool = false, usesLUT: Bool = true) throws -> FrameDelivery {
        let mode = lock.withLock { waveformMode }
        let result = try processor.process(frame, options: options, isStill: true, usesFilm: usesFilm, usesLUT: usesLUT)
        return FrameDelivery(texture: result.texture, scopes: ScopeImages(result.scopes, mode: mode, options: options, vectorSpace: result.vectorSpace))
    }

    func releaseStill() { processor.releaseStill() }

    private func takePending() -> FrameDelivery? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }

    /// Returns a new frame rate once per second. Call with the lock held.
    private func measureRate(_ now: ContinuousClock.Instant) -> Double? {
        guard let start = rateStart else {
            rateStart = now
            return nil
        }
        rateFrames += 1
        let elapsed = now - start
        guard elapsed >= .seconds(1) else { return nil }
        defer {
            rateStart = now
            rateFrames = 0
        }
        return Double(rateFrames) / (elapsed / .seconds(1))
    }
}
