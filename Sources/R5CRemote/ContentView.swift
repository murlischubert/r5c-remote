import CameraCore
import Monitoring
import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            ModeBar(model: model)
            Hairline()
            if model.showsHome {
                HomeView(model: model)
                // Whatever is running can always be stopped.
                if model.isSequenceRunning || model.isRecording || model.isRecordingOnMac {
                    Hairline()
                    TransportBar(model: model)
                }
            } else { HStack(spacing: 0) {
                if model.showsTools {
                    ToolSidebar(model: model)
                    Rectangle().fill(Theme.line).frame(width: 1)
                }
                GeometryReader { area in
                    VStack(spacing: 0) {
                        switch model.workspace {
                        case .viewer: ViewerPane(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
                        case .grid: GridPane(model: model)
                        case .series: SeriesPane(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        Hairline()
                        TransportBar(model: model)
                        if model.showsFilmstrip { Filmstrip(model: model) }
                        // Scopes that were made tall in a large window leave room for the picture in a small one.
                        if model.showsScopes { ScopesArea(model: model, limit: area.size.height - 56 - (!model.showsFilmstrip ? 0 : model.workspace == .grid ? 29 : 164) - 170) }
                    }
                    .frame(width: area.size.width, height: area.size.height)
                }
            } }
            Hairline()
            StatusBar(model: model)
        }
        .frame(minWidth: 1180, minHeight: 700)
        .ignoresSafeArea(edges: .top)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .alert("Something went wrong", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK") {}
            if let topic = model.errorTopic {
                Button("Show Help") {
                    model.helpTopic = topic
                    openWindow(id: "help")
                }
            }
        } message: {
            Text(model.errorText ?? "")
        }
        .alert(model.notice?.title ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.notice?.text ?? "")
        }
        .overlay { if model.showsPalette { CommandPalette(model: model) } }
        .sheet(item: $model.exportRequest) { ExportSheet(model: model, request: $0, settings: model.exportSettings) }
        .sheet(item: $model.movieRequest) { MovieSheet(model: model, request: $0) }
        .sheet(item: $model.modeGuide) { ModeGuide(target: $0, model: model) }
        .sheet(isPresented: $model.isConnectingNetwork) { NetworkSheet(model: model) }
        .alert("Is the switch on PHOTO?", isPresented: $model.isConfirmingUSB) {
            Button("It's on PHOTO, Connect") { model.connectConfirmedUSB() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Check the power switch on the camera. In VIDEO (Cinema), USB control can freeze the EOS R5 C until you remove the battery." + (model.usbWarning.map { "\n\n" + $0 } ?? ""))
        }
        .modifier(UpdateAlerts(model: model))
        .fileImporter(isPresented: $model.isImportingLUT, allowedContentTypes: [.init(filenameExtension: "cube") ?? .data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): model.importLUTs(urls)
            case .failure(let error): model.report(error)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.pathExtension.lowercased() == "cube" }
            model.importLUTs(files)
            return !files.isEmpty
        }
        .confirmationDialog(deletionTitle, isPresented: Binding(get: { model.deletion != nil }, set: { if !$0 { model.deletion = nil } }), presenting: model.deletion) { request in
            Button("Move to Trash", role: .destructive) { model.confirm(request) }
            if request.results > 0 { Button("Delete Photos, Keep Merged Results") { model.confirm(request, keepingResults: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text("\(request.files) file\(request.files == 1 ? "" : "s") on this Mac\(request.bytes.map { ", " + $0.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US"))) } ?? ""). You can undo this with ⌘Z. Photos on the camera's card are not touched.")
        }
        .dialogSuppressionToggle("Delete single photos without asking", isSuppressed: $model.deletesWithoutAsking)
        .onAppear {
            model.undoManager = undoManager
            model.begin()
        }
        .onChange(of: undoManager) { _, new in model.undoManager = new }
    }

    private var deletionTitle: String {
        guard let request = model.deletion else { return "" }
        let photos = request.photos.count, results = request.results
        return "Move \(photos) \(photos == 1 ? "item" : "items")\(results > 0 ? " and \(results) merged result\(results == 1 ? "" : "s")" : "") to the Trash?"
    }
}

/// A new version: the choice, and what to do once it is loaded. Apart from the window, because the compiler gives up on too many alerts in one place.
private struct UpdateAlerts: ViewModifier {
    @Bindable var model: AppModel

    func body(content: Content) -> some View {
        content
            .alert("A new version of R5C Remote is available", isPresented: Binding(get: { model.updateNotice != nil }, set: { if !$0 { model.updateNotice = nil } }), presenting: model.updateNotice) { update in
                Button("Download Update") { model.download(update) }
                Button("What's New") { model.showNews(of: update) }
                Button("Skip This Version") { model.skip(update) }
                Button("Later", role: .cancel) {}
            } message: { update in
                Text("Version \(update.version.description) is on GitHub, and you have \(update.running.description). The app loads it into your Downloads folder, compares it with GitHub's checksum and opens it. Nothing is installed by itself.")
            }
            .alert("The new version is ready", isPresented: Binding(get: { model.readyUpdate != nil }, set: { if !$0 { model.readyUpdate = nil } }), presenting: model.readyUpdate) { _ in
                Button("Quit R5C Remote") { NSApp.terminate(nil) }
                Button("Later", role: .cancel) {}
            } message: { ready in
                Text("“\(ready.file.lastPathComponent)” is checked and open. Quit R5C Remote, drag the new app into the Applications folder and choose Replace. Settings and photos stay as they are. The first time, macOS asks as with every download: open System Settings › Privacy & Security and click Open Anyway.")
            }
    }
}

/// Connections on the left, exposure read-outs in the middle, power and time on the right.
struct TopBar: View {
    let model: AppModel

    var body: some View {
        ZStack {
            HStack(spacing: 22) {
                readout("ISO", .iso)
                readout("SHUTTER", .shutterSpeed)
                readout(model.mode == .photo ? "APERTURE" : "IRIS", .aperture)
                // With a fixed temperature, the number says more than the word “Kelvin”.
                readout("WB", model.mode == .video && model.setting(.whiteBalance)?.value == "kelvin" ? .colorTemperature : .whiteBalance)
            }
            HStack(spacing: 8) {
                source("Camera", symbol: "camera", value: model.connection.shortLabel) {
                    ForEach(ConnectionChoice.allCases) { choice in Button(choice.label) { model.select(connection: choice) } }
                }
                source("Picture", symbol: "display", value: videoLabel) {
                    Button("No picture") { model.select(video: .none) }
                    if model.has(.liveView) { Button("Camera live view") { model.select(video: .backend) } }
                    ForEach(model.devices) { device in Button(device.name) { model.select(video: .device(device)) } }
                    Divider()
                    Picker("Sound", selection: Binding(get: { model.audio }, set: { model.select(audio: $0) })) {
                        Text("Off").tag(CaptureDeviceSource.Device?.none)
                        ForEach(model.audioDevices) { Text($0.name).tag(CaptureDeviceSource.Device?.some($0)) }
                    }
                }
                Spacer()
                if let start = model.recordingStart ?? model.macRecordingStart {
                    RecordingClock(start: start)
                }
                if let share = model.updateProgress {
                    Label("Loading \(Int((share * 100).rounded()))%", systemImage: "arrow.down.circle").font(Theme.value.monospacedDigit()).foregroundStyle(Theme.accent).help("Loads the new version of R5C Remote into your Downloads folder")
                } else if let update = model.availableUpdate {
                    // A note, not a question: it must never interrupt a shoot.
                    Button { model.updateNotice = update } label: {
                        Label("Update \(update.version.description)", systemImage: "arrow.down.circle.fill")
                            .font(Theme.value).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("A new version of R5C Remote is on GitHub. Click to load it. Nothing is installed by itself.")
                }
                if let battery = model.setting(.battery) {
                    Label(battery.value, systemImage: batterySymbol(battery.value)).font(Theme.value).padding(.leading, 8)
                        .foregroundStyle(level(battery.value).map { $0 <= 20 } == true ? Theme.record : Theme.dim)
                }
            }
        }
        .padding(.leading, 84)
        .padding(.trailing, 16)
        .frame(height: 54)
        .background { Theme.panel.gesture(WindowDragGesture()) }
    }

    /// Percent, if the camera reports a number and not just “Low”.
    private func level(_ text: String) -> Int? { Int(text.prefix { $0.isNumber }) }

    private func batterySymbol(_ text: String) -> String {
        switch level(text) ?? 100 {
        case ...10: "battery.0percent"
        case ...35: "battery.25percent"
        case ...60: "battery.50percent"
        case ...85: "battery.75percent"
        default: "battery.100percent"
        }
    }

    private var videoLabel: String {
        model.videoName
    }

    private func source(_ title: String, symbol: String, value: String, @ViewBuilder items: () -> some View) -> some View {
        Menu(content: items) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11))
                Text(value).font(Theme.label).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 9).frame(height: 26)
            .background(Theme.raised, in: .rect(cornerRadius: 4))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("\(title): \(value)")
    }

    private func readout(_ title: String, _ key: SettingKey) -> some View {
        let setting = model.setting(key)
        let face = VStack(spacing: 1) {
            Text(title).font(Theme.caption).foregroundStyle(Theme.dim)
            HStack(spacing: 4) {
                Text(setting?.displayValue ?? "–").font(.system(size: 17, weight: .medium).monospacedDigit()).foregroundStyle(setting == nil || setting?.reason != nil ? Theme.dim : Theme.text)
                if setting?.reason != nil { Image(systemName: "lock.fill").font(.system(size: 8.5)).foregroundStyle(Theme.dim) }
            }
        }
        .frame(minWidth: 64).contentShape(.rect)
        return Group {
            if let setting, !setting.isReadOnly {
                Menu {
                    Picker(title, selection: Binding(get: { setting.value }, set: { model.set(setting, to: $0) })) {
                        ForEach(setting.choices, id: \.self) { Text(setting.format.text($0)).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                    if setting.isStepped {
                        Button("One Step Higher") { model.step(setting, up: true) }
                        Button("One Step Lower") { model.step(setting, up: false) }
                    }
                } label: { face }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(!model.isIdle)
            } else {
                face.help(setting?.reason ?? "")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension AppModel {
    var videoName: String {
        switch video {
        case .none: "No picture"
        case .backend: "Camera live view"
        case .device(let device): device.name
        }
    }
}

/// How long the recording has been running.
private struct RecordingClock: View {
    let start: Date
    private static let font = Font.system(size: 17, weight: .medium).monospacedDigit()

    var body: some View {
        Ticker(from: start, every: 1) { now in
            Text(Duration.seconds(max(0, now.timeIntervalSince(start))), format: .time(pattern: .hourMinuteSecond(padHourToLength: 2))).font(Self.font).foregroundStyle(Theme.record)
        }
    }
}

struct StatusBar: View {
    let model: AppModel

    private var signal: String {
        guard let size = model.imageSize else { return "No signal" }
        guard model.viewing == .live else { return "\(Int(size.width)) × \(Int(size.height)) · still" }
        let rate = model.framesPerSecond.map { String(format: " · %.1f fps", $0) } ?? ""
        return "\(Int(size.width)) × \(Int(size.height))\(rate)"
    }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle().fill(model.info == nil ? Theme.dim : Theme.good).frame(width: 6, height: 6)
                Text(model.status).lineLimit(1)
            }
            Spacer()
            if let scopes = model.scopes {
                Text(String(format: "Clipped %.1f%%", scopes.clippedPercent)).foregroundStyle(scopes.clippedPercent >= 1 ? Theme.accent : Theme.dim)
            }
            Text(signal)
        }
        .font(Theme.value).foregroundStyle(Theme.dim)
        .padding(.horizontal, 12).frame(height: 24)
        .background(Theme.panel)
    }
}
