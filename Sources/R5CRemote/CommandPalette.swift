import CameraCore
import SwiftUI

/// One function that can be found by typing.
struct PaletteItem: Identifiable {
    let title: String
    /// Where it lives, for example a tool or a menu.
    let place: String
    let symbol: String
    var shortcut = ""
    /// Other words people use for it.
    var words = ""
    var isEnabled = true
    let run: @MainActor () -> Void
    var id: String { place + title }

    /// What fits best comes first, and the order of the list decides between equals.
    static func matches(_ query: String, in items: [PaletteItem]) -> [PaletteItem] {
        let ranked = items.enumerated().compactMap { index, item in item.rank(query).map { (item, $0, index) } }
        return ranked.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }

    /// How well it fits what was typed, `nil` if it does not. Lower is better.
    func rank(_ query: String) -> Int? {
        let query = query.lowercased().trimmingCharacters(in: .whitespaces), name = title.lowercased()
        guard !query.isEmpty else { return 5 }
        if name.hasPrefix(query) { return 0 }
        if name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(query) }) { return 1 }
        if name.contains(query) { return 2 }
        let rest = (words + " " + place).lowercased()
        // Every word that was typed has to be somewhere.
        return query.split(separator: " ").allSatisfy { (name + " " + rest).contains($0) } ? 3 : nil
    }
}

/// Search for every function of the app. Workflows only show what they need, and this finds the rest.
struct CommandPalette: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var isTyping: Bool

    private var items: [PaletteItem] {
        Array(PaletteItem.matches(query, in: model.paletteItems(openWindow: { openWindow(id: $0) })).prefix(query.isEmpty ? 12 : 40))
    }

    var body: some View {
        let items = items
        ZStack(alignment: .top) {
            Color.black.opacity(0.35).ignoresSafeArea().contentShape(.rect).onTapGesture { model.showsPalette = false }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.dim)
                    TextField("Find a function, a setting or a workflow", text: $query).textFieldStyle(.plain).font(.system(size: 16)).focused($isTyping)
                        .onKeyPress(.downArrow) { move(1, items.count) }
                        .onKeyPress(.upArrow) { move(-1, items.count) }
                        .onKeyPress(.escape) {
                            model.showsPalette = false
                            return .handled
                        }
                        .onSubmit { if items.indices.contains(selected) { run(items[selected]) } }
                }
                .padding(.horizontal, 16).frame(height: 48)
                Hairline()
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                Button { run(item) } label: { row(item, isSelected: index == selected) }.buttonStyle(.plain).id(index).onHover { if $0 { selected = index } }
                            }
                            if items.isEmpty { Text("Nothing found. The help has more words: ⌘?").font(Theme.label).foregroundStyle(Theme.dim).padding(18) }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 380).fixedSize(horizontal: false, vertical: true)
                    .onChange(of: selected) { _, new in reader.scrollTo(new) }
                }
            }
            .frame(width: 560).background(Theme.panel, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12), lineWidth: 1) }
            .shadow(color: .black.opacity(0.5), radius: 24, y: 10).padding(.top, 96)
        }
        .onAppear { isTyping = true }
        .onChange(of: query) { selected = 0 }
    }

    private func row(_ item: PaletteItem, isSelected: Bool) -> some View {
        HStack(spacing: 11) {
            SymbolImage(name: item.symbol).font(.system(size: 13)).foregroundStyle(isSelected ? .black : Theme.dim).frame(width: 20)
            Text(item.title).font(.system(size: 13)).foregroundStyle(isSelected ? .black : Theme.text).lineLimit(1)
            Spacer()
            Text(item.place).font(.system(size: 11)).foregroundStyle(isSelected ? .black.opacity(0.65) : Theme.dim).lineLimit(1)
            if !item.shortcut.isEmpty { Text(item.shortcut).font(.system(size: 11).monospacedDigit()).foregroundStyle(isSelected ? .black.opacity(0.65) : Theme.dim).frame(minWidth: 40, alignment: .trailing) }
        }
        .opacity(item.isEnabled ? 1 : 0.4)
        .padding(.horizontal, 10).frame(height: 30).background(isSelected ? Theme.accent : .clear, in: .rect(cornerRadius: 5)).contentShape(.rect)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func move(_ offset: Int, _ count: Int) -> KeyPress.Result {
        guard count > 0 else { return .handled }
        selected = (selected + offset + count) % count
        return .handled
    }

    private func run(_ item: PaletteItem) {
        guard item.isEnabled else { return NSSound.beep() }
        model.showsPalette = false
        item.run()
    }
}

extension AppModel {
    /// Every function with a name. What is not possible at the moment is listed too, but greyed out.
    func paletteItems(openWindow: @escaping @MainActor (String) -> Void) -> [PaletteItem] {
        func open(_ tool: Tool) {
            showsHome = false
            showsTools = true
            self.tool = tool
        }
        func help(_ topic: HelpTopic?) {
            helpTopic = topic
            openWindow("help")
        }
        var items = Workflow.allCases.map { workflow in
            PaletteItem(title: workflow.title, place: workflow.mode.map { "Workflow, \($0.title)" } ?? "Workflow", symbol: workflow.symbol, words: workflow.promise + " " + workflow.needs.joined(separator: " ") + " " + workflow.otherWords) { [weak self] in self?.begin(workflow) }
        }
        items.append(PaletteItem(title: "All Workflows", place: "Home", symbol: "house", shortcut: "⇧⌘H", words: "start home choose job") { [weak self] in self?.goHome() })
        let toolWords: [Tool: String] = [
            .guide: "steps workflow", .camera: "iso aperture shutter white balance drive af settings", .shooting: "hdr stack burst bulb interval time-lapse star trails long exposure movie",
            .film: "negative slide develop positive scan", .cinema: "project slate take standards clip gamma frame rate", .exposure: "zebra peaking false color spot meter signal levels pq hlg log",
            .look: "lut reference still compare wipe overlay", .framing: "guide safe area thirds anamorphic desqueeze mirror flip", .session: "folder save copy recording codec free space",
        ]
        items += Tool.allCases.filter { $0 != .guide || workflow?.steps.isEmpty == false }.map { tool in PaletteItem(title: tool.rawValue, place: "Tool", symbol: tool.symbol, words: toolWords[tool] ?? "") { open(tool) } }
        items += [
            PaletteItem(title: "Take Photo", place: "Camera", symbol: "camera", shortcut: "⌘↩", words: "release shutter capture", isEnabled: canShoot) { [weak self] in self?.capture() },
            PaletteItem(title: isRecording ? "Stop Clip in Camera" : "Record Clip in Camera", place: "Camera", symbol: "record.circle", shortcut: "⌘R", words: "rec video movie", isEnabled: has(.movieRecording) && canToggleClip) { [weak self] in self?.toggleRecording() },
            PaletteItem(title: isRecordingOnMac ? "Stop Recording on This Mac" : "Record on This Mac", place: "Camera", symbol: "macbook", shortcut: "⌥⌘R", words: "movie live view hdmi prores", isEnabled: isLive) { [weak self] in self?.toggleMacRecording() },
            PaletteItem(title: "Start Exposure Bracket", place: "Series", symbol: "plusminus", shortcut: "⇧⌘E", words: "hdr", isEnabled: canShoot) { [weak self] in self?.startBracket() },
            PaletteItem(title: "Start Focus Bracket", place: "Series", symbol: "square.stack.3d.down.right", shortcut: "⇧⌘F", words: "stack macro", isEnabled: canShoot && (has(.focusDrive) || stacksInCamera)) { [weak self] in self?.startFocusStack() },
            PaletteItem(title: "Start Interval Series", place: "Series", symbol: "timelapse", shortcut: "⌥⌘I", words: "time-lapse star trails", isEnabled: canShoot) { [weak self] in self?.startInterval() },
            PaletteItem(title: "Start Long Exposure", place: "Series", symbol: "moon.stars", words: "bulb night", isEnabled: canShoot && longExposure != nil) { [weak self] in self?.startLongExposure() },
            PaletteItem(title: "Zebra", place: "Monitor", symbol: Aid.zebra.symbol, shortcut: "⌥⌘Z", words: "clipping highlights overexposed") { [weak self] in self?.options.zebra.toggle() },
            PaletteItem(title: "Skin Zebra", place: "Monitor", symbol: Aid.skin.symbol, words: "second zebra face") { [weak self] in self?.options.zebraBand.toggle() },
            PaletteItem(title: "Focus Peaking", place: "Monitor", symbol: Aid.peaking.symbol, shortcut: "⌥⌘P", words: "sharp edges") { [weak self] in self?.options.peaking.toggle() },
            PaletteItem(title: "Focus Point", place: "Monitor", symbol: Aid.focus.symbol, shortcut: "⌥⌘K", words: "touch af click autofocus sharp tap", isEnabled: isAvailable(.focus)) { [weak self] in self?.focusesByClick.toggle() },
            PaletteItem(title: "Focus Frames of the Camera", place: "Monitor", symbol: Aid.focus.symbol, words: "af point eye face tracking") { [weak self] in self?.showsFocusFrames.toggle() },
            PaletteItem(title: "False Color", place: "Monitor", symbol: Aid.falseColor.symbol, shortcut: "⌥⌘F", words: "exposure") { [weak self] in self?.options.falseColor.toggle() },
            PaletteItem(title: "False Color in Stops", place: "Monitor", symbol: Aid.falseColor.symbol, words: "exposure zones el") { [weak self] in
                self?.options.falseColorInStops.toggle()
                self?.options.falseColor = true
            },
            PaletteItem(title: "Spot Meter", place: "Monitor", symbol: Aid.spot.symbol, shortcut: "⌥⌘X", words: "ire nits stops skin measure") { [weak self] in self?.toggleSpot() },
            PaletteItem(title: activeLUT == nil ? "Turn LUT On" : "Turn LUT Off", place: "Monitor", symbol: Aid.lut.symbol, shortcut: "⌥⌘L", words: "look log pq hlg hdr") { [weak self] in self?.toggleLUT() },
            PaletteItem(title: "Overlay", place: "Monitor", symbol: Aid.overlay.symbol, shortcut: "⌥⌘G", words: "ghost onion skin layout last photo") { [weak self] in self?.showsOverlay.toggle() },
            PaletteItem(title: viewing == .live ? "Freeze Picture" : "Back to Live", place: "Monitor", symbol: Aid.freeze.symbol, shortcut: "⌘L", words: "pause", isEnabled: isLive || viewing != .live) { [weak self] in self?.toggleFreeze() },
            PaletteItem(title: "Grab Still", place: "Monitor", symbol: Aid.still.symbol, shortcut: "⌘G", words: "screenshot reference", isEnabled: canGrabStill) { [weak self] in self?.grabStill() },
            PaletteItem(title: "Clean Output Window", place: "Monitor", symbol: "rectangle.on.rectangle", shortcut: "⌥⌘O", words: "second display stream obs client") { openWindow("output") },
            PaletteItem(title: "Vectorscope Zoom", place: "Scopes", symbol: "scope", words: "skin saturation 2x 4x") { [weak self] in self?.zoomVectorscope() },
            PaletteItem(title: "Scopes", place: "View", symbol: "waveform", shortcut: "⌥⌘S", words: "waveform parade vectorscope histogram pq hlg nits") { [weak self] in self?.showsScopes.toggle() },
            PaletteItem(title: "Filmstrip", place: "View", symbol: "film.stack", shortcut: "⌥⌘B", words: "photos browser") { [weak self] in self?.showsFilmstrip.toggle() },
            PaletteItem(title: "Picture Only", place: "View", symbol: "rectangle.inset.filled", shortcut: "⌘T", words: "hide panels tools full") { [weak self] in self?.togglePictureOnly() },
            PaletteItem(title: "Deliver Photos…", place: "Photo", symbol: "square.and.arrow.up", shortcut: "⇧⌘S", words: "export hand over jpeg copy client", isEnabled: hasDeliverable) { [weak self] in self?.askForExport() },
            PaletteItem(title: "Delete Marked Photos…", place: "Photo", symbol: "trash", shortcut: "⌘⌫", words: "trash remove", isEnabled: !chosen.isEmpty) { [weak self] in if let self { askToDelete(chosen) } },
            PaletteItem(title: "Delete Rejected Photos…", place: "Photo", symbol: "trash", words: "trash remove", isEnabled: !rejected.isEmpty) { [weak self] in if let self { askToDelete(rejected) } },
            PaletteItem(title: "Rotate Left", place: "Photo", symbol: "rotate.left", shortcut: "⇧⌘[", words: "turn orientation", isEnabled: !chosen.isEmpty) { [weak self] in if let self { rotate(chosen, by: -1) } },
            PaletteItem(title: "Rotate Right", place: "Photo", symbol: "rotate.right", shortcut: "⇧⌘]", words: "turn orientation", isEnabled: !chosen.isEmpty) { [weak self] in if let self { rotate(chosen, by: 1) } },
            PaletteItem(title: "Develop as Film", place: "Photo", symbol: "film", words: "negative slide positive", isEnabled: !chosen.isEmpty) { [weak self] in if let self { setFilm(chosen, isFilm: true) } },
            PaletteItem(title: "Save Positive", place: "Photo", symbol: "film", shortcut: "⌥⌘E", words: "negative slide export", isEnabled: hasChosenFilm) { [weak self] in if let self { saveFilm(chosen) } },
            PaletteItem(title: "Open Folder…", place: "File", symbol: "folder", shortcut: "⌘O", words: "browse card photos") { [weak self] in self?.chooseFolder() },
            PaletteItem(title: "Find Series by Capture Time", place: "Photo", symbol: "sparkle.magnifyingglass", words: "group bracket burst", isEnabled: !session.groups.isEmpty) { [weak self] in self?.findSeries() },
            PaletteItem(title: "Import LUTs…", place: "Monitor", symbol: "square.and.arrow.down", shortcut: "⇧⌘I", words: "cube") { [weak self] in self?.isImportingLUT = true },
            PaletteItem(title: "Stop Series", place: "Series", symbol: "stop.fill", shortcut: "⌘.", words: "cancel end", isEnabled: isSequenceRunning) { [weak self] in self?.cancelSequence() },
            PaletteItem(title: "Apply Suggested Settings", place: "Camera", symbol: "checkmark.circle", shortcut: "⇧⌘D", words: "suggestions all set", isEnabled: isIdle && !isRecording && !checks.allSatisfy(\.changes.isEmpty)) { [weak self] in self?.applyChecks() },
            PaletteItem(title: "Reload Settings", place: "Camera", symbol: "arrow.clockwise", shortcut: "⇧⌘R", words: "refresh read", isEnabled: info != nil && isIdle) { [weak self] in self?.refreshSettings() },
            PaletteItem(title: "Disconnect", place: "Connection", symbol: "eject", words: "camera off", isEnabled: connection != .none) { [weak self] in self?.select(connection: .none) },
            PaletteItem(title: "Compare with Reference", place: "Monitor", symbol: Aid.compare.symbol, shortcut: "⌥⌘C", words: "wipe still", isEnabled: referenceName != nil) { [weak self] in self?.isComparing.toggle() },
            PaletteItem(title: "Tools", place: "View", symbol: "sidebar.left", shortcut: "⌥⌘T", words: "panel guide hide") { [weak self] in self?.showsTools.toggle() },
            PaletteItem(title: "Check for Updates…", place: "App", symbol: "arrow.down.circle", words: "new version") { [weak self] in self?.checkForUpdates(manually: true) },
            PaletteItem(title: "Save Connection Report…", place: "Camera", symbol: "doc.text", words: "log problem support", isEnabled: !connectionLog.isEmpty) { [weak self] in self?.askForReport() },
            PaletteItem(title: "How to Turn the Switch to PHOTO", place: "Camera", symbol: "camera", words: "power switch mode") { [weak self] in self?.modeGuide = .photo },
            PaletteItem(title: "How to Turn the Switch to VIDEO (Cinema)", place: "Camera", symbol: "video", words: "power switch mode cinema") { [weak self] in self?.modeGuide = .video },
            PaletteItem(title: "Simulator: PHOTO", place: "Connection", symbol: "desktopcomputer", words: "demo try test") { [weak self] in self?.select(connection: .simulatedPhoto) },
            PaletteItem(title: "Simulator: VIDEO (Cinema)", place: "Connection", symbol: "desktopcomputer", words: "demo try test") { [weak self] in self?.select(connection: .simulatedVideo) },
            PaletteItem(title: "Connect over USB…", place: "Connection", symbol: "cable.connector", words: "photo camera") { [weak self] in self?.select(connection: .usbPhoto) },
            PaletteItem(title: "Connect over Network…", place: "Connection", symbol: "network", words: "wft-r10 browser remote cinema video") { [weak self] in self?.select(connection: .networkVideo) },
            PaletteItem(title: "Help", place: "Help", symbol: "questionmark.circle", shortcut: "⌘?", words: "manual documentation") { help(nil) },
        ]
        items += fittingPresets.map { preset in PaletteItem(title: preset.name, place: "Preset", symbol: "slider.horizontal.3", words: preset.summary(settings), isEnabled: info != nil && isIdle && !isRecording) { [weak self] in self?.apply(preset) } }
        items += settings.map { setting in PaletteItem(title: setting.label, place: "Camera setting, \(setting.displayValue)", symbol: "camera.aperture", words: setting.group) { open(.camera) } }
        return items
    }

    func toggleSpot() { spot = spot == nil ? CGPoint(x: 0.5, y: 0.5) : nil }
    func zoomVectorscope() {
        measuring.enlarge()
        showsScopes = true
    }
}
