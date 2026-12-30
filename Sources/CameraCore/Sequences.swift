import Foundation
import os

public struct FocusStackPlan: Equatable, Sendable {
    public var frameCount: Int
    public var direction: FocusDirection
    public var stepSize: FocusStepSize
    /// Focus moves between two frames, if no range has been marked.
    public var drivesPerFrame: Int
    /// Moves from the first to the last frame. They are spread evenly over the frames.
    public var range: Int?
    /// Moves against `direction` before the first frame, to get to the start of the range. Negative values go along with it.
    public var approach: Int
    public var settle: Duration
    public var returnToStart: Bool

    public init(frameCount: Int = 10, direction: FocusDirection = .far, stepSize: FocusStepSize = .small, drivesPerFrame: Int = 1,
                range: Int? = nil, approach: Int = 0, settle: Duration = .milliseconds(500), returnToStart: Bool = true) {
        self.frameCount = frameCount
        self.direction = direction
        self.stepSize = stepSize
        self.drivesPerFrame = drivesPerFrame
        self.range = range
        self.approach = approach
        self.settle = settle
        self.returnToStart = returnToStart
    }

    /// Distance of a frame from the first one, in focus moves.
    public func position(of index: Int) -> Int {
        guard let range else { return index * drivesPerFrame }
        return Int((Double(range * index) / Double(max(1, frameCount - 1))).rounded())
    }

    public func validate() throws {
        guard (2...999).contains(frameCount) else { throw CameraError.invalidPlan("Focus bracketing needs 2 to 999 frames.") }
        if let range {
            guard range >= 1 else { throw CameraError.invalidPlan("The near and the far end of the range are at the same place.") }
            guard frameCount <= range + 1 else { throw CameraError.invalidPlan("This range only has \(range) focus steps, which is enough for \(range + 1) frames. Use fewer frames or a finer step size.") }
        } else {
            guard (1...50).contains(drivesPerFrame) else { throw CameraError.invalidPlan("Use 1 to 50 focus steps per frame.") }
        }
        guard position(of: frameCount - 1) + abs(approach) <= 5000 else { throw CameraError.invalidPlan("This series needs too many focus moves. Use fewer frames or a larger step size.") }
        guard settle >= .zero else { throw CameraError.invalidPlan("The settle time must not be negative.") }
    }
}

/// Photos at regular times: time-lapse, star trails, or a single long exposure.
public struct IntervalPlan: Equatable, Sendable {
    public var frameCount: Int
    public var interval: Duration
    /// The interval is the pause after each photo, instead of the time from one start to the next.
    public var isPause: Bool
    public var exposure: Exposure
    /// Set for the whole series and put back afterwards.
    public var shutterSpeed: String?
    /// Time until the first photo, so that the tripod can settle.
    public var delay: Duration
    public var focus: FocusRule

    /// When the camera may focus by itself.
    public enum FocusRule: Equatable, Sendable {
        case each, first
        /// In the dark, autofocus finds nothing, and some cameras then take no photo at all.
        case never
    }

    public init(frameCount: Int = 100, interval: Duration = .seconds(5), isPause: Bool = false, exposure: Exposure = .standard, shutterSpeed: String? = nil,
                delay: Duration = .zero, focus: FocusRule = .each) {
        self.frameCount = frameCount
        self.interval = interval
        self.isPause = isPause
        self.exposure = exposure
        self.shutterSpeed = shutterSpeed
        self.delay = delay
        self.focus = focus
    }

    public func validate() throws {
        guard (1...99_999).contains(frameCount) else { throw CameraError.invalidPlan("Use 1 to 99,999 frames.") }
        guard interval > .zero || (isPause && interval == .zero) else { throw CameraError.invalidPlan("The interval must be greater than zero.") }
        guard delay >= .zero else { throw CameraError.invalidPlan("The start delay must not be negative.") }
        if case .bulb(let duration) = exposure {
            guard duration >= .milliseconds(500), duration <= .seconds(3 * 3600) else { throw CameraError.invalidPlan("Use an exposure between half a second and three hours.") }
        }
    }
}

/// Exposure series around the current value. In manual exposure it changes the shutter speed, otherwise the exposure compensation.
public struct BracketPlan: Equatable, Sendable {
    public static let frameCounts = [3, 5, 7, 9, 11, 13, 15]
    public var frameCount: Int
    /// Distance between two frames in thirds of a stop.
    public var thirds: Int

    public struct Frame: Equatable, Sendable {
        public let key: SettingKey
        public let value: String
        /// Difference to the middle frame in stops.
        public let stops: Double
    }

    public init(frameCount: Int = 3, thirds: Int = 3) {
        self.frameCount = frameCount
        self.thirds = thirds
    }

    public func validate() throws {
        guard Self.frameCounts.contains(frameCount) else { throw CameraError.invalidPlan("Use an odd number of 3 to 15 frames.") }
        guard (1...9).contains(thirds) else { throw CameraError.invalidPlan("Use a step of a third to three stops.") }
    }

    /// Frames in shooting order, from dark to bright.
    public func frames(for settings: [CameraSetting]) throws -> [Frame] {
        try validate()
        func setting(_ key: SettingKey) -> CameraSetting? { settings.first { $0.key == key } }
        guard !settings.isBulb else { throw CameraError.invalidPlan("Exposure bracketing does not work in BULB mode. Choose M, Av, Tv or P on the camera.") }
        let mode = (setting(.exposureMode) ?? setting(.modeDial))?.value.lowercased()
        guard ExposureMode(mode) != .automatic else { throw CameraError.invalidPlan("In A+ the camera chooses the exposure by itself, so there is nothing to bracket. Choose M, Av, Tv, P or Fv.") }
        // In the automatic modes, the camera would even out another shutter speed with the aperture.
        if let mode, ["p", "tv", "av", "fv"].contains(mode) {
            guard let compensation = setting(.exposureCompensation), !compensation.isReadOnly, let middle = Double(compensation.value) else {
                throw CameraError.invalidPlan("The camera does not offer exposure compensation in this mode. Use manual exposure (M).")
            }
            do { return try frames(compensation, middle: middle, stops: { Double($0) }, limit: "exposure compensation") } catch CameraError.invalidPlan {
                // The usual reason why a bracket does not work in P, Tv or Av: exposure compensation only reaches so far.
                let reach = compensation.choices.compactMap(Double.init).map(abs).max() ?? 0, step = Double(thirds) / 3
                let most = Self.frameCounts.last { Double($0 - 1) * step / 2 <= reach - abs(middle) + 0.01 }
                throw CameraError.invalidPlan("In \(mode == "fv" ? "Fv" : mode == "av" ? "Av" : mode == "tv" ? "Tv" : "P"), the bracket uses exposure compensation, which reaches ±\(Self.format(reach)) EV on this camera"
                    + (abs(middle) > 0.01 ? " and is already at \(Self.format(middle)) EV" : "") + ". "
                    + (most.map { "With steps of \(Self.format(step)) EV, that is enough for \($0) photos. " } ?? "That is not enough for this step. ")
                    + "Use fewer photos or a smaller step, or set the camera to M, where the bracket changes the shutter speed.")
            }
        }
        guard let shutter = setting(.shutterSpeed), !shutter.isReadOnly, let middle = ShutterSpeed.seconds(shutter.value) else {
            throw CameraError.invalidPlan("Set the camera to manual exposure with a fixed shutter speed first.")
        }
        guard setting(.iso)?.value.lowercased() != "auto" else { throw CameraError.invalidPlan("Choose a fixed ISO first. With Auto ISO, the camera evens out the differences between the frames.") }
        return try frames(shutter, middle: log2(middle), stops: { ShutterSpeed.seconds($0).map(log2) }, limit: "shutter speeds")
    }

    private static func format(_ stops: Double) -> String { stops.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) }

    private func frames(_ setting: CameraSetting, middle: Double, stops: (String) -> Double?, limit: String) throws -> [Frame] {
        let choices = setting.choices.compactMap { choice in stops(choice).map { (value: choice, stops: $0) } }
        return try (0..<frameCount).map { index in
            let distance = Double((index - frameCount / 2) * thirds) / 3
            if distance == 0 { return Frame(key: setting.key, value: setting.value, stops: 0) }
            // Cameras round their values, so 1/60 counts as one stop more than 1/125.
            guard let best = choices.min(by: { abs($0.stops - middle - distance) < abs($1.stops - middle - distance) }), abs(best.stops - middle - distance) <= 0.2 else {
                throw CameraError.invalidPlan("The bracket goes beyond the \(limit) of the camera. Use fewer frames or a smaller step.")
            }
            return Frame(key: setting.key, value: best.value, stops: distance)
        }
    }
}

public struct SequenceProgress: Equatable, Sendable {
    public let completed: Int
    public let total: Int
    public let last: CaptureResult
    /// What an exposure bracket changed for this frame.
    public var change: BracketPlan.Frame?
}

/// What a sequence is doing between two photos, for a countdown.
public enum SequencePhase: Equatable, Sendable {
    case exposing(from: Date, until: Date)
    case waiting(until: Date)
    case working
}

/// Lets the user stop the focus from returning after a sequence has been cancelled.
public final class SequenceControl: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    public init() {}
    public func skipReturn() { state.withLock { $0 = true } }
    var skipsReturn: Bool { state.withLock { $0 } }
    /// The focus has not been returned completely.
    public var wasSkipped: Bool { skipsReturn }
}

/// All photos of a series were taken, but putting back what the series changed did not work, for example because the camera kept writing.
public struct UnfinishedCleanUp: Error, Sendable {
    public let results: [CaptureResult]
    /// What could not be done, for example “put the shutter speed back to 1/125”.
    public let task: String
    public let reason: String
}

/// A focus series that the camera takes by itself with one press of the release: from where the focus is towards infinity.
public struct CameraStackPlan: Equatable, Sendable {
    public var frameCount: Int
    /// Canon's focus increment, from 1 (narrow) to 10 (wide). The camera adjusts it to the aperture.
    public var increment: Int
    /// Without a new photo for this long, the series is over. The camera ends early at the far end of the focus.
    public var silence: Duration
    /// Focus bracketing was switched on in the camera already, so it stays on and as it is.
    public var isSetOnCamera: Bool

    public init(frameCount: Int, increment: Int, silence: Duration = .seconds(6), isSetOnCamera: Bool = false) {
        self.frameCount = frameCount
        self.increment = increment
        self.silence = silence
        self.isSetOnCamera = isSetOnCamera
    }

    public static let frameCounts = 2...999, increments = 1...10

    public func validate() throws {
        guard Self.frameCounts.contains(frameCount) else { throw CameraError.invalidPlan("The camera takes from 2 to 999 photos in a focus bracket.") }
        guard Self.increments.contains(increment) else { throw CameraError.invalidPlan("The focus increment of the camera goes from 1 to 10.") }
    }
}

public enum SequenceRunner {
    /// This many failed photos in a row end an interval sequence.
    static let toleratedFailures = 3
    /// After many photos in a row, a camera may need a while to write them to its card, and refuses commands until then.
    @TaskLocal public static var patience = Duration.seconds(90)
    /// Shorter waits are not worth a countdown.
    private static let announcedWait = Duration.seconds(1)

    public typealias ProgressHandler = @Sendable (SequenceProgress) async -> Void
    public typealias PhaseHandler = @Sendable (SequencePhase) async -> Void

    /// Drives focus back even after cancellation or an error. The return is approximate,
    /// because focus drive is relative and lenses have backlash.
    public static func run(_ plan: FocusStackPlan, on camera: any CameraBackend, control: SequenceControl = SequenceControl(),
                           progress: ProgressHandler = { _ in }) async throws -> [CaptureResult] {
        try plan.validate()
        var results: [CaptureResult] = []
        /// Distance from where the focus was, in the direction of the series.
        var position = 0
        var failure: (any Error)?
        func drive(_ count: Int) async throws {
            for _ in 0..<abs(count) {
                try Task.checkCancellation()
                // A busy camera refuses the move, so asking again cannot move twice.
                try await patiently { try await camera.driveFocus(count > 0 ? plan.direction : plan.direction.reversed, plan.stepSize) }
                position += count.signum()
            }
        }
        do {
            if plan.approach != 0 {
                try await drive(-plan.approach)
                try await Task.sleep(for: plan.settle)
            }
            for index in 0..<plan.frameCount {
                try Task.checkCancellation()
                // Never sent twice: a busy reply could come after the shutter has fired. The focus move before waits for the camera instead.
                let result = try await camera.capture(.lockedFocus)
                results.append(result)
                await progress(SequenceProgress(completed: index + 1, total: plan.frameCount, last: result))
                guard index < plan.frameCount - 1 else { break }
                try await drive(plan.position(of: index + 1) - plan.position(of: index))
                try await Task.sleep(for: plan.settle)
            }
        } catch {
            failure = error
        }
        let way = plan.returnToStart ? position : 0
        return try await finish(results, failure: failure, task: "drive the focus back to where it was") {
            do {
                for _ in 0..<abs(way) where !control.skipsReturn { try await patiently { try await camera.driveFocus(way > 0 ? plan.direction.reversed : plan.direction, plan.stepSize) } }
            } catch {
                // If the series failed too, only its error is reported. The focus is somewhere on the way all the same.
                control.skipReturn()
                throw error
            }
        }
    }

    /// The camera does the work: it is set up, gets one release, and then only tells which photos it has saved.
    /// Once it has begun, it cannot be stopped over USB, so a cancelled task still collects what comes.
    public static func run(_ plan: CameraStackPlan, on camera: any CameraBackend, progress: @escaping ProgressHandler = { _ in }) async throws -> [CaptureResult] {
        try plan.validate()
        try Task.checkCancellation()
        if plan.isSetOnCamera { return try await Task { try await collect(plan, camera, progress) }.value }
        var results: [CaptureResult] = [], failure: (any Error)?
        do {
            for (key, value) in [(SettingKey.focusBracketingShots, "\(plan.frameCount)"), (.focusBracketingIncrement, "\(plan.increment)"), (.focusBracketing, "On")] {
                var confirmed = try await camera.set(key, to: value).value
                // Some cameras confirm a change only after a while.
                for _ in 0..<6 where confirmed != value {
                    try await Task.sleep(for: .milliseconds(500))
                    confirmed = try await camera.settings().first { $0.key == key }?.value ?? confirmed
                }
                guard confirmed == value else { throw CameraError.deviceFailure("The camera did not take its focus bracketing setting (\(key.rawValue): \(value)). Check that the lens is on AF and that the shutter mode and the drive mode allow focus bracketing.") }
            }
            try Task.checkCancellation()
            results = try await Task { try await collect(plan, camera, progress) }.value
        } catch { failure = error }
        return try await finish(results, failure: failure, task: "switch focus bracketing in the camera off again") {
            // Otherwise the next single photo would become a series.
            try await patiently { _ = try await camera.set(.focusBracketing, to: "Off") }
        }
    }

    private static func collect(_ plan: CameraStackPlan, _ camera: any CameraBackend, _ progress: ProgressHandler) async throws -> [CaptureResult] {
        var results = [try await camera.capture(.standard)], last = ContinuousClock.now
        // The number may have been changed at the camera a moment ago. Whatever it takes is kept, also if that is more than planned.
        func report(_ file: CaptureResult) async { await progress(SequenceProgress(completed: results.count, total: max(plan.frameCount, results.count), last: file)) }
        await report(results[0])
        while true {
            // A Mac that was busy or asleep has not listened, which is no silence. So the camera is asked once more before the series is over.
            let isLast = ContinuousClock.now - last >= (results.count >= plan.frameCount ? min(plan.silence, .milliseconds(1500)) : plan.silence)
            let files = try await camera.newFiles(within: .milliseconds(250))
            guard !files.isEmpty else {
                if isLast { break }
                continue
            }
            last = .now
            for file in files {
                // RAW and JPEG of one photo have the same name.
                if let index = results.firstIndex(where: { $0.files.first?.stem == file.stem }) {
                    results[index] = CaptureResult(files: results[index].files + [file], date: results[index].date)
                    await report(CaptureResult(files: [file], date: results[index].date))
                } else {
                    results.append(CaptureResult(files: [file], date: Date()))
                    await report(results[results.count - 1])
                }
            }
        }
        return results
    }

    /// Start times follow a fixed grid, so shutter delays do not add up. Times that have passed are skipped
    /// instead of being made up for in a burst, and a single failed photo does not end the sequence.
    /// `adjust` is asked after each photo whether the exposure should change for the next one, for example at sunset.
    public static func run(_ plan: IntervalPlan, on camera: any CameraBackend,
                           progress: ProgressHandler = { _ in }, phase: PhaseHandler = { _ in },
                           adjust: (@Sendable (any CameraBackend) async -> ExposureRamp.Change?)? = nil) async throws -> [CaptureResult] {
        try plan.validate()
        var original: CameraSetting?
        if let speed = plan.shutterSpeed {
            original = try await camera.settings().first { $0.key == .shutterSpeed }
            guard original != nil else { throw CameraError.unsupported("shutter speed") }
            if original?.value == speed { original = nil }
        }
        let clock = ContinuousClock()
        func wait(until time: ContinuousClock.Instant) async throws {
            let left = time - clock.now
            if left >= announcedWait { await phase(.waiting(until: Date(timeIntervalSinceNow: left / .seconds(1)))) }
            try await clock.sleep(until: time)
        }
        let start = clock.now + plan.delay
        var results: [CaptureResult] = [], next = start, failures = 0, failure: (any Error)?
        do {
            if let speed = plan.shutterSpeed, original != nil, try await camera.set(.shutterSpeed, to: speed).value != speed {
                throw CameraError.deviceFailure("The camera did not accept the shutter speed \(speed).")
            }
            for index in 0..<plan.frameCount {
                try await wait(until: next)
                if case .bulb(let duration) = plan.exposure { await phase(.exposing(from: .now, until: Date(timeIntervalSinceNow: duration / .seconds(1)))) } else { await phase(.working) }
                do {
                    let keepsFocus = plan.exposure == .standard && (plan.focus == .never || plan.focus == .first && !results.isEmpty)
                    let result = try await camera.capture(keepsFocus ? .keepingFocus : plan.exposure)
                    failures = 0
                    results.append(result)
                    await progress(SequenceProgress(completed: index + 1, total: plan.frameCount, last: result))
                    // A value that the camera does not take only means that the light is followed a little later.
                    if let adjust, index < plan.frameCount - 1, let change = await adjust(camera) { _ = try? await camera.set(change.key, to: change.value) }
                } catch let error as CameraError where error == .busy || error.isDeviceFailure {
                    // One missed photo does not end a time-lapse.
                    try Task.checkCancellation()
                    failures += 1
                    if failures >= toleratedFailures || plan.frameCount == 1 { throw error }
                }
                if plan.isPause {
                    next = clock.now + plan.interval
                } else {
                    let passed = Int(((clock.now - start) / plan.interval).rounded(.down))
                    next = start.advanced(by: plan.interval * (passed + 1))
                }
            }
        } catch {
            failure = error
        }
        return try await finish(results, failure: failure, task: "put the shutter speed back to \(original?.value ?? "")") { [original] in if let original { _ = try await patiently { try await camera.set(.shutterSpeed, to: original.value) } } }
    }

    /// Restores the original exposure even after cancellation or an error.
    public static func run(_ plan: BracketPlan, on camera: any CameraBackend,
                           progress: ProgressHandler = { _ in }) async throws -> [CaptureResult] {
        let frames = try plan.frames(for: try await camera.settings()), middle = frames[frames.count / 2]
        var results: [CaptureResult] = []
        var failure: (any Error)?
        do {
            for (index, frame) in frames.enumerated() {
                try Task.checkCancellation()
                guard try await patiently({ try await camera.set(frame.key, to: frame.value) }).value == frame.value else {
                    throw CameraError.deviceFailure("The camera did not accept the exposure \(frame.value).")
                }
                // Only the first frame may focus. Frames with different focus cannot be merged.
                // Setting the exposure first waits for a busy camera. The capture itself is never sent twice, because a busy reply could come after the shutter has fired.
                let result = try await camera.capture(index == 0 ? .standard : .keepingFocus)
                results.append(result)
                await progress(SequenceProgress(completed: index + 1, total: frames.count, last: result, change: frame))
            }
        } catch {
            failure = error
        }
        return try await finish(results, failure: failure, task: "put the \(middle.key == .shutterSpeed ? "shutter speed" : "exposure compensation") back to \(middle.value)") {
            _ = try await patiently { try await camera.set(middle.key, to: middle.value) }
        }
    }

    /// Asks again while the camera is busy, but not longer than `patience`. Cancelling ends the wait.
    static func patiently<Value>(_ action: () async throws -> Value) async throws -> Value {
        let end = ContinuousClock.now + patience
        while true {
            do { return try await action() } catch CameraError.busy where ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Runs the clean-up in a separate task, so cancelling the sequence does not cancel it too.
    /// If the series itself was complete, a failed clean-up does not make it a failed series.
    private static func finish(_ results: [CaptureResult], failure: (any Error)?, task: String,
                               cleanUp: @escaping @Sendable () async throws -> Void) async throws -> [CaptureResult] {
        do { try await Task { try await cleanUp() }.value } catch {
            if let failure { throw failure }
            // A lost camera is no busy camera, and the app has to know.
            if let camera = error as? CameraError, camera.isConnectionLost || camera == .notConnected { throw error }
            throw UnfinishedCleanUp(results: results, task: task, reason: error.localizedDescription)
        }
        if let failure { throw failure }
        return results
    }
}
