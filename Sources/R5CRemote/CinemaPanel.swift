import CameraCore
import SwiftUI

/// Project, suggested settings, steps on the camera body, and the slate.
struct CinemaPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.mode == .photo {
            ToolSection(title: "Switch on PHOTO") {
                Note("Cinema functions are on the other side of the camera. Turn its switch to VIDEO (Cinema) to use them.")
                Button("How to Switch…") { model.modeGuide = .video }.buttonStyle(FlatButtonStyle())
            }
        }
        ToolSection(title: "Project") {
            ProjectControls(model: model)
            RecordingModeRow(model: model)
            ModeOnCamera(model: model)
        }
        ToolSection(title: "Suggested Settings") { CheckList(model: model, checks: model.info?.mode == .video ? model.checks : []) { model.applyChecks() } }
        ToolSection(title: "On the Camera Body") { BodyChecklist(steps: model.bodySteps, project: $model.project) }
        ToolSection(title: "Slate") {
            SlateView(model: model, takes: model.takes)
            TakeReport(model: model, takes: model.takes)
        }
    }
}

/// Gamma and color space, as in the menu of the camera.
struct PictureChoice: View {
    @Bindable var model: AppModel

    var body: some View {
        Row(label: "Gamma", info: "Gamma and color space of the custom picture in the camera. Canon Log 3 keeps the most for grading. PQ and HLG are finished HDR pictures, BT.709 is for normal screens.") {
            Picker("Gamma", selection: $model.project.picture) { ForEach(ShootProject.pictures) { Text($0.name).tag($0) } }.labelsHidden().controlSize(.small).frame(maxWidth: 190, alignment: .trailing)
        }
    }
}

/// Recording Mode of the camera, for jobs that are not about it. Everything it needs follows below.
struct RecordingModeRow: View {
    @Bindable var model: AppModel
    var choices = RecordingMode.allCases

    var body: some View {
        let mode = model.project.recordingMode
        Row(label: "Recording mode", info: "Recording Mode in the menu Recording/Media Setup. Only one of them can be on at a time.") {
            Picker("Recording mode", selection: Binding(get: { mode }, set: { model.project.choose($0) })) {
                ForEach(choices.contains(mode) ? choices : choices + [mode]) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().controlSize(.small).frame(maxWidth: 170, alignment: .trailing)
        }
        if let pace = model.project.pace { PaceControls(model: model, pace: pace) }
        if let problem = model.project.modeProblem { WarningNote(problem) }
    }
}

/// What a special mode needs, and what comes out of it.
struct PaceControls: View {
    @Bindable var model: AppModel
    let pace: ShootProject.Pace

    private static func number(_ value: Double, _ digits: Int = 1) -> String { value.formatted(.number.precision(.fractionLength(0...digits)).locale(Locale(identifier: "en_US"))) }

    var body: some View {
        switch pace {
        case .slow, .fast: speed
        case .interval: interval
        case .frame: frames
        case .pre: Note("The camera always keeps the last 3 seconds in its memory. When you press, they become the beginning of the clip, with sound. For animals, sports and children, who never wait.")
        case .continuous: continuous
        }
    }

    // MARK: Slow & Fast Motion

    @ViewBuilder private var speed: some View {
        let project = model.project, frames = SlowMotion.frames(for: project.format).map(\.frame), rates = pace == .fast ? project.fastRates : project.slowRates
        if pace == .fast {
            NumberField(label: "The event takes (min)", value: $model.project.fastMinutes, info: "How long you want to film, in minutes: a minute of traffic, five minutes of clouds.").onChange(of: project.fastMinutes) { model.project.followLapse() }
            clipLength
        }
        if frames.isEmpty { WarningNote("The manual lists no Slow & Fast Motion for \(project.format). Choose another format.") } else {
            if !rates.isEmpty {
                Row(label: "Recorded at", info: "Slow & Fast Frame Rate, in frames per second. Shutter angle and light follow it. Autofocus works at 24, 25, 30, 48, 50, 60, 100 and 120.") {
                    Picker("Recorded at", selection: $model.project.captureRate) {
                        ForEach(rates, id: \.self) { rate in Text("\(rate) fps" + (SlowMotion.ratesWithAutofocus.contains(rate) ? "" : ", manual focus")).tag(Int?.some(rate)) }
                    }
                    .labelsHidden().controlSize(.small).fixedSize()
                }
            }
            Row(label: "Sensor and size", info: "Sensor Mode and Resolution in the menu Recording/Media Setup. They decide about the fastest speed: 8K ends at 60 frames per second, and 4K in Super 35 as well.") {
                Picker("Sensor and size", selection: $model.project.frame) { ForEach(frames) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
            }
            if rates.isEmpty { WarningNote("There is no \(pace.rawValue.lowercased()) with \(project.frame.rawValue) at \(project.frameRate)P. Choose another picture or format.") }
        }
        if let rate = project.captureRate, !rates.isEmpty {
            let slower = project.slowdown, stops = Self.number(abs(log2(slower)))
            if slower > 1 {
                result("\(Self.number(slower))× slower", "One second becomes \(Self.number(slower)) seconds. With the same shutter angle it needs \(stops) stops more light than normal speed.")
            } else {
                result("\(Self.number(1 / slower))× faster", "\(AppModel.length(project.fastMinutes * 60)) become \(AppModel.length(project.fastMinutes * 60 * slower)). With the same shutter angle it needs \(stops) stops less light, so a dark filter (ND) helps by day.")
                if project.lapse(for: .fast).needsInterval {
                    WarningNote("Even 1 frame per second is too fast for a clip of \(AppModel.length(project.clipSeconds)). An interval gets there.")
                    Button("Use an Interval") {
                        model.project.eventMinutes = model.project.fastMinutes
                        model.project.choose(.interval)
                    }.buttonStyle(FlatButtonStyle())
                }
            }
            if !SlowMotion.ratesWithAutofocus.contains(rate) { WarningNote("No autofocus at \(rate) frame\(rate == 1 ? "" : "s") per second. Focus by hand" + (slower > 1 ? ", or choose 60, 100 or 120." : " before you begin.")) }
        }
    }

    // MARK: Interval

    @ViewBuilder private var interval: some View {
        let project = model.project, length = project.eventMinutes * 60 * (project.clipPace ?? 0)
        NumberField(label: "The event takes (min)", value: $model.project.eventMinutes, info: "How long you want to film, in minutes: a sunset takes about 45, a flower that opens several hundred.").onChange(of: project.eventMinutes) { model.project.followLapse() }
        clipLength
        Row(label: "Every", info: "Interval Rec: Time Interval. From one second to ten minutes.") {
            Picker("Every", selection: $model.project.interval) { ForEach(ClipLapse.intervals, id: \.self) { Text(ShootProject.text($0)).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        countRow("Frames each time", "Interval Rec: Frame Rate, which is the number of frames the camera takes each time. One runs smoothly, more look like an old film.").onChange(of: project.frameCount) { model.project.followLapse() }
        result("The clip gets \(AppModel.length(length))", "\(AppModel.length(project.eventMinutes * 60)) at \(project.frameRate)P, \(Self.number(1 / max(1e-9, project.clipPace ?? 1), 0))× faster. Without sound.")
        Note("For smooth motion, Shutter Mode Slow exposes for up to a quarter or a third of a second. Mains power, a tripod, and a fixed white balance and iris.")
    }

    // MARK: Frame by frame

    @ViewBuilder private var frames: some View {
        let project = model.project
        countRow("Frames at a press", "Frame Rec: Frame Rate, which is the number of frames the camera takes each time you press. 1 is the smoothest, 3 is three times less work.")
        clipLength
        result("\(project.presses) presses", "The figure moves \(Self.number(project.framesPerSecond / Double(max(1, project.frameCount)))) times per second. The red button here presses for you, so nobody touches the camera.")
        if let growing = model.takes.animation {
            let frames = (growing.presses ?? 0) * project.frameCount
            Note("So far: \(growing.presses ?? 0) presses, \(Self.number(Double(frames) / project.framesPerSecond)) seconds of the clip.")
        }
        Note("The camera joins the frames to one clip when you choose Normal Recording in its menu, so do that only at the end. In PHOTO, the workflow Stop Motion shows the last frame through the live view.")
    }

    // MARK: Continuous

    @ViewBuilder private var continuous: some View {
        Note("Card 2 records everything from the first to the last minute, and the red button records the takes on card 1. For events where nobody knows when it gets interesting.")
        if let empty = model.cameraStatus?.slots.first(where: { $0.state == .empty }) { WarningNote("There is no card in slot \(empty.name). Without a second card, the camera records nothing at all in this mode.") }
        Note("Begin with Continuous Recording: REC in the menu of the camera. The red button alone starts both cards. STBY at the same place ends both.")
    }

    // MARK: Parts

    private var clipLength: some View {
        NumberField(label: "The clip should take (s)", value: $model.project.clipSeconds, info: "Length of the finished clip, in seconds. 5 to 10 seconds are a usual shot.").onChange(of: model.project.clipSeconds) { model.project.followLapse() }
    }

    private func countRow(_ title: String, _ info: String) -> some View {
        Row(label: title, info: info) {
            Picker(title, selection: $model.project.frameCount) { ForEach(ClipLapse.counts, id: \.self) { Text("\($0)").tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
        }
    }

    private func result(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
            Note(text)
        }
        .padding(9).frame(maxWidth: .infinity, alignment: .leading).background(Theme.window, in: .rect(cornerRadius: 5))
    }
}

/// The camera itself says which mode it is in, so a wrong one is noticed before the clip and not afterwards.
struct ModeOnCamera: View {
    let model: AppModel

    var body: some View {
        if let problem = model.modeMismatch {
            WarningNote(problem)
            Button("Use the Mode of the Camera") { model.useModeOfCamera() }.buttonStyle(FlatButtonStyle())
        } else if let real = model.modeOnCamera, real != .normal {
            Label("The camera is in \(real.rawValue)", systemImage: "checkmark.circle.fill").font(Theme.label).foregroundStyle(Theme.good)
        }
    }
}

struct BaseISOChoice: View {
    @Bindable var model: AppModel

    var body: some View {
        Row(label: "Base ISO", info: "The two values at which the sensor has its full range. The higher one is for dark places.") {
            let base = CinemaValues.baseISO(model.project.sensorCurve)
            Picker("Base ISO", selection: $model.project.usesHighBase) {
                Text(String(base.low)).tag(false)
                Text(String(base.high)).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
        }
    }
}

/// Color temperature of the light, from a list or typed in.
struct KelvinChoice: View {
    @Bindable var model: AppModel
    /// What is being typed. The limits only count when it is finished, because every number begins with a small one.
    @State private var draft = ""
    @State private var isTyping = false
    private static let common = [(5600, "Daylight, flash"), (4300, "Mixed light"), (4000, "Neutral LED"), (3200, "Tungsten lamps"), (2800, "Warm LED")]

    /// The number in a text within what the camera has, `nil` if there is none.
    static func value(of text: String) -> Int? { Double(text.filter(\.isWholeNumber)).map { Int(min(15000, max(2000, $0))) } }

    var body: some View {
        Row(label: "White balance", info: "Color temperature of the light in kelvin (K), from 2000 to 15000: 5600 K for daylight, 3200 K for tungsten lamps. LED lamps have it printed on them.") {
            HStack(spacing: 4) {
                // The field itself says when typing ends. A focus that comes and goes while the app is busy never reaches SwiftUI, and the number would be lost.
                TextField("Kelvin", text: $draft) { isTyping in
                    self.isTyping = isTyping
                    if !isTyping { finish() }
                }.labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.trailing)
                    .font(Theme.value).padding(.horizontal, 6).frame(width: 52, height: 20).background(Theme.window, in: .rect(cornerRadius: 3))
                    .onSubmit(finish)
                    .onChange(of: model.project.kelvin, initial: true) { _, new in if !isTyping { draft = String(new) } }
                    .onDisappear(perform: finish)
                Text("K").font(Theme.label).foregroundStyle(Theme.dim)
                Menu {
                    ForEach(Self.common, id: \.0) { value, name in
                        Button("\(String(value)) K · \(name)") {
                            draft = String(value)
                            model.project.kelvin = value
                        }
                    }
                } label: { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                    .menuStyle(.button).controlSize(.small).menuIndicator(.hidden).fixedSize().accessibilityLabel("Common color temperatures")
            }
        }
    }

    private func finish() {
        if let new = Self.value(of: draft), new != model.project.kelvin { model.project.kelvin = new }
        draft = String(model.project.kelvin)
    }
}

/// What is set in the menus of the camera, because the camera does not tell the app.
struct ProjectControls: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            picker("Frame rate", $model.project.frameRate, ShootProject.frameRates) { "\($0)P" }
            PictureChoice(model: model)
            picker("Format", $model.project.format, ShootProject.formats) { $0 }
            picker("Light", $model.project.light, ShootProject.Light.allCases) { $0.rawValue }
            BaseISOChoice(model: model)
            KelvinChoice(model: model)
            Note(model.connection == .simulatedVideo ? "The simulator follows these values. On a real camera, set frame rate, gamma and format in its menus."
                : "Frame rate, gamma and format can only be set in the menus of the camera. Enter here what you have set there.")
        }
    }

    private func picker<Value: Hashable>(_ title: String, _ value: Binding<Value>, _ choices: [Value], _ name: @escaping (Value) -> String) -> some View {
        Row(label: title) {
            Picker(title, selection: value) { ForEach(choices, id: \.self) { Text(name($0)).tag($0) } }.labelsHidden().controlSize(.small).frame(maxWidth: 170, alignment: .trailing)
        }
    }
}

/// Suggestions, compared with the camera, each with its reason.
struct CheckList: View {
    let model: AppModel
    let checks: [StudioCheck]
    let applyAll: () -> Void

    var body: some View {
        if checks.isEmpty {
            Note("Connect the camera or start its simulator to compare the settings with common practice.")
        } else {
            ForEach(checks) { check in
                HStack(spacing: 8) {
                    Image(systemName: check.state == .fits ? "checkmark.circle.fill" : check.state == .kept ? "minus.circle" : "arrow.turn.right.down").font(.system(size: 11)).foregroundStyle(check.state == .fits ? Theme.good : check.state == .kept ? Theme.dim : Theme.accent)
                    Text(check.title).font(Theme.label).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer(minLength: 4)
                    if check.state != .differs {
                        Text(check.current).font(Theme.value).foregroundStyle(Theme.text)
                    } else {
                        Text("\(check.current) → \(check.target)").font(Theme.value).foregroundStyle(Theme.accent).lineLimit(1).minimumScaleFactor(0.75)
                        Button("Set") { model.apply(check) }.buttonStyle(FlatButtonStyle()).disabled(check.changes.isEmpty || model.isRecording)
                            .help(check.changes.isEmpty ? "The camera does not offer this value over the network with its current settings" : "Set \(check.title) to \(check.target)")
                    }
                }
                .frame(minHeight: 20).contentShape(.rect).help(check.reason)
                .accessibilityElement(children: .contain).accessibilityLabel("\(check.title): \(check.current), standard \(check.target)")
            }
            let open = checks.filter { !$0.changes.isEmpty }.count
            if open > 0 { Button(open == 1 ? "Set 1 Value" : "Set All \(open) Values", action: applyAll).buttonStyle(FlatButtonStyle(prominent: true)).disabled(model.isRecording) }
            Note(model.isRecording ? "Change settings between takes. The camera's manual advises against new ISO values during a clip." : "Point at a line to see the reason. All of this is a starting point, not a rule.")
        }
    }
}

struct BodyChecklist: View {
    let steps: [BodyStep]
    @Binding var project: ShootProject

    var body: some View {
        ForEach(steps) { step in
            let isDone = project.done.contains(step)
            Button { if isDone { project.done.remove(step) } else { project.done.insert(step) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: isDone ? "checkmark.square.fill" : "square").font(.system(size: 11)).foregroundStyle(isDone ? Theme.good : Theme.dim)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title).font(.system(size: 11, weight: .medium)).foregroundStyle(isDone ? Theme.dim : Theme.text)
                        if !isDone { Note(step.text(project)) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityAddTraits(isDone ? .isSelected : [])
        }
        Button("Start Over") { project.done = [] }.buttonStyle(FlatButtonStyle()).disabled(project.done.isEmpty)
    }
}

struct SlateView: View {
    let model: AppModel
    @Bindable var takes: TakeLog

    var body: some View {
        @Bindable var model = model
        field("Production", $model.project.production, width: 150)
        HStack(spacing: 10) {
            small("Camera", $model.project.camera)
            small("Scene", $takes.scene)
            VStack(alignment: .leading, spacing: 3) {
                Text("Next take").font(Theme.label).foregroundStyle(Theme.dim)
                Stepper(value: $takes.next, in: 1...999) { Text("\(takes.next)").font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text) }.controlSize(.small)
            }
        }
        if let last = takes.takes.first {
            field("Note", Binding(get: { last.note }, set: { var take = last; take.note = $0; takes.update(take) }), width: 190)
        }
        ForEach(takes.takes.prefix(8)) { take in
            HStack(spacing: 7) {
                Button { var changed = take; changed.isGood.toggle(); takes.update(changed) } label: {
                    Image(systemName: take.isGood ? "star.fill" : "star").font(.system(size: 10)).foregroundStyle(take.isGood ? Theme.accent : Theme.dim)
                }
                .buttonStyle(.plain).help("Mark as a good take").accessibilityLabel(take.isGood ? "Good take" : "Mark as good take")
                Text("\(take.scene)/\(take.number)").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text).frame(minWidth: 34, alignment: .leading)
                Text(take.startTimecode ?? "–").font(Theme.value).foregroundStyle(Theme.dim)
                Spacer(minLength: 2)
                if takes.animation?.id == take.id { Text("\(take.presses ?? 0) presses").font(Theme.value).foregroundStyle(Theme.dim) } else if let length = take.duration { Text(Duration.seconds(length.rounded()), format: .time(pattern: .minuteSecond)).font(Theme.value).foregroundStyle(Theme.dim) } else if !model.isRecording || take.id != takes.takes.first?.id { Text("end not seen").font(Theme.label).foregroundStyle(Theme.dim) } else { Text("REC").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.record) }
            }
            .help([take.exposure, take.mode ?? "", take.presses.map { "\($0) presses" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        if takes.takes.isEmpty { Note("No takes yet.") }
    }

    private func field(_ title: String, _ text: Binding<String>, width: CGFloat) -> some View {
        Row(label: title) { input(title, text).frame(width: width) }
    }

    private func small(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.label).foregroundStyle(Theme.dim)
            input(title, text).frame(width: 62)
        }
    }

    private func input(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text("")).labelsHidden().textFieldStyle(.plain).font(Theme.value).padding(.horizontal, 6).frame(height: 20).background(Theme.window, in: .rect(cornerRadius: 3))
    }
}

/// The list of takes as a file, at the end of the day.
struct TakeReport: View {
    let model: AppModel
    let takes: TakeLog
    @State private var isClearing = false

    var body: some View {
        let good = takes.takes.count(where: \.isGood)
        Text("\(takes.takes.count) take\(takes.takes.count == 1 ? "" : "s")" + (good > 0 ? ", \(good) good" : "")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
        HStack {
            Button("Export Camera Report…") { model.askForTakes() }.buttonStyle(FlatButtonStyle(prominent: model.workflow != .everything && !takes.takes.isEmpty)).disabled(takes.takes.isEmpty)
            Spacer()
            Button("Clear…") { isClearing = true }.buttonStyle(FlatButtonStyle()).disabled(takes.takes.isEmpty || model.isRecording)
        }
        .confirmationDialog("Remove all \(takes.takes.count) takes from the list?", isPresented: $isClearing) {
            Button("Remove All", role: .destructive) { takes.removeAll() }
        } message: { Text("Export the camera report first if you still need it. The clips in the camera stay untouched.") }
    }
}
