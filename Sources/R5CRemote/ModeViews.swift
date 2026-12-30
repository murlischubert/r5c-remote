import BrowserRemote
import CameraCore
import SwiftUI

extension CameraMode {
    /// As printed next to the power switch.
    var title: String { self == .photo ? "PHOTO" : "VIDEO (Cinema)" }
    var color: Color { self == .photo ? Theme.photo : Theme.video }
    var summary: String { self == .photo ? "Stills with the EOS menus, and the live view recorded on this Mac" : "Cinema EOS: clips, angle, log, timecode" }
    var other: CameraMode { self == .photo ? .video : .photo }
}

/// Always visible below the top bar, read from left to right: which side of the camera, which job, and what to do now. In VIDEO, the camera reports on the right.
struct ModeBar: View {
    @Bindable var model: AppModel

    var body: some View {
        let color = model.mode?.color ?? Theme.dim
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                segment(.photo)
                Text("OFF").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim.opacity(0.8)).frame(width: 34)
                segment(.video)
            }
            .frame(height: 20).background(Theme.window, in: .capsule)
            .accessibilityElement(children: .contain).accessibilityLabel("Power switch of the camera")
            WorkflowMenu(model: model)
            if !model.showsHome { hint.layoutPriority(-1) }
            Spacer(minLength: 8)
            if let status = model.cameraStatus { CameraReadout(model: model, status: status, hasTimecode: model.hasTimecode, project: model.project) }
        }
        .padding(.leading, 10).padding(.trailing, 16).frame(height: 34)
        .background { color.opacity(model.mode == nil ? 0.04 : 0.13).background(Theme.panel) }
        .overlay(alignment: .top) { Rectangle().fill(color.opacity(model.mode == nil ? 0.2 : 1)).frame(height: 2) }
    }

    /// The open step in a few words. A click brings the guide back, if another tool covers it.
    @ViewBuilder private var hint: some View {
        if let workflow = model.workflow, let step = model.openStep, let index = workflow.steps.firstIndex(of: step) {
            Button {
                model.showsTools = true
                model.tool = .guide
            } label: {
                HStack(spacing: 7) {
                    HStack(spacing: 3) {
                        ForEach(workflow.steps) { item in Capsule().fill(item == step ? workflow.color : model.state(of: item) == .done ? Theme.good.opacity(0.8) : Theme.dim.opacity(0.35)).frame(width: item == step ? 14 : 6, height: 5) }
                    }
                    Text("\(index + 1) of \(workflow.steps.count) · \(workflow.title(of: step))").font(Theme.label).foregroundStyle(Theme.dim).lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).help(workflow.text(of: step)).accessibilityLabel("Step \(index + 1) of \(workflow.steps.count): \(workflow.title(of: step))")
        }
    }

    private func segment(_ mode: CameraMode) -> some View {
        let isActive = model.mode == mode
        return Button { model.modeGuide = mode } label: {
            Text(mode.title).font(.system(size: 10.5, weight: .bold)).foregroundStyle(isActive ? Color.black : Theme.text)
                .padding(.horizontal, 12).frame(minWidth: 62).frame(height: 20).fixedSize().background(isActive ? mode.color : .clear, in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(isActive ? "This connection works with the switch on \(mode.title)" : "How to turn the camera to \(mode.title)")
        .accessibilityLabel(isActive ? "\(mode.title), in use" : "How to switch to \(mode.title)")
    }
}

/// The job, and all the others. The page with the cards is one click away.
private struct WorkflowMenu: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 1) {
            Button { model.goHome() } label: { Image(systemName: "house.fill").font(.system(size: 10.5)).foregroundStyle(model.showsHome ? Color.black : Theme.text).frame(width: 28, height: 22).background(model.showsHome ? Theme.text : Theme.raised).contentShape(.rect) }
                .buttonStyle(.plain).help("All workflows (⇧⌘H)").accessibilityLabel("All workflows")
            Menu {
                WorkflowItems(model: model)
            } label: {
                HStack(spacing: 6) {
                    if let workflow = model.workflow { Image(systemName: workflow.symbol).font(.system(size: 11)).foregroundStyle(workflow.color) }
                    Text(model.workflow?.title ?? "Choose a workflow").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 9).frame(height: 22).background(Theme.raised).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Workflow: \(model.workflow?.title ?? "none")")
        }
        .clipShape(.rect(cornerRadius: 5))
    }
}

/// All workflows, sorted by the side of the camera. For the menu bar and the bar below the top.
struct WorkflowItems: View {
    let model: AppModel

    var body: some View {
        Section("PHOTO") { items(Workflow.photo) }
        Section("VIDEO (Cinema)") { items(Workflow.video) }
        Section("Both") { items(Workflow.both) }
    }

    private func items(_ workflows: [Workflow]) -> some View {
        ForEach(workflows) { workflow in Toggle(isOn: Binding(get: { model.workflow == workflow && !model.showsHome }, set: { _ in model.begin(workflow) })) { Label(workflow.title, systemImage: workflow.symbol) } }
    }
}

/// On its own, because it runs. Everything around it only changes now and then.
private struct TimecodeText: View {
    let model: AppModel

    var body: some View {
        if let timecode = model.timecode { Text(timecode).font(.system(size: 14, weight: .medium).monospacedDigit()).foregroundStyle(Theme.text).accessibilityLabel("Timecode \(timecode)") }
    }
}

/// Like the top line of the camera's own display.
private struct CameraReadout: View {
    let model: AppModel
    let status: CameraStatus
    let hasTimecode: Bool
    let project: ShootProject

    private var isRecording: Bool { status.recording == .recording }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                if isRecording { Circle().fill(.white).frame(width: 7, height: 7) }
                Text(status.recordingText.isEmpty ? "–" : status.recordingText).font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(isRecording ? .white : Theme.text)
            .padding(.horizontal, 8).frame(height: 18).background(isRecording ? Theme.record : Theme.raised, in: .rect(cornerRadius: 3))
            // The place is measured once, and the numbers run on top of it. Otherwise every frame number would lay out the whole window again.
            if hasTimecode { Text("00:00:00:00").font(.system(size: 14, weight: .medium).monospacedDigit()).hidden().overlay { TimecodeText(model: model).fixedSize() } }
            Text("\(project.frameRate)P\(project.captureRate.map { " · \($0) fps" } ?? "") · \(project.curve.rawValue)").font(Theme.value).foregroundStyle(Theme.dim).help("From the project: \(project.picture.name). The camera does not report these values.")
            if let format = status.format { Text(format).font(Theme.value).foregroundStyle(Theme.dim) }
            ForEach(status.slots) { slot in
                HStack(spacing: 4) {
                    Image(systemName: slot.isSelected ? "sdcard.fill" : "sdcard").font(.system(size: 10))
                    Text("\(slot.name) \(text(slot))").font(Theme.value)
                }
                // The same limits as on the camera: yellow below six minutes, red below one.
                .foregroundStyle(slot.state != .ready ? Theme.dim : slot.minutes.map { $0 < 1 ? Theme.record : $0 < 6 ? Theme.accent : Theme.text } ?? Theme.text)
            }
        }
        .lineLimit(1).fixedSize()
    }

    private func text(_ slot: CameraStatus.Slot) -> String {
        switch slot.state {
        case .ready: slot.minutes.map { "\($0) min" } ?? "ready"
        case .empty: "–"
        case .protected: "locked"
        case .unknown: "?"
        }
    }
}

/// The power switch as seen from behind and above: PHOTO on the left, OFF in the middle, VIDEO on the right.
struct PowerSwitch: View {
    let target: CameraMode
    /// Without the names around it, for small sizes next to a heading.
    var showsNames = true

    var body: some View {
        Canvas { context, size in
            // Small versions shrink as a whole, so the names always fit.
            let scale = showsNames ? min(size.width / 214, size.height / 130) : min(size.width, size.height) / 118, center = CGPoint(x: size.width / 2, y: size.height * (showsNames ? 0.64 : 0.55)), radius = (showsNames ? 44 : 46) * scale
            func point(_ degrees: Double, _ distance: Double) -> CGPoint {
                CGPoint(x: center.x + sin(degrees * .pi / 180) * distance, y: center.y - cos(degrees * .pi / 180) * distance)
            }
            let angle = target == .photo ? -42.0 : 42.0
            for (name, degrees, mode) in [("PHOTO", -42.0, CameraMode?.some(.photo)), ("OFF", 0, nil), ("VIDEO\n(Cinema)", 42, .video)] {
                let isTarget = mode == target
                context.stroke(Path { $0.move(to: point(degrees, radius * 1.1)); $0.addLine(to: point(degrees, radius * 1.22)) }, with: .color(isTarget ? target.color : Theme.dim), lineWidth: 2)
                guard showsNames else { continue }
                context.draw(Text(name).font(.system(size: (isTarget ? 15 : 12) * scale, weight: .bold)).foregroundStyle(isTarget ? target.color : Theme.dim),
                             at: CGPoint(x: point(degrees, radius * 1.55).x + (degrees == 0 ? 0 : degrees > 0 ? 20 : -14) * scale, y: point(degrees, radius * 1.5).y - (degrees > 0 ? 5 : 0) * scale))
            }
            context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), with: .color(Theme.raised))
            context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), with: .color(Theme.dim.opacity(0.6)), lineWidth: 1.5)
            context.stroke(Path { $0.move(to: point(angle + 180, radius * 0.8)); $0.addLine(to: point(angle, radius * 0.8)) },
                           with: .color(Theme.dim), style: StrokeStyle(lineWidth: radius * 0.42, lineCap: .round))
            context.stroke(Path { $0.move(to: point(angle, radius * 0.45)); $0.addLine(to: point(angle, radius * 0.82)) },
                           with: .color(target.color), style: StrokeStyle(lineWidth: max(2, 4 * scale), lineCap: .round))
        }
        .accessibilityElement().accessibilityLabel("Power switch on \(target.title)")
    }
}

/// Step by step from one side of the camera to the other. The order matters, because USB control must end before the switch moves to VIDEO.
struct ModeGuide: View {
    let target: CameraMode
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// Something is connected that does not work in the target mode.
    private var blocks: Bool { model.connection != .none && model.connection.mode != target && !model.isSimulated }

    private var steps: [String] {
        target == .video
            ? ["Turn the power switch on the camera's left shoulder past OFF to VIDEO (Cinema).",
               "Enter the PIN if the camera asks for it. Until then, network and USB stay off.",
               "Wait for STBY at the top of the camera's screen. If you see clips instead, press the MEDIA button to return to CAMERA mode.",
               "With the WFT-R10: the network icon turns white as soon as the connection is ready."]
            : ["Turn the power switch on the camera's left shoulder past OFF to PHOTO.",
               "Enter the password if the camera asks for it.",
               "Turn off Wi-Fi in the camera and connect the USB cable."]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 22) {
                PowerSwitch(target: target).frame(width: 190, height: 150).background(Theme.window, in: .rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Switch the camera to \(target.title)").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("The R5 C is two cameras in one, and only the switch on its body changes between them. No app can turn it, and the app cannot see its position. It relies on what you choose here.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                step(1, target == .video ? "End USB control first. In VIDEO (Cinema) it can freeze the camera until you remove the battery." : "Stop the clip and end the network connection.", isWarning: blocks) {
                    if blocks { Button("Disconnect Now") { model.select(connection: .none) }.buttonStyle(FlatButtonStyle(prominent: true)) } else { done }
                }
                ForEach(Array(steps.enumerated()), id: \.offset) { index, text in step(index + 2, text) { EmptyView() } }
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(FlatButtonStyle()).keyboardShortcut(.cancelAction)
                Button(target == .video ? "Connect over Network…" : "Connect over USB…") {
                    dismiss()
                    model.select(connection: target == .video ? .networkVideo : .usbPhoto)
                }
                .buttonStyle(FlatButtonStyle(prominent: !blocks)).disabled(blocks)
            }
        }
        .padding(22).frame(width: 620).background(Theme.panel).preferredColorScheme(.dark)
    }

    private var done: some View { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).accessibilityLabel("Done") }

    private func step(_ number: Int, _ text: String, isWarning: Bool = false, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.system(size: 11, weight: .bold)).foregroundStyle(.black).frame(width: 19, height: 19).background(isWarning ? Theme.record : target.color, in: .circle)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// Address and login for control in VIDEO mode.
struct NetworkSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var password = ""

    private var access: RemoteAccess? { RemoteAccess(address: model.network.address, user: model.network.user, password: password) }

    var body: some View {
        @Bindable var network = model.network
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 18) {
                PowerSwitch(target: .video).frame(width: 130, height: 104).background(Theme.window, in: .rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 5) {
                    Text("Control in VIDEO (Cinema)").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("Needs the WFT-R10 on the camera, the switch on VIDEO (Cinema), and a network connection setting with Browser Remote. The camera shows its address under Network Settings › IPv4 address name.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 9) {
                field("Address") { TextField("192.168.0.80", text: $network.address) }
                field("User name") { TextField("As set on the camera", text: $network.user) }
                field("Password") { SecureField("As set on the camera", text: $password) }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Toggle("Remember the password in the keychain", isOn: $network.remembersPassword).font(Theme.label).foregroundStyle(Theme.dim)
                }
            }
            Text("The camera accepts one device per user name. Close Canon's page in other browsers first. The connection is not encrypted, so use a network you trust.")
                .font(Theme.label).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Canon's Page…") { if prepare() { openWindow(id: "browser-remote") } }.buttonStyle(FlatButtonStyle()).disabled(access == nil)
                    .help("Canon's own remote page inside the app, in case the connection does not work")
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(FlatButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Connect") { if prepare(), let access { model.connectNetwork(access) } }.buttonStyle(FlatButtonStyle(prominent: true)).keyboardShortcut(.defaultAction).disabled(access == nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(22).frame(width: 560).background(Theme.panel).preferredColorScheme(.dark)
        .onAppear { password = model.network.storedPassword() ?? "" }
    }

    private func prepare() -> Bool {
        guard let access else { return false }
        model.network.store(password: password)
        model.webAccess = access
        dismiss()
        return true
    }

    private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        GridRow {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.text)
            content().autocorrectionDisabled()
        }
    }
}
