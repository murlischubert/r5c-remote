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
            SpeedChoice(model: model, title: "Speed")
        }
        ToolSection(title: "Suggested Settings") { CheckList(model: model, checks: model.info?.mode == .video ? model.checks : []) { model.applyChecks() } }
        ToolSection(title: "On the Camera Body") { BodyChecklist(steps: BodyStep.allCases.filter { $0 != .speed || model.project.captureRate != nil }, project: $model.project) }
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

/// Speed of Slow & Fast Motion, as far as format and picture allow it.
struct SpeedChoice: View {
    @Bindable var model: AppModel
    let title: String

    var body: some View {
        let frames = SlowMotion.frames(for: model.project.format).map(\.frame)
        Row(label: title, info: "Frames per second that the camera records in Slow & Fast Motion. Suggested shutter angle and light follow it. Autofocus works at 24, 25, 30, 48, 50, 60, 100 and 120.") {
            Picker(title, selection: $model.project.captureRate) {
                Text("Normal").tag(Int?.none)
                ForEach(model.project.captureRates, id: \.self) { rate in Text("\(rate) fps" + (SlowMotion.ratesWithAutofocus.contains(rate) ? "" : ", manual focus")).tag(Int?.some(rate)) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
        if model.project.captureRate != nil || model.workflow == .slowMotion {
            if frames.isEmpty { WarningNote("The manual lists no Slow & Fast Motion for \(model.project.format). Choose another format.") } else {
                Row(label: "Sensor and size", info: "Sensor Mode and Resolution in the menu Recording/Media Setup. They decide about the fastest speed: 8K ends at 60 frames per second, and 4K in Super 35 as well.") {
                    Picker("Sensor and size", selection: $model.project.frame) { ForEach(frames) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
                }
                if model.project.captureRates.isEmpty { WarningNote("There is no slow motion with \(model.project.frame.rawValue) at \(model.project.frameRate)P. Choose a smaller picture.") }
            }
        }
        if let rate = model.project.captureRate, !SlowMotion.ratesWithAutofocus.contains(rate) { WarningNote("No autofocus at \(rate) frames per second. Focus by hand, or choose 60, 100 or 120.") }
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
                if let length = take.duration { Text(Duration.seconds(length.rounded()), format: .time(pattern: .minuteSecond)).font(Theme.value).foregroundStyle(Theme.dim) } else if !model.isRecording || take.id != takes.takes.first?.id { Text("end not seen").font(Theme.label).foregroundStyle(Theme.dim) } else { Text("REC").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.record) }
            }
            .help(take.exposure)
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
