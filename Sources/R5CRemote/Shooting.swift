import CameraCore
import Foundation
import Merging
import Observation

/// Choices for everything that takes more than one photo. Remembered between launches.
struct ShootingPlan: Codable, Equatable {
    /// Drive mode for bursts, empty for the one set on the camera.
    var burstMode = ""

    var bracketFrames = 3
    var bracketThirds = 6
    var mergesExposures = false
    var savesLight = false

    var focusFrames = 10
    var focusesNear = false
    var focusStep = "small"
    var focusMoves = 1
    var settleSeconds = 0.5
    var returnsFocus = true
    var mergesFocus = false
    /// The camera moves the focus and takes the photos by itself, if it can.
    var stacksInCamera = false
    var focusIncrement = 4

    var seriesFrames = 100
    var intervalSeconds = 5.0
    var delaySeconds = 2.0
    var usesLongExposure = false
    var exposureSeconds = 60.0
    var pauseSeconds = 1.0
    var drawsTrails = false

    /// A movie from photos, made automatically after each kind of series.
    var burstMovie = false
    var bracketMovie = false
    var focusMovie = false
    var intervalMovie = false
    var movie = MovieSettings()

    var bracket: BracketPlan { BracketPlan(frameCount: bracketFrames, thirds: bracketThirds) }
    var stepSize: FocusStepSize { FocusStepSize(rawValue: focusStep) ?? .small }

    static func stopsLabel(_ thirds: Int) -> String {
        let whole = thirds / 3, part = ["", "⅓", "⅔"][thirds % 3]
        return (whole == 0 ? part : "\(whole)\(part)") + " EV"
    }

    init() {}

    /// Earlier versions saved fewer values, and one choice for the result of an interval series.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self), old = try decoder.container(keyedBy: Old.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ standard: Value) -> Value { (try? values.decodeIfPresent(Value.self, forKey: key)) ?? standard }
        burstMode = read(.burstMode, burstMode)
        (bracketFrames, bracketThirds, mergesExposures, savesLight) = (read(.bracketFrames, bracketFrames), read(.bracketThirds, bracketThirds), read(.mergesExposures, mergesExposures), read(.savesLight, savesLight))
        (focusFrames, focusesNear, focusStep, focusMoves) = (read(.focusFrames, focusFrames), read(.focusesNear, focusesNear), read(.focusStep, focusStep), read(.focusMoves, focusMoves))
        (stacksInCamera, focusIncrement) = (read(.stacksInCamera, stacksInCamera), min(10, max(1, read(.focusIncrement, focusIncrement))))
        (settleSeconds, returnsFocus, mergesFocus) = (read(.settleSeconds, settleSeconds), read(.returnsFocus, returnsFocus), read(.mergesFocus, mergesFocus))
        (seriesFrames, intervalSeconds, delaySeconds) = (read(.seriesFrames, seriesFrames), read(.intervalSeconds, intervalSeconds), read(.delaySeconds, delaySeconds))
        (usesLongExposure, exposureSeconds, pauseSeconds) = (read(.usesLongExposure, usesLongExposure), read(.exposureSeconds, exposureSeconds), read(.pauseSeconds, pauseSeconds))
        (burstMovie, bracketMovie, focusMovie) = (read(.burstMovie, burstMovie), read(.bracketMovie, bracketMovie), read(.focusMovie, focusMovie))
        let result = try? old.decodeIfPresent(String.self, forKey: .result)
        drawsTrails = read(.drawsTrails, result == "Star trails")
        intervalMovie = read(.intervalMovie, result == "Time-lapse movie")
        movie = read(.movie, MovieSettings(framesPerSecond: (try? old.decodeIfPresent(Int.self, forKey: .movieRate)) ?? 25))
    }

    private enum Old: String, CodingKey { case result, movieRate }
}

/// Near and far end of a focus range. Canon only offers relative moves, so positions are counted in moves of one step size.
struct FocusMarks: Equatable {
    /// Moves toward infinity since the count began.
    var position = 0
    var near: Int?
    var far: Int?

    /// First and last position from near to far, whichever button was used for which end.
    var range: ClosedRange<Int>? {
        guard let near, let far, near != far else { return nil }
        return min(near, far)...max(near, far)
    }
}

/// Merges series one after another in the background, so you can keep shooting.
@MainActor
@Observable
final class MergeQueue {
    struct Job {
        let title: String
        let photos: [URL]
        /// Gets the progress from 0 to 1.
        let work: @Sendable (@escaping @Sendable (Double) -> Void) async throws -> Void
        let finish: @MainActor (Result<Void, any Error>) -> Void
    }

    private(set) var title: String?
    private(set) var progress = 0.0
    private(set) var waiting = 0
    /// Also while a job waits for its turn, so nobody quits or deletes in between.
    var isBusy: Bool { title != nil || waiting > 0 }
    /// Photos that are still needed.
    var photosInUse: Set<URL> { Set(jobs.flatMap(\.photos) + inWork) }
    @ObservationIgnored private var inWork: [URL] = []
    @ObservationIgnored private var jobs: [Job] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func add(_ job: Job) {
        jobs.append(job)
        waiting = jobs.count
        if task == nil { task = Task { await run() } }
    }

    /// Stops the current job. The next one starts right after it.
    func cancel() { current?.cancel() }

    func cancelAll() async {
        jobs = []
        current?.cancel()
        await task?.value
    }

    /// Waits until everything is done.
    func finish() async { await task?.value }

    @ObservationIgnored private var current: Task<Void, any Error>?

    private func run() async {
        while !jobs.isEmpty {
            let job = jobs.removeFirst()
            waiting = jobs.count
            title = job.title
            progress = 0
            inWork = job.photos
            let work = Task.detached(priority: .userInitiated) { [weak self] in
                try await job.work { value in Task { @MainActor in self?.progress = value } }
            }
            current = work
            let result = await work.result
            inWork = []
            current = nil
            // Over before it is reported, so that the Mac may sleep after the last one.
            title = nil
            job.finish(result)
        }
        task = nil
    }
}
