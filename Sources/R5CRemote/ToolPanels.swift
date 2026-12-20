import CameraCore
import Monitoring
import SwiftUI

/// Icon strip on the left edge plus the panel of the selected tool.
struct ToolSidebar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                ForEach(Tool.allCases) { tool in
                    Button { model.tool = tool } label: {
                        Image(systemName: tool.symbol).font(.system(size: 15))
                            .frame(width: 36, height: 34)
                            .foregroundStyle(model.tool == tool ? Theme.accent : Theme.dim)
                            .background(model.tool == tool ? Theme.raised : .clear, in: .rect(cornerRadius: 5))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(tool.rawValue)
                    .accessibilityLabel(tool.rawValue)
                    .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.vertical, 8)
            .frame(width: 46)
            .background(Theme.window)
            VStack(spacing: 0) {
                Text(model.tool.rawValue).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).frame(height: 32)
                Hairline()
                ScrollView {
                    VStack(spacing: 0) {
                        switch model.tool {
                        case .camera: CameraPanel(model: model)
                        case .cinema: CinemaPanel(model: model)
                        case .exposure: ExposurePanel(model: model)
                        case .look: LookPanel(model: model)
                        case .framing: FramingPanel(model: model)
                        case .automation: AutomationPanel(model: model)
                        case .session: SessionPanel(model: model)
                        }
                    }
                }
            }
            .frame(width: 272)
            .background(Theme.panel)
        }
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
    }
}

private struct CameraPanel: View {
    let model: AppModel

    private var groups: [(name: String, items: [CameraSetting])] {
        var order: [String] = []
        for setting in model.settings where !order.contains(setting.group) { order.append(setting.group) }
        return order.map { name in (name, model.settings.filter { $0.group == name }) }
    }

    var body: some View {
        if model.settings.isEmpty {
            ToolSection(title: "No camera") { Note("Choose a camera at the top left. The simulator works without any hardware.") }
        }
        ForEach(groups, id: \.name) { group in
            ToolSection(title: group.name) {
                ForEach(group.items) { SettingRow(setting: $0, step: { model.step($0, up: $1) }) { setting, value in model.set(setting, to: value) } }
            }
        }
        .disabled(!model.isIdle)
    }
}

/// Value menu with step buttons on both sides, like a dial on the camera.
private struct SettingRow: View {
    let setting: CameraSetting
    let step: (CameraSetting, Bool) -> Void
    let select: (CameraSetting, String) -> Void

    private func neighbor(_ offset: Int) -> String? {
        guard let index = setting.choices.firstIndex(of: setting.value), setting.choices.indices.contains(index + offset) else { return nil }
        return setting.choices[index + offset]
    }

    private func canMove(_ offset: Int) -> Bool { setting.isStepped || neighbor(offset) != nil }

    private func arrow(_ symbol: String, _ name: String, _ offset: Int) -> some View {
        Button { if setting.isStepped { step(setting, offset > 0) } else { neighbor(offset).map { select(setting, $0) } } } label: {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold)).frame(width: 16, height: 20).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(canMove(offset) ? Theme.dim : Theme.raised)
        .disabled(!canMove(offset))
        .accessibilityLabel("\(name) \(setting.label)")
    }

    var body: some View {
        Row(label: setting.label) {
            if setting.isReadOnly {
                Text(setting.displayValue).font(Theme.value).foregroundStyle(Theme.text).lineLimit(1)
            } else if setting.isStepped {
                HStack(spacing: 2) {
                    arrow("chevron.left", "Lower", -1)
                    Text(setting.displayValue).font(Theme.value).foregroundStyle(Theme.text).lineLimit(1).frame(width: 92, height: 20).background(Theme.window, in: .rect(cornerRadius: 3))
                    arrow("chevron.right", "Higher", 1)
                }
            } else if setting.choices.isEmpty {
                TextSetting(setting: setting, select: select).id(setting.value)
            } else {
                HStack(spacing: 2) {
                    arrow("chevron.left", "Previous", -1)
                    Menu {
                        Picker(setting.label, selection: Binding(get: { setting.value }, set: { select(setting, $0) })) {
                            ForEach(setting.choices, id: \.self) { Text(setting.format.text($0)).tag($0) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } label: {
                        Text(setting.displayValue).font(Theme.value).foregroundStyle(Theme.text).lineLimit(1)
                            .frame(width: 92, height: 20).background(Theme.window, in: .rect(cornerRadius: 3))
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    arrow("chevron.right", "Next", 1)
                }
            }
        }
    }
}

/// Free text such as the copyright line. Sent to the camera with Return.
private struct TextSetting: View {
    let setting: CameraSetting
    let select: (CameraSetting, String) -> Void
    @State private var draft: String

    init(setting: CameraSetting, select: @escaping (CameraSetting, String) -> Void) {
        self.setting = setting
        self.select = select
        _draft = State(initialValue: setting.value)
    }

    var body: some View {
        TextField(setting.label, text: $draft)
            .labelsHidden().textFieldStyle(.plain).font(Theme.value)
            .padding(.horizontal, 6).frame(width: 130, height: 20)
            .background(Theme.window, in: .rect(cornerRadius: 3))
            .onSubmit { if draft != setting.value { select(setting, draft) } }
            .help("Press Return to send to the camera")
    }
}

private struct ExposurePanel: View {
    @Bindable var model: AppModel

    var body: some View {
        ToolSection(title: "Input Signal") {
            Row(label: "Levels") {
                Picker("Levels", selection: $model.options.expandsRange) {
                    Text("0–255").tag(false)
                    Text("16–235").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Gamma") {
                Picker("Gamma", selection: $model.options.curve) { ForEach(SignalCurve.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Note("Choose 16–235 if black looks grey and the waveform never gets below about 6%. Choose Canon Log 3 if the camera sends log, so false color marks middle grey at 33% instead of 41%.")
        }
        ToolSection(title: "Zebra") {
            SwitchRow("Show zebra", isOn: $model.options.zebra)
            SliderRow(label: "Threshold", value: $model.options.zebraThreshold, range: 50...100, standard: 95) { "\(Int($0))%" }
        }
        ToolSection(title: "Focus Peaking") {
            SwitchRow("Show peaking", isOn: $model.options.peaking)
            SliderRow(label: "Sensitivity", value: Binding(get: { Double(300 - model.options.peakingThreshold) },
                                                           set: { model.options.peakingThreshold = 300 - Int($0) }),
                      range: 50...280, standard: 180) { "\(Int(($0 - 50) / 2.3))" }
        }
        ToolSection(title: "False Color") {
            SwitchRow("Show false color", isOn: $model.options.falseColor)
            ForEach(FalseColorBand.bands(for: model.options.curve)) { band in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(band)).frame(width: 22, height: 11)
                    Text(band.label).font(Theme.label).foregroundStyle(Theme.dim)
                    Spacer()
                    Text("\(Int(band.range.lowerBound.rounded()))–\(Int(min(100, band.range.upperBound.rounded())))%").font(Theme.value).foregroundStyle(Theme.dim)
                }
            }
        }
    }
}

private struct LookPanel: View {
    @Bindable var model: AppModel

    private func row(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isActive ? "circle.inset.filled" : "circle").font(.system(size: 10)).foregroundStyle(isActive ? Theme.accent : Theme.dim)
                Text(title).font(Theme.label).foregroundStyle(isActive ? Theme.text : Theme.dim).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            .frame(height: 20).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        ToolSection(title: "Monitor LUT") {
            row("None", isActive: model.activeLUT == nil) { model.apply(lut: nil) }
            row(LUTFile.canonLog3.name, isActive: model.activeLUT == .canonLog3) { model.apply(lut: .canonLog3) }
                .help("A neutral view of Canon Log 3 with Cinema Gamut. Similar to Canon's LUTs, but not the same.")
            ForEach(model.luts) { file in
                row(file.name, isActive: model.activeLUT == file) { model.apply(lut: file) }
                    .contextMenu { Button("Remove from List") { model.remove(lut: file) } }
                    .help(file.path)
            }
            Button("Import LUTs…") { model.isImportingLUT = true }.buttonStyle(FlatButtonStyle())
            SliderRow(label: "Strength", value: $model.options.lutStrength, range: 0...1, standard: 1) { "\(Int(($0 * 100).rounded()))%" }
                .disabled(model.activeLUT == nil)
            Note("The LUT only changes the picture on this screen. Zebra, false color and scopes always measure the original signal. It is never written to a recording.")
        }
        ToolSection(title: "Reference Still") {
            Row(label: model.referenceName ?? "None") { Button("Grab Still") { model.grabStill() }.buttonStyle(FlatButtonStyle()).disabled(!model.hasPicture) }
            SwitchRow("Compare", isOn: $model.isComparing).disabled(model.referenceName == nil)
            Note("A still is saved with the LUT but without aids. Drag the line in the picture to wipe between still and live picture.")
        }
    }
}

private struct FramingPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        ToolSection(title: "Frame Guide") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                ForEach(FrameGuide.allCases) { guide in
                    Button(guide.rawValue) { model.viewer.guide = guide }
                        .buttonStyle(.plain).font(Theme.value)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .foregroundStyle(model.viewer.guide == guide ? Color.black : Theme.text)
                        .background(model.viewer.guide == guide ? Theme.accent : Theme.raised, in: .rect(cornerRadius: 3))
                }
            }
        }
        ToolSection(title: "Markers") {
            SwitchRow("Safe areas (93% / 90%)", isOn: $model.viewer.safeAreas)
            SwitchRow("Rule of thirds", isOn: $model.viewer.thirds)
            SwitchRow("Center cross", isOn: $model.viewer.crosshair)
        }
        ToolSection(title: "Orientation") {
            SwitchRow("Mirror left and right", isOn: $model.viewer.mirrored)
            SwitchRow("Turn upside down", isOn: $model.viewer.upsideDown)
        }
        ToolSection(title: "Anamorphic Desqueeze") {
            Picker("Desqueeze", selection: $model.viewer.desqueeze) {
                ForEach(ViewerSettings.desqueezeFactors, id: \.self) { Text($0 == 1 ? "Off" : "\($0.formatted(.number.locale(Locale(identifier: "en_US"))))×").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
        }
    }
}

private struct AutomationPanel: View {
    @Bindable var model: AppModel

    private static let english = Locale(identifier: "en_US")

    private var bracketSpeeds: String {
        guard let shutter = model.setting(.shutterSpeed), let values = try? model.bracketPlan.values(for: shutter), let first = values.first, let last = values.last else { return "–" }
        return "\(first) to \(last)"
    }

    private var intervalDuration: String {
        Duration.seconds(Double(max(0, model.intervalFrames - 1)) * max(0, model.intervalSeconds))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated).locale(Self.english))
    }

    var body: some View {
        if model.isSequenceRunning {
            ToolSection(title: "Running") {
                ProgressView(value: Double(model.progress?.completed ?? 0), total: Double(max(1, model.progress?.total ?? 1))).tint(Theme.accent)
                Row(label: model.isCancelling ? "Returning to the start…" : "\(model.progress?.completed ?? 0) of \(model.progress?.total ?? 0) frames") {
                    Button(model.isCancelling ? "Skip" : "Cancel") { model.cancelSequence() }.buttonStyle(FlatButtonStyle())
                }
            }
        }
        ToolSection(title: "Focus Stack") {
            NumberField(label: "Frames", value: $model.stackPlan.frameCount, format: .number.locale(Self.english))
            Row(label: "Direction") {
                Picker("Direction", selection: $model.stackPlan.direction) {
                    Text("Near to far").tag(FocusDirection.far)
                    Text("Far to near").tag(FocusDirection.near)
                }
                .labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Step size") {
                Picker("Step size", selection: $model.stackPlan.stepSize) {
                    Text("Fine").tag(FocusStepSize.small)
                    Text("Medium").tag(FocusStepSize.medium)
                    Text("Coarse").tag(FocusStepSize.large)
                }
                .labelsHidden().controlSize(.small).fixedSize()
            }
            NumberField(label: "Steps per frame", value: $model.stackPlan.drivesPerFrame, format: .number.locale(Self.english))
            NumberField(label: "Settle time (s)", value: $model.stackSettleSeconds, format: .number.locale(Self.english))
            SwitchRow("Return to start", isOn: $model.stackPlan.returnToStart)
            if let mode = model.setting(.focusMode)?.value, !mode.localizedCaseInsensitiveContains("manual") {
                Note("AF operation is “\(mode)”. Set it or the lens to manual focus, otherwise the camera may refocus before every photo.")
            }
            Button("Start Focus Stack") { model.startFocusStack() }.buttonStyle(FlatButtonStyle(prominent: true))
                .disabled(!model.has(.stillCapture) || !model.has(.focusDrive) || !model.isIdle)
        }
        ToolSection(title: "Exposure Bracket") {
            Row(label: "Frames") {
                Picker("Frames", selection: $model.bracketPlan.frameCount) { ForEach([3, 5, 7, 9], id: \.self) { Text("\($0)").tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Step in shutter speeds") {
                Stepper(value: $model.bracketPlan.step, in: 1...9) { Text("\(model.bracketPlan.step)").font(Theme.value).foregroundStyle(Theme.text) }.controlSize(.small)
            }
            Row(label: "Shutter") { Text(bracketSpeeds).font(Theme.value).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7) }
            Button("Start Bracket") { model.startBracket() }.buttonStyle(FlatButtonStyle(prominent: true))
                .disabled(!model.has(.stillCapture) || !model.isIdle || bracketSpeeds == "–")
        }
        ToolSection(title: "Interval") {
            NumberField(label: "Frames", value: $model.intervalFrames, format: .number.locale(Self.english))
            NumberField(label: "Interval (s)", value: $model.intervalSeconds, format: .number.locale(Self.english))
            Row(label: "Duration") { Text(intervalDuration).font(Theme.value).foregroundStyle(Theme.text) }
            Button("Start Interval") { model.startInterval() }.buttonStyle(FlatButtonStyle(prominent: true))
                .disabled(!model.has(.stillCapture) || !model.isIdle)
        }
    }
}

private struct SessionPanel: View {
    @Bindable var model: AppModel
    @State private var freeBytes: Int64?

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = model.session.folder
        if panel.runModal() == .OK, let url = panel.url { model.session.folder = url }
    }

    var body: some View {
        @Bindable var session = model.session
        ToolSection(title: "Save To") {
            Text(session.folder.path(percentEncoded: false)).font(Theme.label).foregroundStyle(Theme.text).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
            Row(label: "Free space") { Text(freeBytes.map { $0.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US"))) } ?? "–").font(Theme.value).foregroundStyle(Theme.text) }
            Button("Choose Folder…") { chooseFolder() }.buttonStyle(FlatButtonStyle())
            Note("A folder is created for each day. Existing files are never overwritten.")
        }
        .task(id: session.folder) { freeBytes = await session.freeBytes() }
        ToolSection(title: "Photos") {
            SwitchRow("Copy new photos to this Mac", isOn: $session.copiesPhotos)
            SwitchRow("Show new photos in the viewer", isOn: $session.showsNewPhotos).disabled(!session.copiesPhotos)
            Note("The original always stays on the camera's card. RAW files are copied unchanged.")
        }
        ToolSection(title: "Recording on This Mac") {
            Row(label: "Format") {
                Picker("Format", selection: $session.codec) { ForEach(MovieRecorder.Codec.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().controlSize(.small).fixedSize()
            }
            Note("Records the incoming picture without LUT and aids. Choose a sound input in the picture menu to record sound too. Use it as a proxy or backup; the camera's own recording has the better quality.")
        }
    }
}

extension Color {
    init(_ band: FalseColorBand) {
        self.init(red: Double(band.rgb.r) / 255, green: Double(band.rgb.g) / 255, blue: Double(band.rgb.b) / 255)
    }
}
