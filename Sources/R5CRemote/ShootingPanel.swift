import CameraCore
import Merging
import SwiftUI

/// Everything that takes more than one photo, or one very long one.
struct ShootingPanel: View {
    @Bindable var model: AppModel

    private static let english = Locale(identifier: "en_US")
    private var canShoot: Bool { model.has(.stillCapture) && model.isIdle }

    var body: some View {
        if model.isSequenceRunning { SequenceStatus(model: model) }
        if !model.has(.stillCapture) {
            ToolSection(title: "PHOTO only") { Note("Connect the camera with its switch on PHOTO, or choose the photo simulator, to use these functions.") }
        }
        burst
        bracket
        focus
        longExposure
        interval
        ToolSection(title: "Merged Photos") {
            @Bindable var session = model.session
            Row(label: "Format", info: "TIFF keeps 16 bits for further editing. JPEG is smaller and opens everywhere.") {
                Picker("Format", selection: $session.mergesToJPEG) {
                    Text("TIFF, 16 bit").tag(false)
                    Text("JPEG").tag(true)
                }
                .labelsHidden().controlSize(.small).fixedSize()
            }
            Note("Uses the RAW files if there are any. They are never changed. To merge a series later, click the wand above it in the filmstrip.")
        }
    }

    // MARK: - Burst

    @ViewBuilder private var burst: some View {
        ToolSection(title: "Continuous Shooting") {
            if let drive = model.setting(.driveMode), case let modes = DriveMode.burstModes(drive.choices), !modes.isEmpty {
                Row(label: "Speed", info: "The drive mode for the burst. Automatic keeps the continuous mode set on the camera, or takes High speed. The app sets it for the burst and puts the old one back afterwards.") {
                    Picker("Speed", selection: $model.plan.burstMode) {
                        Text("Automatic").tag("")
                        ForEach(modes, id: \.self) { Text(drive.format.text($0)).tag($0) }
                    }
                    .labelsHidden().controlSize(.small).fixedSize()
                }
            }
            Note("Hold the burst button next to the release, or the release itself. The camera shoots until you let go, for at most 30 seconds. The drive mode is put back afterwards.")
        }
    }

    // MARK: - Exposure

    private var bracketFrames: Result<[BracketPlan.Frame], any Error> { Result { try model.plan.bracket.frames(for: model.settings) } }

    @ViewBuilder private var bracket: some View {
        ToolSection(title: "Exposure Bracket") {
            Row(label: "Photos", info: "Number of photos, one at the set exposure and the others darker and brighter.") {
                Picker("Photos", selection: $model.plan.bracketFrames) { ForEach(BracketPlan.frameCounts, id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Step", info: "Distance between two photos. 1 EV is one stop: half or double the light. In M the app changes the shutter speed, in Av, Tv and P the exposure compensation.") {
                Picker("Step", selection: $model.plan.bracketThirds) { ForEach(1...9, id: \.self) { Text(ShootingPlan.stopsLabel($0)).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
            }
            if model.has(.stillCapture) {
                switch bracketFrames {
                case .success(let frames): BracketScale(frames: frames)
                case .failure(let error): Note(error.localizedDescription)
                }
            }
            SwitchRow("Merge to HDR", info: "Merges the photos on the Mac to one picture with detail in the bright and the dark parts, without halos. Use a tripod.", isOn: $model.plan.mergesExposures)
            SwitchRow("Also save 32-bit light (EXR)", info: "An OpenEXR file with the measured light of the scene, without a tone curve, for grading or 3D lighting.", isOn: $model.plan.savesLight).disabled(!model.plan.mergesExposures)
            Button("Start Exposure Bracket") { model.startBracket() }.buttonStyle(FlatButtonStyle(prominent: true))
                .disabled(!canShoot || (try? bracketFrames.get()) == nil)
        }
    }

    // MARK: - Focus

    @ViewBuilder private var focus: some View {
        let marks = model.focusMarks, stack = model.focusStack
        ToolSection(title: "Focus Bracket") {
            Row(label: "Step", info: "Size of one focus move. How far it goes depends on the lens. Fine is best for macro.") {
                Picker("Step size", selection: $model.plan.focusStep) {
                    Text("Fine").tag("small")
                    Text("Medium").tag("medium")
                    Text("Coarse").tag("large")
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Focus", info: "Moves the focus of the lens over USB and counts the moves, so the app knows where the near and far end are.") {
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
            NumberField(label: "Photos", value: $model.plan.focusFrames, format: .number.locale(Self.english), info: "Number of photos. With a marked range they are spread evenly over it.")
            if marks.range == nil { NumberField(label: "Steps per photo", value: $model.plan.focusMoves, format: .number.locale(Self.english), info: "Focus moves between two photos, if no range is marked.") }
            Row(label: "Direction", info: "Where the series begins. Near to far is usual for macro.") {
                Picker("Direction", selection: $model.plan.focusesNear) {
                    Text("Near to far").tag(false)
                    Text("Far to near").tag(true)
                }
                .labelsHidden().controlSize(.small).fixedSize()
            }
            NumberField(label: "Settle time (s)", value: $model.plan.settleSeconds, format: .number.locale(Self.english), info: "Pause after each focus move, so that vibrations die down before the photo.")
            SwitchRow("Return to start", info: "Moves the focus back to where it was before the series. Close, but not exact, because lenses have some play.", isOn: $model.plan.returnsFocus)
            SwitchRow("Merge for full sharpness", info: "Merges the photos on the Mac to one picture that is sharp everywhere, and corrects the change of angle that most lenses have while focusing.", isOn: $model.plan.mergesFocus)
            if marks.range != nil, let problem = problem(stack) { Note(problem) }
            Button("Start Focus Bracket") { model.startFocusStack() }.buttonStyle(FlatButtonStyle(prominent: true))
                .disabled(!canShoot || !model.has(.focusDrive) || model.pendingMoves > 0 || problem(stack) != nil)
            Note("Leave the switch on the lens on AF, so that the app can move the focus. The camera does not refocus during the series.")
        }
    }

    private func problem(_ stack: FocusStackPlan) -> String? {
        do { try stack.validate() } catch { return error.localizedDescription }
        return nil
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

    // MARK: - Time

    @ViewBuilder private var longExposure: some View {
        ToolSection(title: "Long Exposure") {
            NumberField(label: "Exposure (s)", value: $model.plan.exposureSeconds, format: .number.locale(Self.english), info: "Up to 30 seconds the app uses the shutter speeds of the camera. For more, the camera has to be in BULB, and the app opens and closes the shutter.")
            NumberField(label: "Start delay (s)", value: $model.plan.delaySeconds, format: .number.locale(Self.english), info: "Time before the first photo, so that the tripod stops shaking after you have touched the Mac.")
            if model.has(.stillCapture) { exposureNote }
            Button("Start Long Exposure") { model.startLongExposure() }.buttonStyle(FlatButtonStyle(prominent: true))
                .disabled(!canShoot || model.longExposure == nil || model.plan.exposureSeconds < 0.5)
        }
    }

    @ViewBuilder private var exposureNote: some View {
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

    @ViewBuilder private var interval: some View {
        ToolSection(title: "Interval, Astro & Time-Lapse") {
            NumberField(label: "Photos", value: $model.plan.seriesFrames, format: .number.locale(Self.english), info: "Number of photos in the series. You can stop earlier at any time.")
            Row(label: "Exposure", info: "As set on the camera, or the same long exposure for every photo, for example for stars.") {
                Picker("Exposure", selection: $model.plan.usesLongExposure) {
                    Text("As set on the camera").tag(false)
                    Text("Long exposure").tag(true)
                }
                .labelsHidden().controlSize(.small).fixedSize()
            }
            if model.plan.usesLongExposure {
                NumberField(label: "Exposure (s)", value: $model.plan.exposureSeconds, format: .number.locale(Self.english), info: "Up to 30 seconds the app uses the shutter speeds of the camera. For more, the camera has to be in BULB, and the app opens and closes the shutter.")
                NumberField(label: "Pause between photos (s)", value: $model.plan.pauseSeconds, format: .number.locale(Self.english), info: "Time between the end of one exposure and the start of the next. Keep it short for star trails without gaps.")
                if model.has(.stillCapture) { exposureNote }
            } else {
                NumberField(label: "Interval (s)", value: $model.plan.intervalSeconds, format: .number.locale(Self.english), info: "Time from the start of one photo to the start of the next. The times do not drift, also in long series.")
            }
            NumberField(label: "Start delay (s)", value: $model.plan.delaySeconds, format: .number.locale(Self.english), info: "Time before the first photo, so that the tripod stops shaking after you have touched the Mac.")
            Row(label: "Result", info: "What the app makes from the series when it is done or stopped: a time-lapse movie, star trails, or nothing.") {
                Picker("Result", selection: $model.plan.result) { ForEach(ShootingPlan.SeriesResult.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
            }
            if model.plan.result == .movie {
                Row(label: "Frames per second", info: "Speed of the time-lapse movie. 25 photos make one second at 25 frames per second.") {
                    Picker("Frames per second", selection: $model.plan.movieRate) { ForEach(TimeLapse.frameRates, id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
                }
            }
            Row(label: "Duration") { Text(duration).font(Theme.value).foregroundStyle(Theme.text) }
            if model.plan.result == .movie { Row(label: "Length of the movie") { Text(movieLength).font(Theme.value).foregroundStyle(Theme.text) } }
            Button("Start Series") { model.startInterval() }.buttonStyle(FlatButtonStyle(prominent: true))
                .disabled(!canShoot || (model.plan.usesLongExposure && model.longExposure == nil) || isInvalid)
            Note("You can stop at any time. The result is made from the photos taken until then.")
        }
    }

    private var isInvalid: Bool { model.plan.seriesFrames < 1 || (model.plan.usesLongExposure ? model.plan.pauseSeconds < 0 || model.plan.exposureSeconds < 0.5 : model.plan.intervalSeconds <= 0) || model.plan.delaySeconds < 0 }

    private var duration: String {
        let plan = model.plan, count = Double(max(0, plan.seriesFrames - 1))
        let seconds = plan.delaySeconds + (plan.usesLongExposure ? Double(plan.seriesFrames) * plan.exposureSeconds + count * plan.pauseSeconds : count * plan.intervalSeconds)
        return Duration.seconds(max(0, seconds)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated).locale(Self.english))
    }

    private var movieLength: String {
        "\((Double(model.plan.seriesFrames) / Double(model.plan.movieRate)).formatted(.number.precision(.fractionLength(1)).locale(Self.english))) s"
    }
}

/// The frames of a bracket on a scale of stops, like the display of the camera.
private struct BracketScale: View {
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
        ToolSection(title: "Running") {
            let done = model.progress?.completed ?? 0, total = model.progress?.total
            if let total { ProgressView(value: Double(done), total: Double(max(1, total))).tint(Theme.accent) } else { ProgressView().progressViewStyle(.linear).tint(Theme.accent) }
            Row(label: model.isCancelling ? "Finishing…" : total.map { "\(done) of \($0) photos" } ?? "First photo") {
                Button(model.isCancelling ? "Skip" : "Stop") { model.cancelSequence() }.buttonStyle(FlatButtonStyle())
            }
            PhaseText(phase: model.phase)
        }
    }
}

struct PhaseText: View {
    let phase: SequencePhase?

    var body: some View {
        switch phase {
        case .exposing(let start, let end):
            TimelineView(.periodic(from: start, by: 0.5)) { time in
                Text("Exposing \(Self.clock(time.date.timeIntervalSince(start))) of \(Self.clock(end.timeIntervalSince(start)))" + (time.date > end ? ", saving" : ""))
            }
            .font(Theme.value).foregroundStyle(Theme.text)
        case .waiting(let end):
            TimelineView(.periodic(from: .now, by: 0.5)) { time in Text("Next photo in \(Self.clock(end.timeIntervalSince(time.date).rounded(.up)))") }
                .font(Theme.value).foregroundStyle(Theme.dim)
        case .working, nil: EmptyView()
        }
    }

    static func clock(_ seconds: Double) -> String {
        let seconds = max(0, seconds)
        return seconds < 60 ? "\(Int(seconds)) s" : Duration.seconds(Int(seconds)).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
    }
}
