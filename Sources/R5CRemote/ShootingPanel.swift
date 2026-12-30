import CameraCore
import Merging
import SwiftUI

/// Everything that takes more than one photo, or one very long one.
struct ShootingPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.isSequenceRunning { SequenceStatus(model: model) }
        if !model.has(.stillCapture) {
            ToolSection(title: "PHOTO only") { Note("Connect the camera with its switch on PHOTO, or choose the photo simulator, to use these functions.") }
        }
        ToolSection(title: "Continuous Shooting", info: SeriesTips.burst) { BurstControls(model: model) }
        ToolSection(title: "Exposure Bracket", info: SeriesTips.exposureBracket) {
            BracketControls(model: model)
            StartButton(title: "Start Exposure Bracket", isPossible: model.canShoot && (try? model.bracketFrames.get()) != nil) { model.startBracket() }
        }
        ToolSection(title: "Focus Bracket", info: SeriesTips.focusBracket) {
            StackChoice(model: model)
            if model.stacksInCamera { CameraStackControls(model: model) } else {
                FocusRangeControls(model: model)
                FocusStackControls(model: model)
            }
            StartButton(title: "Start Focus Bracket", isPossible: model.canShoot && model.pendingMoves == 0 && (model.stacksInCamera ? model.cameraStackProblem == nil : model.advice(.focusBracket).isPossible && model.stackProblem == nil)) { model.startFocusStack() }
            Note(model.stacksInCamera ? "Leave the switch on the lens on AF. The camera takes all photos after one release, and the app copies them." : "Leave the switch on the lens on AF, so that the app can move the focus. The camera does not refocus during the series.")
        }
        ToolSection(title: "Long Exposure", info: SeriesTips.longExposure) {
            ExposureTimeControls(model: model)
            DelayControl(model: model)
            AdviceNotes(model: model, advice: SeriesAdvice(blocker: nil, tips: model.advice(.longExposure).tips))
            StartButton(title: "Start Long Exposure", isPossible: model.canShoot && model.longExposure != nil && model.plan.exposureSeconds >= 0.5) { model.startLongExposure() }
        }
        ToolSection(title: "Interval, Astro & Time-Lapse", info: SeriesTips.interval) {
            IntervalControls(model: model)
            StartButton(title: "Start Series", isPossible: model.canShoot && !(model.plan.usesLongExposure && model.longExposure == nil) && model.intervalProblem == nil) { model.startInterval() }
            Note("You can stop at any time. The result is made from the photos taken until then.")
        }
        ToolSection(title: "Movies from Series", info: SeriesTips.movies) {
            MovieChoices(settings: $model.plan.movie)
            Note("Used for the movies made after a series and as the start for Make Movie… in the context menu of a series. Movies are saved on this Mac, next to their photos.")
        }
        ToolSection(title: "Merged Photos") {
            MergedFormat(session: model.session)
            Note("Uses the RAW files if there are any. They are never changed. To merge a series later, click the wand above it in the filmstrip.")
        }
    }
}

extension AppModel {
    var canShoot: Bool { has(.stillCapture) && isIdle }
}

private let english = Locale(identifier: "en_US")

struct StartButton: View {
    let title: String
    let isPossible: Bool
    let action: () -> Void
    var body: some View { Button(title, action: action).buttonStyle(FlatButtonStyle(prominent: true)).disabled(!isPossible) }
}

struct MergedFormat: View {
    @Bindable var session: SessionStore

    var body: some View {
        Row(label: "Format", info: "TIFF keeps 16 bits for further editing. JPEG is smaller and opens everywhere.") {
            Picker("Format", selection: $session.mergesToJPEG) {
                Text("TIFF, 16 bit").tag(false)
                Text("JPEG").tag(true)
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
    }
}

/// What blocks a series, and tips for the current settings. Only shown with a camera in PHOTO.
struct AdviceNotes: View {
    let model: AppModel
    let advice: SeriesAdvice

    var body: some View {
        if model.has(.stillCapture) {
            if let blocker = advice.blocker { WarningNote(blocker) }
            ForEach(advice.tips, id: \.self) { TipNote($0) }
        }
    }
}

struct WarningNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(Theme.accent)
            Text(text).font(Theme.note).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct TipNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "lightbulb").font(.system(size: 9)).foregroundStyle(Theme.dim)
            Note(text)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A movie made by itself when a series is done.
struct MovieSwitch: View {
    @Binding var isOn: Bool
    let kind: PhotoSeries.Kind

    var body: some View {
        SwitchRow("Movie from the photos", info: "Makes a \(AppModel.MergeRecipe.movieTitle(kind)) movie on this Mac when the series is done, with the choices under Movies from Series. Every photo is one frame. You can also make one later: right-click the series.", isOn: $isOn)
    }
}

// MARK: - Burst

struct BurstControls: View {
    @Bindable var model: AppModel

    var body: some View {
        if let drive = model.setting(.driveMode), case let modes = DriveMode.burstModes(drive.choices), !modes.isEmpty {
            Row(label: "Speed", info: "The drive mode for the burst. Automatic keeps the continuous mode set on the camera, or takes High speed. The app sets it for the burst and puts the old one back afterwards.") {
                Picker("Speed", selection: $model.plan.burstMode) {
                    Text("Automatic").tag("")
                    ForEach(modes, id: \.self) { Text(drive.format.text($0)).tag($0) }
                }
                .labelsHidden().controlSize(.small).fixedSize()
            }
        }
        MovieSwitch(isOn: $model.plan.burstMovie, kind: .burst)
        AdviceNotes(model: model, advice: model.advice(.burst))
        Note(model.workflow == .action ? "The release below the picture works the same way. The drive mode of the camera is put back afterwards." : "Hold the burst button next to the release, or the release itself. The camera shoots until you let go, for at most 30 seconds. The drive mode is put back afterwards.")
    }
}

// MARK: - Exposure

struct BracketControls: View {
    @Bindable var model: AppModel

    var body: some View {
        Row(label: "Photos", info: "Number of photos, one at the set exposure and the others darker and brighter.") {
            Picker("Photos", selection: $model.plan.bracketFrames) { ForEach(BracketPlan.frameCounts, id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        Row(label: "Step", info: "Distance between two photos, in stops (EV). 1 EV is one stop: half or double the light. In M the app changes the shutter speed, in Av, Tv and P the exposure compensation.") {
            Picker("Step", selection: $model.plan.bracketThirds) { ForEach(1...9, id: \.self) { Text(ShootingPlan.stopsLabel($0)).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        if model.has(.stillCapture), case .success(let frames) = model.bracketFrames { BracketScale(frames: frames) }
        SwitchRow("Merge to HDR", info: "Merges the photos on the Mac to one picture with detail in the bright and the dark parts, without halos. Use a tripod.", isOn: $model.plan.mergesExposures)
        SwitchRow("Also save 32-bit light (EXR)", info: "An OpenEXR file with the measured light of the scene, without a tone curve, for grading or 3D lighting.", isOn: $model.plan.savesLight).disabled(!model.plan.mergesExposures)
        MovieSwitch(isOn: $model.plan.bracketMovie, kind: .bracket)
        AdviceNotes(model: model, advice: model.advice(.exposureBracket))
    }
}

// MARK: - Focus

/// Moving the focus and marking both ends.
struct FocusRangeControls: View {
    @Bindable var model: AppModel

    var body: some View {
        let marks = model.focusMarks
        Row(label: "Step", info: "Size of one focus move, in the three sizes the camera knows. How far a move goes is not given in millimeters, because it depends on the lens and the distance. Fine is best for macro.") {
            Picker("Step size", selection: $model.plan.focusStep) {
                Text("Fine").tag("small")
                Text("Medium").tag("medium")
                Text("Coarse").tag("large")
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
        }
        Row(label: "Focus", info: "Moves the focus of the lens over USB. The number counts the moves of the chosen size since the count began; it is not a distance, because the camera does not report one.") {
            HStack(spacing: 2) {
                move("chevron.left", "Nearer", .near)
                Text("\(marks.position)").font(Theme.value).foregroundStyle(Theme.text).frame(width: 40)
                move("chevron.right", "Farther", .far)
            }
        }
        .disabled(!model.has(.focusDrive) || !model.isIdle)
        HStack(spacing: 6) {
            mark("Near end", marks.near, .near)
            mark("Far end", marks.far, .far)
        }
        .disabled(!model.has(.focusDrive) || !model.isIdle)
        if marks.near != nil || marks.far != nil {
            Row(label: marks.range.map { "Range: \($0.upperBound - $0.lowerBound) steps" } ?? "Now focus on the other end") { Button("Clear") { model.clearFocusMarks() }.buttonStyle(.plain).font(Theme.label).foregroundStyle(Theme.accent) }
        } else {
            Note("Focus on the nearest part that has to be sharp and click Near end. Then move the focus with the arrows to the farthest part and click Far end.")
        }
    }

    private func move(_ symbol: String, _ name: String, _ direction: FocusDirection) -> some View {
        Button { model.driveFocus(direction, model.plan.stepSize) } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 28, height: 22).background(Theme.raised, in: .rect(cornerRadius: 3)).contentShape(.rect)
        }
        .buttonStyle(.plain).buttonRepeatBehavior(.enabled).help(name).accessibilityLabel(name)
    }

    private func mark(_ title: String, _ value: Int?, _ end: FocusDirection) -> some View {
        Button { model.markFocus(end) } label: {
            HStack(spacing: 5) {
                Image(systemName: value == nil ? "mappin" : "mappin.circle.fill").foregroundStyle(value == nil ? Theme.dim : Theme.accent)
                Text(value.map { "\(title): \($0)" } ?? title)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(FlatButtonStyle())
    }
}

struct FocusStackControls: View {
    @Bindable var model: AppModel

    var body: some View {
        let marks = model.focusMarks
        NumberField(label: "Photos", value: $model.plan.focusFrames, format: .number.locale(english), info: "Number of photos. With a marked range they are spread evenly over it.")
        if marks.range == nil { NumberField(label: "Steps per photo", value: $model.plan.focusMoves, format: .number.locale(english), info: "Number of focus moves of the chosen size between two photos, if no range is marked.") }
        Row(label: "Direction", info: "Where the series begins. Near to far is usual for macro.") {
            Picker("Direction", selection: $model.plan.focusesNear) {
                Text("Near to far").tag(false)
                Text("Far to near").tag(true)
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
        NumberField(label: "Settle time (s)", value: $model.plan.settleSeconds, format: .number.locale(english), info: "Pause after each focus move, so that vibrations die down before the photo.")
        SwitchRow("Return to start", info: "Moves the focus back to where it was before the series. Close, but not exact, because lenses have some play.", isOn: $model.plan.returnsFocus)
        SwitchRow("Merge for full sharpness", info: "Merges the photos on the Mac to one picture that is sharp everywhere, and corrects the change of angle that most lenses have while focusing.", isOn: $model.plan.mergesFocus)
        MovieSwitch(isOn: $model.plan.focusMovie, kind: .focus)
        if marks.range != nil, let problem = model.stackProblem { WarningNote(problem) }
        AdviceNotes(model: model, advice: model.advice(.focusBracket))
    }
}

// MARK: - Time

struct DelayControl: View {
    @Bindable var model: AppModel
    var body: some View {
        NumberField(label: "Start delay (s)", value: $model.plan.delaySeconds, format: .number.locale(english), info: "Time before the first photo, so that the tripod stops shaking after you have touched the Mac.")
    }
}

/// How long the shutter stays open, and how that is done.
struct ExposureTimeControls: View {
    @Bindable var model: AppModel

    var body: some View {
        NumberField(label: "Exposure (s)", value: $model.plan.exposureSeconds, format: .number.locale(english), info: "Up to 30 seconds the app uses the shutter speeds of the camera. For more, the camera has to be in BULB, and the app opens and closes the shutter.")
        if model.has(.stillCapture) {
            switch model.longExposure {
            case (.bulb, _)?: Note("The camera is in BULB mode. The app opens and closes the shutter.")
            case (_, let speed?)?: Note("Uses the shutter speed \(speed) s of the camera.")
            default:
                Note("For more than 30 seconds, set the mode of the camera to BULB.")
                if let mode = [SettingKey.modeDial, .exposureMode].lazy.compactMap({ model.setting($0) }).first(where: { !$0.isReadOnly && $0.choices.contains("Bulb") }) {
                    Button("Switch to BULB") { model.set(mode, to: "Bulb") }.buttonStyle(FlatButtonStyle()).disabled(!model.isIdle)
                }
            }
        }
    }
}

struct IntervalControls: View {
    @Bindable var model: AppModel

    var body: some View {
        NumberField(label: "Photos", value: $model.plan.seriesFrames, format: .number.locale(english), info: "Number of photos in the series. You can stop earlier at any time.")
        Row(label: "Exposure", info: "As set on the camera, or the same long exposure for every photo, for example for stars.") {
            Picker("Exposure", selection: $model.plan.usesLongExposure) {
                Text("As set on the camera").tag(false)
                Text("Long exposure").tag(true)
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
        if model.plan.usesLongExposure {
            ExposureTimeControls(model: model)
            NumberField(label: "Pause between photos (s)", value: $model.plan.pauseSeconds, format: .number.locale(english), info: "Time between the end of one exposure and the start of the next. Keep it short for star trails without gaps.")
        } else {
            NumberField(label: "Interval (s)", value: $model.plan.intervalSeconds, format: .number.locale(english), info: "Time from the start of one photo to the start of the next. The times do not drift, also in long series.")
        }
        DelayControl(model: model)
        KeepFocusRow(model: model)
        MovieSwitch(isOn: $model.plan.intervalMovie, kind: .interval)
        SwitchRow("Star trails", info: "Keeps the brightest value of every pixel from all photos, so stars draw lines across the sky. Saved as one picture on this Mac.", isOn: $model.plan.drawsTrails)
        AdviceNotes(model: model, advice: model.advice(.interval))
        SeriesLength(model: model)
    }
}

/// How long it takes, how long the movie gets, and what could go wrong on the way.
struct SeriesLength: View {
    let model: AppModel

    var body: some View {
        Row(label: "Duration") { Text(AppModel.length(model.seriesSeconds)).font(Theme.value).foregroundStyle(Theme.text) }
        if model.plan.intervalMovie {
            Row(label: "Length of the movie") {
                Text(AppModel.duration(Double(model.plan.movie.order.frames(model.plan.seriesFrames).count) / Double(model.plan.movie.framesPerSecond))).font(Theme.value).foregroundStyle(Theme.text)
            }
        }
        if model.has(.stillCapture) { ForEach(model.seriesWarnings, id: \.self) { WarningNote($0) } }
    }
}

/// The frames of a bracket on a scale of stops, like the display of the camera.
struct BracketScale: View {
    let frames: [BracketPlan.Frame]

    var body: some View {
        VStack(spacing: 4) {
            Canvas { context, size in
                let reach = max(3, abs(frames.first?.stops ?? 0)).rounded(.up), left = 8.0, width = size.width - 2 * left
                func x(_ stops: Double) -> Double { left + width * (stops + reach) / (2 * reach) }
                for stop in stride(from: -reach, through: reach, by: 1) {
                    context.fill(Path(CGRect(x: x(stop) - 0.5, y: 13, width: 1, height: stop == 0 ? 9 : 5)), with: .color(Theme.dim.opacity(0.7)))
                }
                for frame in frames { context.fill(Path(roundedRect: CGRect(x: x(frame.stops) - 2, y: 2, width: 4, height: 11), cornerRadius: 1), with: .color(Theme.accent)) }
            }
            .frame(height: 24)
            HStack {
                Text(text(frames.first))
                Spacer()
                Text(text(frames.last))
            }
            .font(Theme.value).foregroundStyle(Theme.text)
        }
        .accessibilityElement().accessibilityLabel("From \(text(frames.first)) to \(text(frames.last))")
    }

    private func text(_ frame: BracketPlan.Frame?) -> String { frame.map { $0.key == .shutterSpeed ? $0.value : AppModel.stops($0.stops) } ?? "" }
}

/// Progress, countdown and the button to stop.
struct SequenceStatus: View {
    let model: AppModel

    var body: some View {
        ToolSection(title: "Running") { SequenceProgressView(model: model) }
    }
}

struct SequenceProgressView: View {
    let model: AppModel

    var body: some View {
        let done = model.progress?.completed ?? 0, total = model.progress?.total
        if let total { ProgressView(value: Double(done), total: Double(max(1, total))).tint(Theme.accent) } else { ProgressView().progressViewStyle(.linear).tint(Theme.accent) }
        Row(label: model.isCancelling ? "Finishing…" : total.map { "\(done) of \($0) photos" } ?? "First photo") {
            Button(model.isCancelling ? "Skip" : "Stop") { model.cancelSequence() }.buttonStyle(FlatButtonStyle())
        }
        PhaseText(phase: model.phase)
    }
}

struct PhaseText: View {
    let phase: SequencePhase?

    var body: some View {
        switch phase {
        case .exposing(let start, let end):
            Ticker(from: start, every: 0.5) { now in
                Text("Exposing \(Self.clock(now.timeIntervalSince(start))) of \(Self.clock(end.timeIntervalSince(start)))" + (now > end ? ", saving" : ""))
            }
            .font(Theme.value).foregroundStyle(Theme.text)
        case .waiting(let end):
            Ticker(from: end, every: 0.5) { now in Text("Next photo in \(Self.clock(end.timeIntervalSince(now).rounded(.up)))") }
                .font(Theme.value).foregroundStyle(Theme.dim)
        case .working, nil: EmptyView()
        }
    }

    static func clock(_ seconds: Double) -> String {
        let seconds = max(0, seconds)
        return seconds < 60 ? "\(Int(seconds)) s" : Duration.seconds(Int(seconds)).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
    }
}
