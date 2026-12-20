import CameraCore
import SwiftUI

/// Project, studio standards, steps on the camera body, and the slate.
struct CinemaPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.mode == .photo {
            ToolSection(title: "Switch on PHOTO") {
                Note("Cinema functions are on the other side of the camera. Turn its switch to VIDEO to use them.")
                Button("How to Switch…") { model.modeGuide = .video }.buttonStyle(FlatButtonStyle())
            }
        }
        ToolSection(title: "Project") {
            picker("Frame rate", $model.project.frameRate, ShootProject.frameRates) { "\($0)P" }
            picker("Gamma", $model.project.curve, SignalCurve.allCases) { $0 == .rec709 ? "BT.709 Wide DR" : $0.rawValue }
            picker("Format", $model.project.format, ShootProject.formats) { $0 }
            picker("Light", $model.project.light, ShootProject.Light.allCases) { $0.rawValue }
            Row(label: "Base ISO") {
                let base = CinemaValues.baseISO(model.project.sensorCurve)
                Picker("Base ISO", selection: $model.project.usesHighBase) {
                    Text(String(base.low)).tag(false)
                    Text(String(base.high)).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "WB") {
                Picker("White balance", selection: $model.project.kelvin) {
                    Text("5600 K").tag(5600)
                    Text("4300 K").tag(4300)
                    Text("3200 K").tag(3200)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Note(model.connection == .simulatedVideo ? "The simulator follows these values. On a real camera, set frame rate, gamma and format in its menus."
                : "Frame rate, gamma and format can only be set in the menus of the camera. Enter here what you have set there.")
        }
        ToolSection(title: "Studio Standards") { StandardsList(model: model) }
        ToolSection(title: "On the Camera Body") { BodyChecklist(project: $model.project) }
        ToolSection(title: "Slate") { SlateView(model: model, takes: model.takes) }
    }

    private func picker<Value: Hashable>(_ title: String, _ value: Binding<Value>, _ choices: [Value], _ name: @escaping (Value) -> String) -> some View {
        Row(label: title) {
            Picker(title, selection: value) { ForEach(choices, id: \.self) { Text(name($0)).tag($0) } }.labelsHidden().controlSize(.small).frame(maxWidth: 170, alignment: .trailing)
        }
    }
}

private struct StandardsList: View {
    let model: AppModel

    var body: some View {
        let checks = model.info?.mode == .video ? model.studioChecks : []
        if checks.isEmpty {
            Note("Connect a camera in VIDEO mode or start the video simulator to compare its settings with common studio practice.")
        } else {
            ForEach(checks) { check in
                HStack(spacing: 8) {
                    Image(systemName: check.state == .fits ? "checkmark.circle.fill" : "exclamationmark.circle.fill").font(.system(size: 11)).foregroundStyle(check.state == .fits ? Theme.good : Theme.accent)
                    Text(check.title).font(Theme.label).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer(minLength: 4)
                    if check.state == .fits {
                        Text(check.current).font(Theme.value).foregroundStyle(Theme.text)
                    } else {
                        Text("\(check.current) → \(check.target)").font(Theme.value).foregroundStyle(Theme.accent).lineLimit(1).minimumScaleFactor(0.75)
                        Button("Set") { model.apply(check) }.buttonStyle(FlatButtonStyle()).disabled(check.changes.isEmpty || model.isRecording)
                            .help(check.changes.isEmpty ? "The camera does not offer this value over the network with its current settings" : "Set \(check.title) to \(check.target)")
                    }
                }
                .frame(minHeight: 20).help(check.reason)
                .accessibilityElement(children: .contain).accessibilityLabel("\(check.title): \(check.current), standard \(check.target)")
            }
            let open = checks.filter { !$0.changes.isEmpty }.count
            if open > 0 { Button(open == 1 ? "Set 1 Value" : "Set All \(open) Values") { model.applyStudioStandards() }.buttonStyle(FlatButtonStyle(prominent: true)).disabled(model.isRecording) }
            Note(model.isRecording ? "Change settings between takes. The camera's manual advises against new ISO values while recording." : "A starting point that most productions agree on. Point at a line to see the reason.")
        }
    }
}

private struct BodyChecklist: View {
    @Binding var project: ShootProject

    var body: some View {
        ForEach(BodyStep.allCases) { step in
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

private struct SlateView: View {
    let model: AppModel
    @Bindable var takes: TakeLog
    @State private var isClearing = false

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
        HStack {
            Button("Export Camera Report…") { model.askForTakes() }.buttonStyle(FlatButtonStyle()).disabled(takes.takes.isEmpty)
            Spacer()
            Button("Clear…") { isClearing = true }.buttonStyle(FlatButtonStyle()).disabled(takes.takes.isEmpty || model.isRecording)
        }
        .confirmationDialog("Remove all \(takes.takes.count) takes from the list?", isPresented: $isClearing) {
            Button("Remove All", role: .destructive) { takes.removeAll() }
        } message: { Text("Export the camera report first if you still need it. The clips in the camera stay untouched.") }
        Note("Every recording is added by itself, also if it was started on the camera.")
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
