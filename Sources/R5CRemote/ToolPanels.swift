import CameraCore
import Monitoring
import SwiftUI

/// Tools of the workflow on the left edge, plus the panel of the selected one. The others are under More.
struct ToolSidebar: View {
    @Bindable var model: AppModel

    private var tools: [Tool] {
        let tools = model.workflow?.tools ?? Tool.allCases.filter { $0 != .guide }
        // One that was fetched from the others stays as long as it is open.
        return tools.contains(model.tool) ? tools : tools + [model.tool]
    }

    private var others: [Tool] { Tool.allCases.filter { !tools.contains($0) && $0 != .guide } }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 3) {
                ForEach(tools) { tool in
                    Button { model.tool = tool } label: { face(tool.symbol, tool.short, isSelected: model.tool == tool) }
                        .buttonStyle(.plain).help(tool.rawValue).accessibilityLabel(tool.rawValue).accessibilityAddTraits(model.tool == tool ? .isSelected : [])
                }
                if !others.isEmpty {
                    Menu { ForEach(others) { tool in Button { model.tool = tool } label: { Label(tool.rawValue, systemImage: tool.symbol) } } } label: { face("ellipsis", "More", isSelected: false) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help("Tools that this workflow does not need").accessibilityLabel("More tools")
                }
                Spacer()
                Button { model.showsPalette = true } label: { face("magnifyingglass", "Find", isSelected: false) }.buttonStyle(.plain).help("Find any function (⌘K)").accessibilityLabel("Find a function")
            }
            .padding(.vertical, 8)
            .frame(width: 58)
            .background(Theme.window)
            VStack(spacing: 0) {
                if model.tool != .guide {
                    Text(model.tool.rawValue).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).frame(height: 32)
                    Hairline()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        switch model.tool {
                        case .guide: GuidePanel(model: model)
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
            .frame(width: 288)
            .background(Theme.panel)
        }
    }

    private func face(_ symbol: String, _ name: String, isSelected: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 15)).frame(height: 18)
            Text(name).font(.system(size: 9.5, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(isSelected ? Theme.accent : Theme.text.opacity(0.68))
        .frame(width: 50, height: 42).background(isSelected ? Theme.raised : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Theme.note).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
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
struct SettingRow: View {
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
        ToolSection(title: "Input Signal") { SignalControls(model: model) }
        ToolSection(title: "Spot Meter") { SpotControls(model: model) }
        ToolSection(title: "Zebra") {
            SwitchRow("Show zebra", info: "Stripes over everything brighter than the threshold, measured on the signal before any LUT.", isOn: $model.options.zebra)
            SliderRow(label: "Threshold", value: $model.options.zebraThreshold, range: 50...100, standard: 95, info: "Signal level from which the zebra shows, in percent of the signal from black (0%) to white (100%). 95% warns just before white clips; around 70% marks bright skin.") { "\(Int($0))%" }
            SwitchRow("Second zebra for skin", info: "Light stripes over everything within 5% of a level, leaning to the other side. The R5 C has the same second zebra.", isOn: $model.options.zebraBand)
            SliderRow(label: "Level", value: $model.options.zebraBandLevel, range: 20...95, standard: model.skinLevel, info: "In percent of the signal. Bright skin is about one stop above middle gray: near 60% in Rec.709 and 43% in Canon Log 3. Double-click the label for the level that fits your gamma.") { "\(Int($0))%" }
                .disabled(!model.options.zebraBand)
        }
        ToolSection(title: "Focus Peaking") {
            SwitchRow("Show peaking", info: "Colors the edges that are in focus. Works on the live picture and on photos.", isOn: $model.options.peaking)
            SliderRow(label: "Sensitivity", value: Binding(get: { Double(300 - model.options.peakingThreshold) },
                                                           set: { model.options.peakingThreshold = 300 - Int($0) }),
                      range: 50...280, standard: 180, info: "A value from 0 to 100 without a unit. Higher values also mark weaker edges. Lower it if too much of the picture lights up.") { "\(Int(($0 - 50) / 2.3))" }
        }
        ToolSection(title: "False Color") {
            SwitchRow("Show false color", info: "Replaces the picture with colors for brightness levels, so exposure can be judged by numbers. The scale below shows which color means what.", isOn: $model.options.falseColor)
            Picker("Scale", selection: $model.options.falseColorInStops) {
                Text("Levels").tag(false)
                Text("Stops").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).help("Levels: a few important ones. Stops: one color for each stop from middle gray.")
            FalseColorLegend(options: model.shownOptions)
        }
    }
}

struct FalseColorLegend: View {
    let options: AnalysisOptions

    var body: some View {
        ForEach(options.falseColorInStops ? options.bands.reversed() : options.bands) { band in
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(Color(band)).frame(width: 22, height: 11).overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.dim.opacity(0.35), lineWidth: 0.5) }
                Text(options.falseColorInStops && Int(band.label.dropFirst()) != nil ? "\(band.label) stop\(abs(Int(band.label.dropFirst()) ?? 2) == 1 ? "" : "s")" : band.label).font(Theme.label).foregroundStyle(Theme.dim)
                Spacer()
                Text("\(Int(max(0, band.range.lowerBound).rounded()))–\(Int(min(100, band.range.upperBound.rounded())))%").font(Theme.value).foregroundStyle(Theme.dim)
            }
        }
    }
}

/// What the source sends. Everything that measures relies on it.
struct SignalControls: View {
    @Bindable var model: AppModel

    var body: some View {
        Row(label: "Signal", info: "Gamma and color space of the incoming picture. Log and HDR put middle gray at other levels: 33% in Canon Log 3, 38% in PQ and HLG, 41% in Rec.709. False color, zebra, spot meter and scopes follow this.") {
            Picker("Signal", selection: Binding(get: { ShootProject.Picture(curve: model.options.curve, space: model.options.space) }, set: { model.choose(signal: $0) })) { ForEach(ShootProject.pictures) { Text($0.signalName).tag($0) } }
                .labelsHidden().controlSize(.small).frame(maxWidth: 190, alignment: .trailing)
        }
        Row(label: "Levels", info: "Video signals often use 16 for black and 235 for white. If black looks gray and the waveform never gets below about 6%, choose 16–235, and the app stretches the levels before it measures.") {
            Picker("Levels", selection: $model.options.expandsRange) {
                Text("0–255").tag(false)
                Text("16–235").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
        }
        if model.options.curve.needsViewingLUT, model.activeLUT == nil {
            Button("Show It with a Viewing LUT") { model.toggleLUT() }.buttonStyle(FlatButtonStyle()).help("Without one, log looks pale and HDR looks dark on this screen")
        }
    }
}

private struct LookPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        ToolSection(title: "Monitor LUT") {
            LUTList(model: model)
            SliderRow(label: "Strength", value: $model.options.lutStrength, range: 0...1, standard: 1, info: "Mixes the picture with and without the LUT, in percent: 100% is the full LUT.") { "\(Int(($0 * 100).rounded()))%" }
                .disabled(model.activeLUT == nil)
            Note("The LUT only changes the picture on your screens, never a recording. Zebra, false color and waveform measure the signal without it. The vectorscope shows the colors with it; its menu can change that.")
        }
        ToolSection(title: "Reference Still") { ReferenceControls(model: model) }
        ToolSection(title: "Overlay") { OverlayControls(model: model) }
    }
}

struct ReferenceControls: View {
    @Bindable var model: AppModel

    var body: some View {
        Row(label: model.referenceName ?? "No reference", info: "A still of this scene, to match light and framing later. It is saved with the LUT but without aids.") { Button("Grab Still") { model.grabStill() }.buttonStyle(FlatButtonStyle()).disabled(!model.hasPicture) }
        SwitchRow("Compare", info: "Shows the reference on the left and the live picture on the right. Drag the edge in the viewer.", isOn: $model.isComparing).disabled(model.referenceName == nil)
    }
}

/// The built-in LUT that fits the signal, and the imported ones.
struct LUTList: View {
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
        .buttonStyle(.plain).accessibilityAddTraits(isActive ? .isSelected : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("None", isActive: model.activeLUT == nil) { model.apply(lut: nil) }
            // Only the one that fits. Any other would show wrong colors.
            if let fitting = LUTFile.viewing(model.options.curve, model.options.space) {
                row(fitting.name, isActive: model.activeLUT == fitting) { model.apply(lut: fitting) }.help("A neutral view of this signal, calculated by the app. Similar to Canon's LUTs, but not the same.")
            }
            ForEach(model.luts) { file in
                row(file.name, isActive: model.activeLUT == file) { model.apply(lut: file) }
                    .contextMenu { Button("Remove from List") { model.remove(lut: file) } }
                    .help(file.path)
            }
        }
        Button("Import LUTs…") { model.isImportingLUT = true }.buttonStyle(FlatButtonStyle())
    }
}

/// Shapes of the finished picture.
struct FrameGuideGrid: View {
    @Binding var viewer: ViewerSettings
    var mode: CameraMode?

    /// The one in use is always there, also if it was chosen on the other side of the camera.
    private var choices: [FrameGuide] {
        let fitting = FrameGuide.choices(for: mode)
        return fitting.contains(viewer.guide) ? fitting : fitting + [viewer.guide]
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
            ForEach(choices) { guide in
                Button { viewer.guide = guide } label: {
                    Text(guide.rawValue).font(Theme.value).frame(maxWidth: .infinity, minHeight: 24)
                        .foregroundStyle(viewer.guide == guide ? Color.black : Theme.text)
                        .background(viewer.guide == guide ? Theme.accent : Theme.raised, in: .rect(cornerRadius: 3)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(viewer.guide == guide ? .isSelected : [])
            }
        }
    }
}

private struct FramingPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        ToolSection(title: "Frame Guide") { FrameGuideGrid(viewer: $model.viewer, mode: model.mode ?? model.workflow?.mode) }
        ToolSection(title: "Markers") {
            SwitchRow("Safe areas (93% / 90%)", info: "Lines at 93% and 90% of the frame. Keep titles and important action inside them.", isOn: $model.viewer.safeAreas)
            SwitchRow("Rule of thirds", info: "Divides the frame into thirds as a help for composition.", isOn: $model.viewer.thirds)
            SwitchRow("Center cross", info: "Marks the center of the frame.", isOn: $model.viewer.crosshair)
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
        if panel.runModal() == .OK, let url = panel.url {
            model.session.folder = url
            // The second copies may be in the way of the new folder.
            if let second = model.secondCopies.folder { model.useSecondFolder(second) }
        }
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
            FileNamingControls(session: session).disabled(!session.copiesPhotos)
            SwitchRow("Show new photos in the viewer", info: "Opens every photo in the viewer as soon as it has arrived, with all aids and scopes. In Studio & Portrait it is on from the start. Back to the live picture with ⌘L.", isOn: $session.showsNewPhotos).disabled(!session.copiesPhotos)
            SwitchRow("Ask before deleting a single photo", info: "For several photos the app always asks. Everything goes to the Trash and comes back with ⌘Z.", isOn: Binding(get: { !model.deletesWithoutAsking }, set: { model.deletesWithoutAsking = !$0 }))
            Note("The original always stays on the camera's card. RAW files are copied unchanged. Photos taken with the button on the camera are copied too.")
        }
        ToolSection(title: "Second Copy", info: "A backup while you shoot: every photo that arrives, every still and every recording is copied to a second folder too, into the same folders of the day. Merged pictures, movies and positives are not, and neither are stars, turns, series and film recipes. The app never changes or deletes these copies, also when you delete the photo here. If the drive is missing, the photos wait for it, also over a restart.") { SecondCopyControls(model: model) }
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
