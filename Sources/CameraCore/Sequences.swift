import Foundation
import os

public struct FocusStackPlan: Equatable, Sendable {
    public var frameCount: Int
    public var direction: FocusDirection
    public var stepSize: FocusStepSize
    public var drivesPerFrame: Int
    public var settle: Duration
    public var returnToStart: Bool

    public init(frameCount: Int = 10, direction: FocusDirection = .far, stepSize: FocusStepSize = .small,
                drivesPerFrame: Int = 1, settle: Duration = .milliseconds(500), returnToStart: Bool = true) {
        self.frameCount = frameCount
        self.direction = direction
        self.stepSize = stepSize
        self.drivesPerFrame = drivesPerFrame
        self.settle = settle
        self.returnToStart = returnToStart
    }

    public func validate() throws {
        guard (2...999).contains(frameCount) else { throw CameraError.invalidPlan("Focus stacking needs 2 to 999 frames.") }
        guard (1...50).contains(drivesPerFrame) else { throw CameraError.invalidPlan("Use 1 to 50 focus steps per frame.") }
        guard frameCount * drivesPerFrame <= 5000 else { throw CameraError.invalidPlan("This stack needs too many focus moves. Use fewer frames or a larger step size.") }
        guard settle >= .zero else { throw CameraError.invalidPlan("The settle time must not be negative.") }
    }
}

public struct IntervalPlan: Equatable, Sendable {
    public var frameCount: Int
    public var interval: Duration

    public init(frameCount: Int = 100, interval: Duration = .seconds(5)) {
        self.frameCount = frameCount
        self.interval = interval
    }

    public func validate() throws {
        guard (1...99_999).contains(frameCount) else { throw CameraError.invalidPlan("Use 1 to 99,999 frames.") }
        guard interval > .zero else { throw CameraError.invalidPlan("The interval must be greater than zero.") }
    }
}

/// Exposure series by shutter speed, centred on the current value.
public struct BracketPlan: Equatable, Sendable {
    public var frameCount: Int
    /// Distance between two frames in entries of the camera's shutter speed list, usually thirds of a stop.
    public var step: Int

    public init(frameCount: Int = 3, step: Int = 3) {
        self.frameCount = frameCount
        self.step = step
    }

    public func validate() throws {
        guard (3...9).contains(frameCount), !frameCount.isMultiple(of: 2) else { throw CameraError.invalidPlan("Use 3, 5, 7 or 9 frames.") }
        guard (1...9).contains(step) else { throw CameraError.invalidPlan("Use a step of 1 to 9 shutter speeds.") }
    }

    /// Shutter speeds in shooting order.
    public func values(for setting: CameraSetting) throws -> [String] {
        try validate()
        let speeds = setting.choices.filter { ShutterSpeed.seconds($0) != nil }
        guard !setting.isReadOnly, let center = speeds.firstIndex(of: setting.value) else {
            throw CameraError.invalidPlan("Set the camera to manual exposure with a fixed shutter speed first.")
        }
        let indices = (0..<frameCount).map { center + ($0 - frameCount / 2) * step }
        guard let first = indices.first, let last = indices.last, first >= 0, last < speeds.count else {
            throw CameraError.invalidPlan("The bracket goes beyond the shutter speeds of the camera. Use fewer frames or a smaller step.")
        }
        return indices.map { speeds[$0] }
    }
}

public struct SequenceProgress: Equatable, Sendable {
    public let completed: Int
    public let total: Int
    public let last: CaptureResult
    /// Shutter speed of this frame, if the sequence changes it.
    public var shutterSpeed: String?
}

/// Lets the user stop the focus from returning after a sequence has been cancelled.
public final class SequenceControl: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    public init() {}
    public func skipReturn() { state.withLock { $0 = true } }
    var skipsReturn: Bool { state.withLock { $0 } }
}

public enum SequenceRunner {
    /// This many failed photos in a row end an interval sequence.
    static let toleratedFailures = 3

    public typealias ProgressHandler = @Sendable (SequenceProgress) async -> Void

    /// Drives focus back even after cancellation or an error. The return is approximate,
    /// because focus drive is relative and lenses have backlash.
    public static func run(_ plan: FocusStackPlan, on camera: any CameraBackend, control: SequenceControl = SequenceControl(),
                           progress: ProgressHandler = { _ in }) async throws -> [CaptureResult] {
        try plan.validate()
        var results: [CaptureResult] = []
        var drives = 0
        var failure: (any Error)?
        do {
            for index in 0..<plan.frameCount {
                try Task.checkCancellation()
                let result = try await camera.capture()
                results.append(result)
                await progress(SequenceProgress(completed: index + 1, total: plan.frameCount, last: result))
                guard index < plan.frameCount - 1 else { break }
                for _ in 0..<plan.drivesPerFrame {
                    try Task.checkCancellation()
                    try await camera.driveFocus(plan.direction, plan.stepSize)
                    drives += 1
                }
                try await Task.sleep(for: plan.settle)
            }
        } catch {
            failure = error
        }
        let count = plan.returnToStart ? drives : 0
        return try await finish(results, failure: failure) {
            for _ in 0..<count where !control.skipsReturn { try await camera.driveFocus(plan.direction.reversed, plan.stepSize) }
        }
    }

    /// Start times follow a fixed grid, so shutter delays do not add up. Times that have passed are skipped
    /// instead of being made up for in a burst, and a single failed photo does not end the sequence.
    public static func run(_ plan: IntervalPlan, on camera: any CameraBackend,
                           progress: ProgressHandler = { _ in }) async throws -> [CaptureResult] {
        try plan.validate()
        let clock = ContinuousClock()
        let start = clock.now
        var results: [CaptureResult] = [], next = start, failures = 0
        for index in 0..<plan.frameCount {
            try await clock.sleep(until: next)
            do {
                let result = try await camera.capture()
                failures = 0
                results.append(result)
                await progress(SequenceProgress(completed: index + 1, total: plan.frameCount, last: result))
            } catch CameraError.deviceFailure(let reason) {
                failures += 1
                if failures >= toleratedFailures { throw CameraError.deviceFailure(reason) }
            }
            let passed = Int(((clock.now - start) / plan.interval).rounded(.down))
            next = start.advanced(by: plan.interval * (passed + 1))
        }
        return results
    }

    /// Restores the original shutter speed even after cancellation or an error.
    public static func run(_ plan: BracketPlan, on camera: any CameraBackend,
                           progress: ProgressHandler = { _ in }) async throws -> [CaptureResult] {
        guard let shutter = try await camera.settings().first(where: { $0.key == .shutterSpeed }) else { throw CameraError.unsupported("shutter speed") }
        let values = try plan.values(for: shutter)
        var results: [CaptureResult] = []
        var failure: (any Error)?
        do {
            for (index, value) in values.enumerated() {
                try Task.checkCancellation()
                guard try await camera.set(.shutterSpeed, to: value).value == value else {
                    throw CameraError.deviceFailure("The camera did not accept the shutter speed \(value).")
                }
                let result = try await camera.capture()
                results.append(result)
                await progress(SequenceProgress(completed: index + 1, total: values.count, last: result, shutterSpeed: value))
            }
        } catch {
            failure = error
        }
        return try await finish(results, failure: failure) { _ = try await camera.set(.shutterSpeed, to: shutter.value) }
    }

    /// Runs the clean-up in a separate task, so cancelling the sequence does not cancel it too.
    private static func finish(_ results: [CaptureResult], failure: (any Error)?,
                               cleanUp: @escaping @Sendable () async throws -> Void) async throws -> [CaptureResult] {
        do { try await Task { try await cleanUp() }.value } catch { throw failure ?? error }
        if let failure { throw failure }
        return results
    }
}
