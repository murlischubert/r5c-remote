import AppKit
import CameraCore
import Merging
import Monitoring

/// The light of a running time-lapse.
@MainActor
final class RampControl {
    var exposure: ExposureRamp
    /// The exposure of each photo, in stops.
    var taken: [UUID: Double] = [:]
    var measured: Set<UUID> = []

    init(_ exposure: ExposureRamp) { self.exposure = exposure }
}

/// What the overlay shows.
enum OverlaySource: Equatable {
    case lastPhoto
    case file(URL)
}

// MARK: - Choosing a workflow

extension AppModel {
    /// Puts everything on the screen that this job needs. The camera is never connected by itself, only the simulator changes sides.
    func begin(_ new: Workflow) {
        keepChoices()
        // The job of the last time is known after a start, but nothing has been set up for it yet.
        let last = workflow, old = hasBegun ? workflow : nil
        hasBegun = true
        // What was set before there were workflows belongs to the page with all tools, and is the starting point for the others.
        // Version 0.8.0 did not keep it, but gave it to jobs that change nothing in it.
        if workflowSettings.plans[Workflow.everything.rawValue] == nil {
            let unchanged: [Workflow] = [.studio, .action, .film, .liveMovie, .scene, .interview, .slowMotion, .event, .monitor, .review]
            workflowSettings.plans[Workflow.everything.rawValue] = unchanged.compactMap { workflowSettings.plans[$0.rawValue] }.first ?? plan
        }
        workflow = new
        store(new, "workflow")
        session.opensPhotosForJob = new == .studio
        showsHome = false
        // The same job again goes on where it was left.
        if new != old {
            finishedSteps = []
            jobStart = Date()
            (hasFocused, focusesNext) = (false, false)
        }
        apply(workflowSettings.layouts[new.rawValue] ?? new.layout)
        let isFirst = workflowSettings.plans[new.rawValue] == nil
        plan = workflowSettings.plans[new.rawValue] ?? workflowSettings.plans[Workflow.everything.rawValue] ?? plan
        if isFirst { prepare(new) }
        // Macro of version 0.8.0 without a camera: the number was never worked out, and nobody has typed one since.
        if new == .macro, workflowSettings.plannedFrames == nil { workflowSettings.plannedFrames = plan.focusFrames }
        keepSpeed(of: last, for: new)
        enter(new, from: old)
        if isIdle, !isRecording, !isRecordingOnMac, isSimulated, let side = new.mode, side != mode { select(connection: side == .photo ? .simulatedPhoto : .simulatedVideo) }
        openStep = new.steps.first { state(of: $0) != .done } ?? new.steps.first
        // A step that is about to be done by the connection that is just being made.
        if openStep == .connect, connection != .none, connection.mode == new.mode { openStep = new.steps.dropFirst().first }
        tool = new.tools[0]
        updateActivity()
    }

    /// Every job has its own speed. That of slow motion would give all other clips a wrong shutter angle.
    private func keepSpeed(of last: Workflow?, for new: Workflow) {
        guard new != last else { return }
        if let last, last.mode != .photo { (workflowSettings.captureRates[last.rawValue], workflowSettings.specials[last.rawValue]) = (project.captureRate ?? 0, project.special ?? .normal) }
        guard new.mode != .photo else { return }
        let special = workflowSettings.specials[new.rawValue].flatMap { $0 == .normal ? nil : $0 }
        // Version 0.8.0 left the speed of Slow Motion in the project, if a job for photos came after it.
        let rate = workflowSettings.captureRates[new.rawValue] ?? (new == .slowMotion && last?.mode == .photo ? project.captureRate : nil)
        var next = project
        (next.captureRate, next.special, next.blocked) = (special == nil ? rate.flatMap { $0 == 0 ? nil : $0 } : nil, special, nil)
        next.fitCaptureRate()
        // This job is about the special modes, so it never begins with the normal one.
        if new == .slowMotion, next.pace == nil { next.choose(.slow) }
        project = next
    }

    /// Everything that belongs to the job but is not saved with it.
    func enter(_ new: Workflow, from old: Workflow?) {
        // Ordinary photos must not be taken for film, wherever it was switched on.
        if new != old || new == .film { film.settings.isOn = new == .film }
        if new != old {
            if old == .stopMotion {
                // A look at another job does not end the movie.
                restingAnimation = animation
                (animation, showsOverlay) = (nil, false)
            }
            if new == .stopMotion {
                if let restingAnimation, session.series[restingAnimation] != nil { animation = restingAnimation }
                restingAnimation = nil
                (overlaySource, showsOverlay) = (.lastPhoto, true)
                refreshOverlay()
            }
            // Without a connection, nothing else says what a capture card delivers. The jobs for both sides keep what was chosen for them.
            if let old, old.mode == nil { workflowSettings.signals[old.rawValue] = options.space.rawValue + "|" + options.curve.rawValue }
            if new.mode == nil, mode == nil, let signal = workflowSettings.signals[new.rawValue].flatMap(Self.signal) { take(signal: signal) }
        }
        if new.mode != nil { followCurve() }
        followPlan()
    }

    private static func signal(_ text: String) -> ShootProject.Picture? {
        let parts = text.split(separator: "|").map(String.init)
        guard parts.count == 2, let space = SignalSpace(rawValue: parts[0]), let curve = SignalCurve(rawValue: parts[1]) else { return nil }
        return .init(curve: curve, space: space)
    }

    func goHome() {
        keepChoices()
        pausePlayback()
        showsHome = true
    }

    /// Everybody finds a job as they left it, also after quitting.
    func keepChoices() {
        guard let workflow else { return }
        if workflowSettings.plans[workflow.rawValue] != plan { workflowSettings.plans[workflow.rawValue] = plan }
        guard !showsHome else { return }
        let shown = (isPictureOnly ? hiddenLayout : nil) ?? (showsTools, showsFilmstrip, showsScopes)
        let layout = WorkflowLayout(showsScopes: shown.scopes, showsFilmstrip: shown.filmstrip, zebra: options.zebra, zebraBand: options.zebraBand, peaking: options.peaking, falseColor: options.falseColor,
                                    workspace: workspace, showsTools: shown.tools)
        if workflowSettings.layouts[workflow.rawValue] != layout { workflowSettings.layouts[workflow.rawValue] = layout }
    }

    private func apply(_ layout: WorkflowLayout) {
        hiddenLayout = nil
        (showsScopes, showsFilmstrip, workspace, showsTools) = (layout.showsScopes, layout.showsFilmstrip, layout.workspace, layout.showsTools)
        var new = options
        (new.zebra, new.zebraBand, new.peaking, new.falseColor) = (layout.zebra, layout.zebraBand, layout.peaking, layout.falseColor)
        if options != new { options = new }
    }

    /// Choices that belong to the result of the job. Only the first time, afterwards everybody has made their own.
    private func prepare(_ workflow: Workflow) {
        switch workflow {
        case .macro:
            plan.mergesFocus = true
            // From here on, the number follows the subject, until somebody types another one.
            workflowSettings.plannedFrames = plan.focusFrames
        case .hdr:
            plan.mergesExposures = true
            (plan.bracketFrames, plan.bracketThirds) = (max(3, plan.bracketFrames), max(3, plan.bracketThirds))
        case .night: planNight(isNew: true)
        case .timeLapse:
            (plan.usesLongExposure, plan.drawsTrails, plan.intervalMovie, plan.movie.evensLight) = (false, false, true, true)
            planTimeLapse()
        case .stopMotion: (plan.movie.framesPerSecond, plan.movie.evensLight) = (12, true)
        case .interview: options.zebraBandLevel = skinLevel
        default: break
        }
    }

    /// Where the chosen skin belongs in the signal.
    var skinLevel: Double { workflowSettings.skin.level(in: options.curve) }

    // MARK: - Guide

    /// Where the job stands. Only what the app can see counts as done by itself.
    func state(of step: GuideStep) -> GuideStep.State {
        switch step {
        case .connect:
            guard info != nil, workflow?.mode == nil || workflow?.mode == mode else { return .open }
            return .done
        case .picture: return isLive ? .done : .open
        case .folder: return session.groups.isEmpty ? .open : .done
        case .settings:
            let checks = checks, differing = checks.count { $0.state == .differs }
            guard info != nil, !checks.isEmpty else { return finishedSteps.contains(step) ? .done : .open }
            if differing > 0 { return .attention(differing) }
            // In VIDEO (Cinema) the suggestions follow the project, so they only count once that is right.
            return workflow?.mode == .video && !finishedSteps.contains(.plan) ? .open : .done
        case .body: return bodySteps.allSatisfy(project.done.contains) ? .done : .open
        case .plan where workflow == .macro: return (stacksInCamera ? cameraStackProblem == nil : focusMarks.range != nil) ? .done : .open
        case .shoot: return !isSequenceRunning && !isRecording && (finishedSteps.contains(step) || hasWorked) ? .done : .open
        default: return finishedSteps.contains(step) ? .done : .open
        }
    }

    /// Something was taken for this job.
    private var hasWorked: Bool {
        if workflow?.mode == .video { return takes.takes.first.map { $0.start >= jobStart && ($0.end != nil || $0.presses != nil) } ?? false }
        return workflow?.mode == .photo && workflow != .liveMovie && session.items.contains { !$0.isFromDisk && $0.kind == .photo && $0.date >= jobStart }
    }

    /// Opens the step after this one.
    func finish(_ step: GuideStep) {
        finishedSteps.insert(step)
        guard let steps = workflow?.steps, let index = steps.firstIndex(of: step) else { return }
        openStep = index + 1 < steps.count ? steps[index + 1] : nil
    }

    /// Steps back and forth from the menu bar.
    func moveStep(_ offset: Int) {
        guard let steps = workflow?.steps, !steps.isEmpty else { return }
        let index = openStep.flatMap(steps.firstIndex) ?? (offset > 0 ? -1 : steps.count)
        openStep = steps[min(steps.count - 1, max(0, index + offset))]
        tool = .guide
        showsTools = true
    }

    /// What has to be set in the menus of the camera for this job.
    var bodySteps: [BodyStep] {
        let speed: [BodyStep] = project.recordingMode == .normal && modeOnCamera.map { $0 == .normal } ?? true ? [] : [.speed]
        return switch workflow {
        case .scene: [.format] + speed + [.picture, .power, .timecode, .metadata, .audio]
        case .interview: [.format] + speed + [.picture, .power, .relay, .audio, .timecode]
        case .slowMotion: [.format, .speed, .picture, .power] + ([.pre, .continuous].contains(project.pace) ? [.relay, .audio, .timecode] : [.relay, .timecode])
        case .event: [.format] + speed + [.picture, .power, .relay, .hdmi, .audio, .timecode]
        default: BodyStep.allCases.filter { $0 != .speed || !speed.isEmpty }
        }
    }

    /// The recording mode as the camera reports it, `nil` if it says nothing.
    var modeOnCamera: RecordingMode? { info?.mode == .video ? cameraStatus.flatMap { RecordingMode.reported($0.recordingText) } : nil }

    /// The camera is in another recording mode than the project, so the next clip would not be what somebody expects.
    var modeMismatch: String? {
        guard let real = modeOnCamera, !project.recordingMode.fits(real), !isRecording else { return nil }
        return "The camera is set to \(real.rawValue). For \(project.recordingMode.rawValue), change Recording Mode in its menu Recording/Media Setup."
    }

    /// Takes over what is set on the camera.
    func useModeOfCamera() { if let real = modeOnCamera { project.choose(real) } }

    /// Suggestions for the settings of the camera.
    var checks: [StudioCheck] { checks(for: workflow) }

    func checks(for workflow: Workflow?) -> [StudioCheck] {
        let all: [StudioCheck] = if let workflow, workflow.mode == .photo {
            info?.mode == .photo ? StudioCheck.photo(for: workflow, workflowSettings, settings: settings, exposure: workflow == .night ? plan.exposureSeconds : nil, longest: workflow == .timeLapse ? longestInterval : nil) : []
        } else { info?.mode == .video ? studioChecks : [] }
        return all.map { $0.state == .differs && workflowSettings.kept[Self.keptKey($0, workflow)] == $0.current ? $0.asKept : $0 }
    }

    /// The camera may be asked for a while, so the list belongs to the job it was clicked in.
    func applyChecks() {
        let job = workflow
        applyAll(done: "All suggestions set") { $0.checks(for: job) }
    }

    /// Leaves a value as it is, until it changes on the camera.
    func keep(_ check: StudioCheck, _ isKept: Bool = true) {
        workflowSettings.kept[Self.keptKey(check, workflow)] = isKept ? check.current : nil
        // The exposure for stars depends on the aperture that is really used.
        followPlan()
    }

    private static func keptKey(_ check: StudioCheck, _ workflow: Workflow?) -> String { "\(workflow?.rawValue ?? "").\(check.kind.rawValue)" }

    // MARK: - Exposure

    /// What the live view says about the exposure in M, and the value that would suit it better.
    struct ExposureHint: Equatable {
        let text: String
        let change: ExposureRamp.Change?
    }

    /// Only where nothing but the light decides: flash cannot be seen beforehand, and the sky at night has to stay dark.
    var exposureHint: ExposureHint? {
        guard [.macro, .hdr, .timeLapse, .stopMotion].contains(workflow) || workflow == .studio && workflowSettings.light == .lamps, mode == .photo, video == .backend, isLive, viewing == .live,
              !isLiveViewUnexposed, ExposureMode(setting(.exposureMode)?.value) == .manual, let luma = scopes?.signal, let reading = ExposureReading(histogram: luma, curve: .rec709), let thirds = reading.thirds else { return nil }
        let isTooBright = thirds < 0, text = isTooBright ? "\((reading.clipped * 100).formatted(.number.precision(.significantDigits(2)).locale(Locale(identifier: "en_US"))))% of the picture is clipped."
            : "The brightest part is \(reading.headroom.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US")))) stops below the upper end."
        guard let shutter = setting(.shutterSpeed), !shutter.isReadOnly, let seconds = ShutterSpeed.seconds(shutter.value) else { return ExposureHint(text: text, change: nil) }
        let longest = workflow == .timeLapse ? longestInterval : 30, wanted = min(longest, seconds * pow(2, Double(thirds) / 3))
        let value = ShutterSpeed.closest(to: wanted, in: shutter.choices.filter { ShutterSpeed.seconds($0).map { $0 <= longest * 1.02 && (isTooBright ? $0 < seconds * 0.95 : $0 > seconds * 1.05) } ?? false })
        return ExposureHint(text: text, change: value.map { .init(key: .shutterSpeed, value: $0) })
    }

    // MARK: - Main button

    /// What the round button does in this workflow.
    var primary: PrimaryAction {
        // Whatever else is on the screen, a running clip needs its button.
        if isRecording { return .clip }
        switch workflow {
        case .monitor, .liveMovie: return .macRecording
        case .review: return .none
        default: break
        }
        if has(.movieRecording) { return .clip }
        guard has(.stillCapture) else { return .none }
        switch workflow {
        case .macro: return .stack
        case .hdr: return .bracket
        case .timeLapse: return .interval
        case .night: return plan.seriesFrames > 1 && workflowSettings.night != .light ? .interval : .longExposure
        case .action: return has(.burst) ? .burst : .photo
        default: return .photo
        }
    }

    /// Why the main button cannot start its series, `nil` if it can.
    var primaryProblem: String? {
        switch primary {
        case .bracket: if case .failure(let error) = bracketFrames { return error.localizedDescription }
        case .stack:
            if stacksInCamera { return cameraStackProblem }
            if pendingMoves > 0 { return "The focus is still moving." }
            return advice(.focusBracket).blocker ?? stackProblem
        case .longExposure: return longExposure == nil ? advice(.longExposure).blocker ?? "The camera does not offer this time." : nil
        case .interval: return advice(.interval).blocker ?? intervalProblem
        default: break
        }
        return nil
    }

    func startPrimary() {
        switch primary {
        case .bracket: startBracket()
        case .stack: startFocusStack()
        case .longExposure: startLongExposure()
        case .interval: startInterval()
        case .photo: capture()
        case .clip: toggleRecording()
        case .macRecording: toggleMacRecording()
        case .burst, .none: break
        }
    }

    /// Below or next to the main button: what is about to happen.
    var primaryCaption: (title: String, detail: String)? {
        switch primary {
        case .bracket: ("HDR bracket", "\(plan.bracketFrames) photos, \(ShootingPlan.stopsLabel(plan.bracketThirds)) apart")
        case .stack: ("Focus stack", "\(plan.focusFrames) photos" + (stacksInCamera ? " by the camera" : focusMarks.range == nil ? "" : ", near to far"))
        case .longExposure: ("Long exposure", Self.length(plan.exposureSeconds))
        case .interval: (workflow == .night ? workflowSettings.night.rawValue : "Time-lapse", "\(plan.seriesFrames) photos in \(Self.length(seriesSeconds))")
        case .photo where workflow == .stopMotion: ("Take frame \(animationFrames + 1)", "")
        case .photo where workflow == .film: ("Scan frame", "")
        // Both buttons are red, so they say where the recording goes.
        case .clip: (project.pace == .frame ? (project.frameCount == 1 ? "Take a frame" : "Take \(project.frameCount) frames") : project.pace.map { "Clip in the camera: \($0.rawValue.lowercased())" } ?? "Clip in the camera", cameraStatus?.slots.first(where: \.isSelected).map { slot in "Card \(slot.name)" + (slot.minutes.map { ", \(Self.duration(Double($0) * 60)) left" } ?? "") } ?? "")
        case .macRecording: ("Recording on this Mac", session.codec.rawValue)
        default: nil
        }
    }

    // MARK: - Series

    func advice(_ kind: SeriesAdvice.Kind) -> SeriesAdvice {
        SeriesAdvice.check(kind, settings: settings, capabilities: info?.capabilities ?? [], bracket: kind == .exposureBracket ? bracketFrames : nil, longExposure: longExposure != nil, usesLongExposure: plan.usesLongExposure)
    }

    var bracketFrames: Result<[BracketPlan.Frame], any Error> { Result { try plan.bracket.frames(for: settings) } }

    var stackProblem: String? {
        do { try focusStack.validate() } catch { return error.localizedDescription }
        return nil
    }

    var intervalProblem: String? {
        if plan.seriesFrames < 1 { return "A series needs at least one photo." }
        if plan.seriesFrames > 99_999 { return "A series can have up to 99,999 photos." }
        if plan.delaySeconds < 0 { return "The start delay cannot be negative." }
        if plan.usesLongExposure { return plan.exposureSeconds < 0.5 ? "A long exposure takes at least half a second." : plan.pauseSeconds < 0 ? "The pause cannot be negative." : nil }
        return plan.intervalSeconds <= 0 ? "The interval has to be longer than nothing." : nil
    }

    /// How long the interval series takes.
    var seriesSeconds: Double {
        let count = Double(max(0, plan.seriesFrames - 1))
        return max(0, plan.delaySeconds + (plan.usesLongExposure ? Double(plan.seriesFrames) * plan.exposureSeconds + count * plan.pauseSeconds : count * plan.intervalSeconds))
    }

    /// What may go wrong during the series, although it can start.
    var seriesWarnings: [String] {
        var warnings: [String] = []
        if let left = setting(SettingKey(rawValue: "availableshots")).flatMap({ Int($0.value) }), left > 0, left < plan.seriesFrames {
            warnings.append("The card has room for about \(left) more photos, and the series needs \(plan.seriesFrames).")
        }
        if let percent = setting(.battery).flatMap({ Int($0.value.prefix { $0.isNumber }) }), seriesSeconds > 3600, percent < 100 {
            warnings.append("The series takes \(Self.length(seriesSeconds)). Use mains power.")
        }
        if !plan.usesLongExposure, let speed = setting(.shutterSpeed).flatMap({ ShutterSpeed.seconds($0.value) }), speed + TimeLapsePlan.savingSeconds > plan.intervalSeconds {
            warnings.append("An exposure of \(Self.length(speed)) leaves too little time in an interval of \(Self.length(plan.intervalSeconds)), so photos would be late.")
        }
        return warnings
    }

    /// An exposure or an interval, short times as on the camera: “1/125 s”, “7.2 s”, “29 min 55 s”.
    static func length(_ seconds: Double) -> String { seconds > 0 && seconds < 0.3 ? "1/\(Int(min(1e9, 1 / seconds).rounded())) s" : duration(seconds) }

    /// How long something takes, for example “0.3 s” or “1 h 12 min”.
    static func duration(_ seconds: Double) -> String {
        guard seconds >= 60 else { return max(0, seconds).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) + " s" }
        let whole = Int(min(seconds, 1e9).rounded()), hours = whole / 3600, minutes = whole / 60 % 60, rest = whole % 60
        if hours > 0 { return minutes == 0 ? "\(hours) h" : "\(hours) h \(minutes) min" }
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }

    /// Takes the plan for the movie over into the series.
    func planTimeLapse() {
        let lapse = workflowSettings.timeLapse
        (plan.seriesFrames, plan.intervalSeconds, plan.movie.framesPerSecond) = (lapse.photos, lapse.interval, lapse.framesPerSecond)
    }

    /// The aperture that stars will be taken with: as wide as the lens opens, because that is what the app suggests, unless somebody keeps another one.
    var starAperture: Double {
        guard let aperture = setting(.aperture) else { return 2.8 }
        let widest = aperture.choices.compactMap(Double.init).min(), current = Double(aperture.value)
        if workflowSettings.kept["\(Workflow.night.rawValue).\(StudioCheck.Kind.aperture.rawValue)"] == aperture.displayValue { return current ?? widest ?? 2.8 }
        return widest ?? current ?? 2.8
    }

    /// The longest exposure at which stars stay points.
    var starSeconds: Double? { StarRule.seconds(focalLength: workflowSettings.focalLength, aperture: starAperture) }

    /// Takes the choice for the night over into the series. `isNew` is another subject, which sets everything. Otherwise only the exposure is worked out again,
    /// because the camera reports changes all the time, and what somebody has set must not go back with each of them.
    func planNight(isNew: Bool = false) {
        let night = workflowSettings.night
        if isNew {
            (plan.usesLongExposure, plan.intervalMovie, plan.drawsTrails) = (true, false, night == .trails)
            (plan.delaySeconds, plan.pauseSeconds) = (max(2, plan.delaySeconds), 1)
            if night != .trails { plan.seriesFrames = 1 }
        }
        let seconds: Double
        switch night {
        case .stars:
            let limit = min(30, starSeconds ?? 10), speeds = setting(.shutterSpeed)?.choices ?? []
            seconds = speeds.compactMap(ShutterSpeed.seconds).filter { $0 <= limit * 1.02 }.max() ?? (limit * 10).rounded(.down) / 10
        case .trails: seconds = 30
        case .light: seconds = max(0.5, min(3600, workflowSettings.filter.seconds(without: workflowSettings.bareSeconds)))
        }
        if plan.exposureSeconds != seconds { plan.exposureSeconds = seconds }
        if workflowSettings.plannedSeconds != seconds { workflowSettings.plannedSeconds = seconds }
        if isNew, night == .trails { planTrails() }
    }

    /// As many photos as fit into the time of the trails.
    func planTrails() {
        let seconds = min(24 * 60, max(1, workflowSettings.trailMinutes)) * 60, one = max(1, plan.exposureSeconds + max(0, plan.pauseSeconds))
        plan.seriesFrames = max(2, Int((seconds / one).rounded(.up)))
    }

    /// How many photos the stack needs, and how many the marked range allows.
    var stackPhotos: (needed: Int, possible: Int)? {
        guard let needed = workflowSettings.macro.photos(aperture: setting(.aperture).flatMap { Double($0.value) } ?? 5.6) else { return nil }
        return (needed, focusMarks.range.map { min(needed, $0.upperBound - $0.lowerBound + 1) } ?? needed)
    }

    /// Works the plan out again after the camera or the subject has changed. Numbers that somebody has typed stay.
    func followPlan() {
        switch workflow {
        case .night where workflowSettings.night == .stars && plan.exposureSeconds == workflowSettings.plannedSeconds && setting(.shutterSpeed) != nil: planNight()
        case .macro:
            guard let photos = stackPhotos?.possible, photos >= 2, workflowSettings.plannedFrames == plan.focusFrames, info != nil else { return }
            if plan.focusFrames != photos { plan.focusFrames = photos }
            if workflowSettings.plannedFrames != photos { workflowSettings.plannedFrames = photos }
        default: break
        }
    }

    /// The longest exposure that fits between two photos of the series as it will really run, also if somebody has typed another interval.
    var longestInterval: Double { max(0.1, plan.intervalSeconds - TimeLapsePlan.savingSeconds) }

    // MARK: - Focus and light during a series

    /// The dark gives autofocus nothing to hold on to. Elsewhere, the first photo may focus.
    var seriesFocus: IntervalPlan.FocusRule {
        guard workflowSettings.keepsFocus else { return .each }
        return workflow == .night && workflowSettings.night != .light ? .never : .first
    }

    /// Frames that belong together are taken without focusing again.
    var photoExposure: Exposure {
        guard workflowSettings.keepsFocus, workflow == .film || workflow == .stopMotion else { return .standard }
        return !focusesNext && (hasFocused || workflow == .stopMotion && animationFrames > 0) ? .keepingFocus : .standard
    }

    /// The exposure follows the light in this time-lapse.
    var followsLight: Bool { workflow == .timeLapse && workflowSettings.timeLapse.followsLight && !plan.usesLongExposure && session.copiesPhotos }

    /// Measures the photos that have arrived since the last call, and says what the next one needs.
    func nextExposure(_ ramp: RampControl, on camera: any CameraBackend) async -> ExposureRamp.Change? {
        guard let current = try? await camera.settings(), isCurrent(camera), let series = runningSeries else { return nil }
        update(current)
        let shots = session.shots(of: series)
        // The photo that was just taken has the exposure that is set now.
        if let latest = shots.last, ramp.taken[latest.id] == nil, let seconds = setting(.shutterSpeed).flatMap({ ShutterSpeed.seconds($0.value) }), let iso = setting(.iso).flatMap({ Double($0.value) }) {
            ramp.taken[latest.id] = ExposureRamp.stops(seconds: seconds, iso: iso)
        }
        var change: ExposureRamp.Change?
        for shot in shots {
            guard let taken = ramp.taken[shot.id], !ramp.measured.contains(shot.id), let url = shot.lead.url else { continue }
            ramp.measured.insert(shot.id)
            guard let brightness = await Task.detached(priority: .userInitiated, operation: { PhotoBrightness.measure(url) }).value else { continue }
            change = ramp.exposure.next(brightness: brightness, taken: taken, settings: settings)
        }
        if let change { status = "The light has changed: next photo with \(setting(change.key)?.format.text(change.value) ?? change.value)\(change.key == .iso ? " ISO" : "")" }
        return change
    }

    // MARK: - Stop motion

    /// New photos belong to the animation while somebody is animating.
    var animationForNewPhotos: PhotoSeries.ID? {
        guard workflow == .stopMotion, mode == .photo, !isSequenceRunning, !isBursting else { return nil }
        if let animation, session.series[animation] != nil { return animation }
        let new = session.begin(.animation)
        animation = new
        return new
    }

    /// Frames so far, without the rejected ones.
    var animationFrames: Int { animation.map { session.shots(of: $0).count { $0.rating >= 0 } } ?? 0 }

    /// Leaves the last frame out of the movie. The photo stays, marked as rejected.
    func rejectLastFrame() {
        guard let animation, let last = session.shots(of: animation).last(where: { $0.rating >= 0 }) else { return }
        rate([last.id], -1)
        status = "Frame rejected. Take it again."
    }

    /// Shows the photos of a series at the speed of the movie, as a preview. Small versions are enough for that, and only the latest ones.
    func playFrames(of series: PhotoSeries.ID) {
        let photos = session.shots(of: series).filter { $0.rating >= 0 && $0.lead.url != nil }.suffix(Self.flipbookLimit).map { (url: $0.lead.url!, turns: $0.lead.turns) }
        guard photos.count >= 2 else { return report(MergeError.tooFew) }
        flipbook?.cancel()
        workspace = .viewer
        status = "Loading \(photos.count) frames"
        let pause = Duration.seconds(1 / Double(max(1, plan.movie.framesPerSecond)))
        flipbook = Task {
            let frames = await Task.detached(priority: .userInitiated) {
                photos.compactMap { photo -> VideoFrame? in
                    guard !Task.isCancelled, let image = PixelFrame.thumbnail(photo.url, maxPixelSize: 1280), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
                    return PixelFrame(image, space: space, turns: photo.turns).flatMap { try? VideoFrame($0) }
                }
            }.value
            guard !Task.isCancelled else { return }
            guard frames.count >= 2 else {
                showLive()
                return report(CameraError.deviceFailure("macOS cannot read the frames of this series, so there is nothing to play."))
            }
            status = "Playing \(frames.count) frames at \(plan.movie.framesPerSecond) fps"
            var next = ContinuousClock.now
            repeat {
                for frame in frames {
                    // Anything else that is shown meanwhile ends the preview.
                    guard !Task.isCancelled, isFlipping(series) else { return }
                    present(still: frame, as: .flipbook(series))
                    next = max(next + pause, .now)
                    guard (try? await Task.sleep(until: next)) != nil else { return }
                }
            } while !Task.isCancelled
        }
        viewing = .flipbook(series)
    }

    private static let flipbookLimit = 150

    private func isFlipping(_ series: PhotoSeries.ID) -> Bool { viewing == .flipbook(series) }

    /// The series that Play is about: the one being animated, or else the marked one.
    var playableSeries: PhotoSeries.ID? { workflow == .stopMotion ? animation : selectedSeries?.id }

    // MARK: - Overlay

    /// Loads the picture that lies over the live view.
    func refreshOverlay() {
        overlayToken += 1
        let token = overlayToken, source: (url: URL, turns: Int)? = switch overlaySource {
        case .file(let url): (url, 0)
        case .lastPhoto:
            (animation.flatMap { id in session.shots(of: id).last { $0.rating >= 0 && $0.lead.url != nil }?.lead } ?? (animation == nil ? session.items.first { $0.kind == .photo && $0.url != nil && $0.rating >= 0 } : nil))
                .flatMap { item in item.url.map { ($0, item.turns) } }
        }
        Task {
            let picture = await Task.detached(priority: .userInitiated) { source.flatMap { PixelFrame.loadOverlay($0.url, maxPixelSize: 2048, turns: $0.turns) } }.value
            guard token == overlayToken else { return }
            if case .file(let url) = overlaySource, picture == nil { report(CameraError.deviceFailure("macOS cannot display “\(url.lastPathComponent)”.")) }
            do {
                renderer.setOverlay(try picture?.makeTexture(device: renderer.device))
                hasOverlay = picture != nil
            } catch { report(error) }
        }
    }

    func chooseOverlay() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Use as Overlay"
        panel.message = "A layout, a logo or an older photo. Transparent places of a PNG file stay transparent."
        if panel.runModal() == .OK, let url = panel.url {
            overlaySource = .file(url)
            showsOverlay = true
        }
    }

    // MARK: - Room for the picture

    private var isPictureOnly: Bool { !showsTools && !showsFilmstrip && !showsScopes }

    /// Hides everything around the picture, or brings it back.
    func togglePictureOnly() {
        if isPictureOnly, let hidden = hiddenLayout {
            hiddenLayout = nil
            (showsTools, showsFilmstrip, showsScopes) = (hidden.tools, hidden.filmstrip, hidden.scopes)
        } else if showsTools || showsFilmstrip || showsScopes {
            hiddenLayout = (showsTools, showsFilmstrip, showsScopes)
            (showsTools, showsFilmstrip, showsScopes) = (false, false, false)
        } else { (showsTools, showsFilmstrip, showsScopes) = (true, workflow?.layout.showsFilmstrip ?? true, workflow?.layout.showsScopes ?? true) }
    }
}

// MARK: - Shortcuts

extension AppModel {
    /// Does what the button in the window does, under the same conditions, and says what came of it.
    func perform(_ action: ShortcutAction) async throws -> String {
        func require(_ isPossible: Bool, _ problem: String) throws { if !isPossible { throw ShortcutProblem.message(problem) } }
        /// A shortcut waits for its answer, but not for a long exposure.
        func wait(_ isDone: () -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(15)
            while !isDone(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        }
        switch action {
        case .photo:
            try require(has(.stillCapture), "Connect the camera with its switch on PHOTO first.")
            try require(isIdle, "The camera is still busy.")
            let before = reports
            capture()
            try await wait { isIdle }
            if reports != before { throw ShortcutProblem.message(errorText ?? "The photo was not taken.") }
            return isIdle ? status : "The release was pressed."
        case .main:
            try require(primary != .none, "Connect the camera first.")
            // A burst needs a finger on the button, so the shortcut takes one photo.
            if primary == .photo || primary == .burst { return try await perform(.photo) }
            if primary == .clip { return try await perform(.clip(starts: !isRecording)) }
            if primary == .macRecording { return try await perform(.macRecording(starts: !isRecordingOnMac)) }
            try require(isIdle, "The camera is still busy.")
            if let primaryProblem { throw ShortcutProblem.message(primaryProblem) }
            startPrimary()
            return (primaryCaption?.title ?? "The series") + " has started."
        case .stop:
            try require(isSequenceRunning, "No series is running.")
            cancelSequence()
            return status.contains("by the camera") ? "The camera finishes its series by itself." : "The series ends after this photo."
        case .clip(let starts):
            try require(has(.movieRecording), "Connect the camera with its switch on VIDEO (Cinema) first.")
            if isRecording == starts { return starts ? "A clip is running already." : "No clip is running." }
            try require(canToggleClip, "The camera is still busy.")
            toggleRecording()
            try await wait { isRecording == starts }
            try require(isRecording == starts, errorText ?? "The camera has not confirmed it.")
            return starts ? "The clip is running." : "The clip has stopped."
        case .macRecording(let starts):
            if isRecordingOnMac == starts { return starts ? "The Mac is recording already." : "The Mac is not recording." }
            try require(isLive || !starts, "There is no live picture to record.")
            toggleMacRecording()
            try await wait { isRecordingOnMac == starts }
            return starts ? "The Mac is recording." : status
        case .still:
            try require(canGrabStill, "There is no picture to save.")
            let before = reports
            grabStill()
            try await wait { !isSavingStill }
            if reports != before { throw ShortcutProblem.message(errorText ?? "The still could not be saved.") }
            return isSavingStill ? "The still is being saved." : status
        case .preset(let name):
            let wanted = name.trimmingCharacters(in: .whitespaces)
            guard let preset = fittingPresets.first(where: { $0.name.localizedCaseInsensitiveCompare(wanted) == .orderedSame }) else { throw ShortcutProblem.message("There is no preset “\(wanted)” for this side of the camera.") }
            try require(isIdle && !isRecording, "The camera is still busy.")
            apply(preset)
            try await wait { !isApplying }
            return status
        }
    }
}
