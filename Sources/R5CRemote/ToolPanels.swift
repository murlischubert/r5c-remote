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
                        case .shooting: ShootingPanel(model: model)
                        case .film: FilmPanel(model: model)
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

struct CameraPanel: View {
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
                ForEach(group.items) { SettingRow(setting: $0, refused: model.refused[$0.key] ?? [], step: { model.step($0, up: $1) }) { setting, value in model.set(setting, to: value) } }
            }
        }
        .disabled(!model.isIdle)
    }
}

/// Value menu with step buttons on both sides, like a dial on the camera. Values the camera refused are greyed out.
private struct SettingRow: View {
    let setting: CameraSetting
    var refused: Set<String> = []
    let step: (CameraSetting, Bool) -> Void
    let select: (CameraSetting, String) -> Void

    private var choices: [String] { setting.choices.filter { !refused.contains($0) || $0 == setting.value } }

    private func neighbor(_ offset: Int) -> String? {
        guard let index = choices.firstIndex(of: setting.value), choices.indices.contains(index + offset) else { return nil }
        return choices[index + offset]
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

    /// What the setting does, and why it cannot be changed now.
    private var info: String? {
        let text = [SettingHelp.text(for: setting.key), setting.reason.map { "Not available now: \($0)" }, refused.isEmpty ? nil : "The camera did not take: \(refused.sorted().map(setting.format.text).joined(separator: ", ")). These values come back when the mode changes."].compactMap(\.self)
        return text.isEmpty ? nil : text.joined(separator: "\n\n")
    }

    var body: some View {
        Row(label: setting.label, info: info) {
            if setting.isReadOnly {
                HStack(spacing: 4) {
                    if setting.reason != nil { Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(Theme.dim) }
                    Text(setting.displayValue).font(Theme.value).foregroundStyle(setting.reason == nil ? Theme.text : Theme.dim).lineLimit(1)
                }
                .help(setting.reason ?? "")
                .accessibilityElement(children: .combine).accessibilityValue(setting.reason.map { "\(setting.displayValue), locked. \($0)" } ?? setting.displayValue)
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
                        ForEach(setting.choices, id: \.self) { choice in
                            Button { select(setting, choice) } label: {
                                if choice == setting.value { Label(setting.format.text(choice), systemImage: "checkmark") } else { Text(refused.contains(choice) ? "\(setting.format.text(choice)) – not taken by the camera" : setting.format.text(choice)) }
                            }
                            .disabled(refused.contains(choice))
                        }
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
            Row(label: "Levels", info: "Video signals often use 16 for black and 235 for white. If black looks grey and the waveform never gets below about 6%, choose 16–235, and the app stretches the levels before it measures.") {
                Picker("Levels", selection: $model.options.expandsRange) {
                    Text("0–255").tag(false)
                    Text("16–235").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Gamma", info: "The curve of the incoming picture. With Canon Log 3, false color and the marks in the waveform use the levels of log, where middle grey sits at 33%.") {
                Picker("Gamma", selection: $model.options.curve) { ForEach(SignalCurve.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Note("Choose 16–235 if black looks grey and the waveform never gets below about 6%. Choose Canon Log 3 if the camera sends log, so false color marks middle grey at 33% instead of 41%.")
        }
        ToolSection(title: "Zebra") {
            SwitchRow("Show zebra", info: "Stripes over everything brighter than the threshold, measured on the signal before any LUT.", isOn: $model.options.zebra)
            SliderRow(label: "Threshold", value: $model.options.zebraThreshold, range: 50...100, standard: 95, info: "Signal level from which the zebra shows, in percent of the signal from black (0%) to white (100%). 95% warns just before white clips; around 70% marks bright skin.") { "\(Int($0))%" }
        }
        ToolSection(title: "Focus Peaking") {
            SwitchRow("Show peaking", info: "Colours the edges that are in focus. Works on the live picture and on photos.", isOn: $model.options.peaking)
            SliderRow(label: "Sensitivity", value: Binding(get: { Double(300 - model.options.peakingThreshold) },
                                                           set: { model.options.peakingThreshold = 300 - Int($0) }),
                      range: 50...280, standard: 180, info: "A value from 0 to 100 without a unit. Higher values also mark weaker edges. Lower it if too much of the picture lights up.") { "\(Int(($0 - 50) / 2.3))" }
        }
        ToolSection(title: "False Color") {
            SwitchRow("Show false color", info: "Replaces the picture with colours for brightness levels, so exposure can be judged by numbers. The scale below shows which colour means what.", isOn: $model.options.falseColor)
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
            SliderRow(label: "Strength", value: $model.options.lutStrength, range: 0...1, standard: 1, info: "Mixes the picture with and without the LUT, in percent: 100% is the full LUT. Scopes and aids always measure the picture without it.") { "\(Int(($0 * 100).rounded()))%" }
                .disabled(model.activeLUT == nil)
            Note("The LUT only changes the picture on this screen. Zebra, false color and scopes always measure the original signal. It is never written to a recording.")
        }
        ToolSection(title: "Reference Still") {
            Row(label: model.referenceName ?? "None") { Button("Grab Still") { model.grabStill() }.buttonStyle(FlatButtonStyle()).disabled(!model.hasPicture) }
            SwitchRow("Compare", info: "Shows the reference on the left and the live picture on the right. Drag the edge in the viewer.", isOn: $model.isComparing).disabled(model.referenceName == nil)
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
            SwitchRow("Safe areas (93% / 90%)", info: "Lines at 93% and 90% of the frame. Keep titles and important action inside them.", isOn: $model.viewer.safeAreas)
            SwitchRow("Rule of thirds", info: "Divides the frame into thirds as a help for composition.", isOn: $model.viewer.thirds)
            SwitchRow("Center cross", info: "Marks the centre of the frame.", isOn: $model.viewer.crosshair)
        }
        ToolSection(title: "Orientation") {
            SwitchRow("Mirror left and right", info: "For teleprompters and self-portraits. Photos and recordings are not mirrored.", isOn: $model.viewer.mirrored)
            SwitchRow("Turn upside down", info: "For a camera mounted upside down. Photos and recordings are not turned.", isOn: $model.viewer.upsideDown)
        }
        ToolSection(title: "Anamorphic Desqueeze") {
            Picker("Desqueeze", selection: $model.viewer.desqueeze) {
                ForEach(ViewerSettings.desqueezeFactors, id: \.self) { Text($0 == 1 ? "Off" : "\($0.formatted(.number.locale(Locale(identifier: "en_US"))))×").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
        }
    }
}

/// The free space is read again when files have been added or removed.
private struct FreeSpaceKey: Equatable {
    let folder: URL, files: Int, isRecording: Bool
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
            Note("A folder is created for each day. Existing files are never overwritten. To look at other folders, use the grid (⌥⌘2).")
        }
        .task(id: FreeSpaceKey(folder: session.folder, files: session.items.count, isRecording: model.isRecordingOnMac)) { freeBytes = await session.freeBytes() }
        ToolSection(title: "Photos") {
            SwitchRow("Copy new photos to this Mac", info: "Copies every new photo unchanged into the folder of the day, RAW files included. The original always stays on the card.", isOn: $session.copiesPhotos)
            SwitchRow("Show new photos in the viewer", info: "Opens every photo in the viewer as soon as it has arrived, with all aids and scopes. Back to the live picture with ⌘L.", isOn: $session.showsNewPhotos).disabled(!session.copiesPhotos)
            SwitchRow("Ask before deleting a single photo", info: "For several photos the app always asks. Everything goes to the Trash and comes back with ⌘Z.", isOn: Binding(get: { !model.deletesWithoutAsking }, set: { model.deletesWithoutAsking = !$0 }))
            Note("The original always stays on the camera's card. RAW files are copied unchanged. Photos taken with the button on the camera are copied too.")
        }
        ToolSection(title: "Recording on This Mac") {
            Row(label: "Format", info: "Format of recordings on this Mac. HEVC makes small files. ProRes 422 LT is easier to edit, but takes about ten times the space.") {
                Picker("Format", selection: $session.codec) { ForEach(MovieRecorder.Codec.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().controlSize(.small).fixedSize()
            }
            Note("Records the picture as a movie, without LUT and aids, while the camera keeps working: in PHOTO the live view of the camera over USB, or the picture of a capture card. The camera itself records nothing. Choose a sound input in the picture menu for sound. For the full quality, record clips in the camera in VIDEO (Cinema).")
        }
    }
}

extension Color {
    init(_ band: FalseColorBand) {
        self.init(red: Double(band.rgb.r) / 255, green: Double(band.rgb.g) / 255, blue: Double(band.rgb.b) / 255)
    }
}
