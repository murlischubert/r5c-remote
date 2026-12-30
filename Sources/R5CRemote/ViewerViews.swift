import CameraCore
import Monitoring
import SwiftUI

/// The picture with guides, tally and status badges.
struct ViewerPane: View {
    @Bindable var model: AppModel
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openWindow) private var openWindow
    @State private var panStart: CGSize?
    @FocusState private var hasKeys: Bool

    private var look: ViewLook {
        var settings = model.viewer
        settings.mirrored = model.isPictureMirrored
        let isLive = model.viewing == .live || model.viewing == .frozen
        return ViewLook(output: .monitor, settings: settings, pan: model.pan, wipe: model.isComparing && model.referenceName != nil ? model.wipe : nil, overlay: !isLive ? nil : model.peeksAtOverlay ? 1 : model.showsOverlay ? model.overlayStrength : nil)
    }

    var body: some View {
        MonitorView(renderer: model.renderer, look: look)
            .overlay { if let image = model.imageSize { guides(image: image) } else { NoPicture(model: model) } }
            .overlay { if case .movie = model.viewing, let player = model.player { MoviePlayerView(player: player).background(.black) } }
            .gesture(DragGesture().onChanged { drag in
                guard model.viewer.zoom != .fit else { return }
                let start = panStart ?? model.pan
                panStart = start
                model.pan = CGSize(width: start.width + drag.translation.width, height: start.height + drag.translation.height)
            }.onEnded { _ in panStart = nil })
            .onTapGesture(count: 2) { if model.hasPicture { model.viewer.zoom = model.viewer.zoom == .fit ? .full : .fit } }
            .overlay {
                // A movie has controls of its own, and nothing may lie over them.
                if model.spot != nil, !model.isShowingMovie, model.film.pick == nil, !model.film.isFraming, let image = model.imageSize {
                    GeometryReader { area in SpotOverlay(model: model, picture: model.viewer.imageRect(image: image, view: area.size, backingScale: displayScale, pan: model.pan)) }
                }
            }
            .overlay {
                if model.viewing == .live, model.focusesByClick || model.showsFocusFrames && !model.focusFrames.isEmpty, model.film.pick == nil, !model.film.isFraming, let image = model.imageSize {
                    GeometryReader { area in FocusOverlay(model: model, picture: model.viewer.imageRect(image: image, view: area.size, backingScale: displayScale, pan: model.pan)) }
                }
            }
            // Above the spot meter, or its edge could not be dragged any more.
            .overlay { if look.wipe != nil, !model.isShowingMovie, let image = model.imageSize { wipeHandle(image: image) } }
            .overlay {
                if model.film.pick != nil || model.film.isFraming, !model.isShowingMovie, let image = model.imageSize {
                    GeometryReader { area in FilmOverlay(model: model, picture: model.viewer.imageRect(image: image, view: area.size, backingScale: displayScale, pan: model.pan)) }.coordinateSpace(.named("film"))
                }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: -16) {
                    if model.isSimulated { badge("SIMULATOR", Theme.accent) }
                    if model.showsPositive { badge("POSITIVE", Theme.text) }
                }
            }
            .overlay(alignment: .top) { notice }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if model.isRecordingOnMac { badge("REC MAC", Theme.record) }
                    if model.isRecording { badge("REC", Theme.record) }
                }
            }
            .overlay { if model.isRecording || model.isRecordingOnMac { Rectangle().strokeBorder(Theme.record, lineWidth: 3).allowsHitTesting(false) } }
            .clipped()
            .modifier(PhotoKeys(model: model, isViewer: true))
            .focused($hasKeys)
            // Arrows and stars work at once for a photo that was opened, but nobody is interrupted while typing.
            .onChange(of: model.viewing) { _, new in if case .item = new, !model.renderer.isTyping { hasKeys = true } }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .bold)).foregroundStyle(.black)
            .padding(.horizontal, 7).padding(.vertical, 3).background(color, in: .rect(cornerRadius: 3)).padding(12)
    }

    /// Anything that could be mistaken for a live picture says so.
    @ViewBuilder private var notice: some View {
        if model.viewing != .live {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Button(model.isLive ? "Back to Live" : "Close") { model.showLive() }.buttonStyle(FlatButtonStyle(prominent: true)).fixedSize()
            }
            .padding(.leading, 12).padding(5).background(Theme.panel.opacity(0.94), in: .rect(cornerRadius: 6)).padding(10)
        } else if model.isStalled {
            badge("NO NEW PICTURES FROM THE SOURCE", Theme.record)
        } else if model.isLiveViewUnexposed {
            // The camera makes the live view, and only shows the exposure in it with exposure simulation.
            HStack(spacing: 10) {
                Image(systemName: "sun.max.trianglebadge.exclamationmark").foregroundStyle(Theme.accent)
                Text("The live view does not show the exposure. The photo will.").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Button("Why?") {
                    model.helpTopic = .liveView
                    openWindow(id: "help")
                }
                .buttonStyle(FlatButtonStyle())
            }
            .padding(.leading, 12).padding(5).background(Theme.panel.opacity(0.94), in: .rect(cornerRadius: 6)).padding(10)
        }
    }

    private var title: String {
        switch model.viewing {
        case .item(let id): model.session.items.first { $0.id == id }?.name ?? "Photo"
        case .movie(let id): model.session.items.first { $0.id == id }?.name ?? "Movie"
        case .flipbook: "Preview at \(model.plan.movie.framesPerSecond) fps"
        default: "Frozen"
        }
    }

    private func wipeHandle(image: CGSize) -> some View {
        GeometryReader { area in
            let picture = model.viewer.imageRect(image: image, view: area.size, backingScale: displayScale, pan: model.pan)
            let x = picture.minX + picture.width * model.wipe
            ZStack {
                Rectangle().fill(.white).frame(width: 1.5)
                Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.black)
                    .frame(width: 26, height: 26).background(.white, in: .circle)
            }
            .frame(width: 30, height: area.size.height).contentShape(.rect).pointerStyle(.columnResize)
            .position(x: min(area.size.width, max(0, x)), y: area.size.height / 2)
            .gesture(DragGesture(coordinateSpace: .named("wipe")).onChanged { model.wipe = min(1, max(0, ($0.location.x - picture.minX) / max(1, picture.width))) })
            .accessibilityLabel("Comparison edge")
        }
        .coordinateSpace(.named("wipe"))
    }

    private func guides(image: CGSize) -> some View {
        let viewer = model.viewer, pan = model.pan
        return Canvas { context, size in
            let picture = viewer.imageRect(image: image, view: size, backingScale: displayScale, pan: pan)
            let frame = viewer.guideRect(in: picture) ?? picture
            let line = GraphicsContext.Shading.color(.white.opacity(0.75))
            if viewer.guide != .off {
                var mask = Path(picture)
                mask.addRect(frame)
                context.fill(mask, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true))
                context.stroke(Path(frame), with: line, lineWidth: 1)
            }
            if viewer.safeAreas {
                for share in [0.93, 0.9] {
                    let inset = (1 - share) / 2
                    context.stroke(Path(frame.insetBy(dx: frame.width * inset, dy: frame.height * inset)), with: line, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                }
            }
            if viewer.thirds {
                var path = Path()
                for part in [1.0 / 3, 2.0 / 3] {
                    path.move(to: CGPoint(x: frame.minX + frame.width * part, y: frame.minY))
                    path.addLine(to: CGPoint(x: frame.minX + frame.width * part, y: frame.maxY))
                    path.move(to: CGPoint(x: frame.minX, y: frame.minY + frame.height * part))
                    path.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + frame.height * part))
                }
                context.stroke(path, with: .color(.white.opacity(0.4)), lineWidth: 1)
            }
            if viewer.crosshair {
                var path = Path()
                path.move(to: CGPoint(x: frame.midX - 14, y: frame.midY))
                path.addLine(to: CGPoint(x: frame.midX + 14, y: frame.midY))
                path.move(to: CGPoint(x: frame.midX, y: frame.midY - 14))
                path.addLine(to: CGPoint(x: frame.midX, y: frame.midY + 14))
                context.stroke(path, with: line, lineWidth: 1)
            }
        }
        .contentShape(.rect)
    }
}

/// Shown without a picture. The guide next to it has the same buttons with an explanation.
private struct NoPicture: View {
    let model: AppModel

    private var side: CameraMode { model.workflow?.mode ?? .photo }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: model.info == nil ? "cable.connector" : "display").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.dim)
            VStack(spacing: 5) {
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                Text(text).font(.system(size: 12)).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            // The guide next to it has the same buttons while its first step is open.
            if !(model.showsTools && model.tool == .guide && [.connect, .picture].contains(model.openStep)) { HStack(spacing: 8) {
                if model.info == nil, model.workflow != .monitor {
                    Button(side == .photo ? "Connect over USB…" : "Connect over Network…") { model.select(connection: side == .photo ? .usbPhoto : .networkVideo) }.buttonStyle(FlatButtonStyle(prominent: true)).disabled(model.connection.isHardware)
                    Button("Simulator") { model.select(connection: side == .photo ? .simulatedPhoto : .simulatedVideo) }.buttonStyle(FlatButtonStyle())
                } else if model.has(.liveView), silentDevice == nil {
                    Button("Show the Live View") { model.select(video: .backend) }.buttonStyle(FlatButtonStyle(prominent: true))
                }
                if !model.devices.isEmpty {
                    Menu("Capture Card…") { ForEach(model.devices) { device in Button(device.name) { model.select(video: .device(device)) } } }.menuStyle(.button).buttonStyle(FlatButtonStyle(prominent: model.workflow == .monitor)).fixedSize()
                }
            } }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.line)
    }

    /// A capture card was chosen, and nothing comes from it.
    private var silentDevice: String? { if case .device(let device) = model.video { device.name } else { nil } }

    private var title: String {
        if model.connection != .none, model.info == nil { return "Connecting…" }
        if let silentDevice { return "No signal from \(silentDevice)" }
        return model.info != nil ? "Connected, but no picture yet" : model.workflow == .monitor ? "No picture" : "No camera yet"
    }

    private var text: String {
        if silentDevice != nil { return "Check the HDMI cable and that the camera is on. If that does not help, choose 1920x1080P under HDMI Output Signal in the menus of the camera, because many cards cannot read other formats." }
        if model.info != nil { return "The live view of the camera starts when you ask for it. A capture card gives a larger picture." }
        if model.workflow == .monitor { return model.devices.isEmpty ? "Connect an HDMI capture card to this Mac, and it appears here." : "Choose the capture card that the camera is connected to." }
        return "Turn the switch of the camera to \(side.title), then connect it. The simulator shows everything without a camera."
    }
}

extension Aid {
    var title: String {
        switch self {
        case .zebra: "Zebra"
        case .skin: "Skin Zebra"
        case .peaking: "Focus Peaking"
        case .focus: "Focus Point"
        case .falseColor: "False Color"
        case .spot: "Spot Meter"
        case .lut: "LUT"
        case .overlay: "Overlay"
        case .freeze: "Freeze Picture"
        case .still: "Grab Still"
        case .compare: "Compare with Reference"
        }
    }

    /// Below the symbol.
    var short: String {
        switch self {
        case .skin: "Skin"
        case .peaking: "Peaking"
        case .focus: "Focus"
        case .falseColor: "False"
        case .spot: "Spot"
        case .freeze: "Freeze"
        case .still: "Still"
        case .compare: "Compare"
        case .zebra, .lut, .overlay: title
        }
    }

    var symbol: String {
        switch self {
        case .zebra: SymbolImage.zebra
        case .skin: "face.smiling"
        case .peaking: "circle.dotted.circle"
        case .focus: "hand.tap"
        case .falseColor: "paintpalette"
        case .spot: "plus.viewfinder"
        case .lut: "camera.filters"
        case .overlay: "square.on.square.intersection.dashed"
        case .freeze: "snowflake"
        case .still: "photo.badge.plus"
        case .compare: "square.split.2x1"
        }
    }

    var shortcut: String {
        switch self {
        case .zebra: "⌥⌘Z"
        case .skin: ""
        case .peaking: "⌥⌘P"
        case .focus: "⌥⌘K"
        case .falseColor: "⌥⌘F"
        case .spot: "⌥⌘X"
        case .lut: "⌥⌘L"
        case .overlay: "⌥⌘G"
        case .freeze: "⌘L"
        case .still: "⌘G"
        case .compare: "⌥⌘C"
        }
    }
}

extension AppModel {
    /// Film with its dull side to the camera is seen from the back, so the live picture is turned around. Photos are when they are developed.
    var isPictureMirrored: Bool { viewing == .live || viewing == .frozen ? isLiveMirrored : viewer.mirrored }
    /// The same for the clean output, which always shows the live picture.
    var isLiveMirrored: Bool { viewer.mirrored != (film.settings.isOn && film.settings.roll.isMirrored) }

    /// On or off, for the bar and the menu below the picture. Grabbing a still is no state, so it is always off.
    func binding(_ aid: Aid) -> Binding<Bool> {
        switch aid {
        case .zebra: Binding(get: { self.options.zebra }, set: { self.options.zebra = $0 })
        case .skin: Binding(get: { self.options.zebraBand }, set: { self.options.zebraBand = $0 })
        case .peaking: Binding(get: { self.options.peaking }, set: { self.options.peaking = $0 })
        case .focus: Binding(get: { self.focusesByClick }, set: { self.focusesByClick = $0 })
        case .falseColor: Binding(get: { self.options.falseColor }, set: { self.options.falseColor = $0 })
        case .spot: Binding(get: { self.spot != nil }, set: { _ in self.toggleSpot() })
        case .lut: Binding(get: { self.activeLUT != nil }, set: { _ in self.toggleLUT() })
        case .overlay: Binding(get: { self.showsOverlay }, set: { self.showsOverlay = $0 })
        case .freeze: Binding(get: { self.viewing == .frozen }, set: { _ in self.toggleFreeze() })
        case .still: Binding(get: { false }, set: { _ in self.grabStill() })
        case .compare: Binding(get: { self.isComparing }, set: { self.isComparing = $0 })
        }
    }

    /// One frame at a time is the point of stop motion and of scanning film, and a second one by accident would only be in the way.
    var offersBurst: Bool { has(.burst) && workflow != .stopMotion && workflow != .film }

    /// The switches below the picture: those of the job, then whatever else is on, because that has to be seen too.
    var shownAids: [Aid] {
        let aids = workflow?.aids ?? Aid.allCases
        return aids + Aid.allCases.filter { !aids.contains($0) && binding($0).wrappedValue }
    }

    /// A movie is played by macOS. What the app measures and grabs is the live picture behind it, which nobody sees.
    var isShowingMovie: Bool { if case .movie = viewing { true } else { false } }
    var canGrabStill: Bool { hasPicture && !isShowingMovie }

    func isAvailable(_ aid: Aid) -> Bool {
        switch aid {
        case .freeze: isLive
        case .still: canGrabStill
        case .spot: !isShowingMovie
        case .focus: canFocusByClick || focusesByClick
        case .compare: referenceName != nil
        default: true
        }
    }
}

/// Aids of the workflow on the left, the main button in the middle, focus and zoom on the right.
struct TransportBar: View {
    @Bindable var model: AppModel

    /// What a narrow window has no room for is in the guide and in the menus as well.
    enum Fit: CaseIterable {
        case everything, withoutNames, withoutFocus, narrow
        var showsNames: Bool { self == .everything }
        var showsFocus: Bool { self == .everything || self == .withoutNames }
        var showsCaption: Bool { self != .narrow }
    }

    var body: some View {
        // The width decides, calculated once. Building all versions to see which one fits would do the work four times, and with every number that changes in the guide.
        GeometryReader { area in
            bar(fit(area.size.width)).frame(width: area.size.width, height: 56)
        }
        .frame(height: 56)
        .background(Theme.panel)
    }

    func fit(_ width: Double) -> Fit { Fit.allCases.first { needed($0) <= width } ?? .narrow }

    /// Room for this version in points, a little more than it takes.
    func needed(_ fit: Fit) -> Double {
        func text(_ text: String, _ size: Double, _ weight: NSFont.Weight = .regular) -> Double { (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width.rounded(.up) }
        func toggle(_ name: String) -> Double { fit.showsNames ? max(38, text(name, 9)) + 8 : 32 }
        let aids = model.shownAids
        var left = aids.reduce(0) { $0 + toggle($1.short) } + toggle("Scopes") + toggle("Photos") + 11
        if aids.count < Aid.allCases.count { left += 30 }
        if !model.showsFilmstrip, model.workflow == .review || model.workspace != .viewer { left += 100 }
        var middle = 0.0
        if model.isSequenceRunning {
            // The times of a long exposure take more room than those of the next photo.
            if case .exposing = model.phase { middle = 36 + 8 + 240 } else { middle = 36 + 8 + 126 }
        } else if model.primary != .none {
            // Next to the round button there is a small one for a burst or a single photo, except for clips.
            let hasSecond = switch model.primary {
            case .clip, .none: false
            case .macRecording: model.has(.stillCapture)
            case .photo, .burst: model.offersBurst
            case .bracket, .stack, .longExposure, .interval: true
            }
            middle = 42 + (hasSecond ? 44 : 0)
            if fit.showsCaption, let caption = model.primaryCaption { middle += 14 + max(text(caption.title, 11, .semibold), text(caption.detail, 10)) }
        }
        if showsMacButton { middle += 14 + 36 + text("Record on Mac", 11, .semibold) }
        let right = 106 + (fit.showsFocus && hasFocusButtons ? 12 + 6 * 25 + 12 + text("Near", 11) + text("Far", 11) : 0)
        return left + middle + right + 2 * 12 + 2 * 12 + 16
    }

    private var hasFocusButtons: Bool { model.has(.focusDrive) && model.workflow != .review && model.workflow != .action }

    /// The same width on both sides keeps the main button in the middle.
    func bar(_ fit: Fit) -> some View {
        HStack(spacing: 12) {
            AidSwitches(model: model, showsNames: fit.showsNames).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 14) {
                MainButtons(model: model, showsCaption: fit.showsCaption)
                if showsMacButton { macButton }
            }
            .fixedSize()
            HStack(spacing: 12) {
                if fit.showsFocus, hasFocusButtons {
                    HStack(spacing: 6) {
                        Text("Near").font(Theme.label).foregroundStyle(Theme.dim)
                        FocusButtons(model: model)
                        Text("Far").font(Theme.label).foregroundStyle(Theme.dim)
                    }
                    .help("Moves the focus of the lens, in three sizes")
                }
                Picker("Zoom", selection: $model.viewer.zoom) { ForEach(ViewerZoom.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    .help("Zoom: drag the picture to move it")
            }
            .fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
    }

    /// Only where a movie of the live picture makes sense, or while one is being recorded.
    private var showsMacButton: Bool {
        if model.isRecordingOnMac { return model.primary != .macRecording }
        switch model.workflow {
        case nil, .everything, .scene, .interview, .slowMotion, .event: return model.primary != .macRecording
        default: return false
        }
    }

    /// Records the incoming picture on the Mac, whatever the camera does.
    private var macButton: some View {
        Button { model.toggleMacRecording() } label: {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: model.isRecordingOnMac ? 2 : 5).fill(Theme.record).frame(width: 10, height: 10)
                Text(model.isRecordingOnMac ? "Stop" : "Record on Mac").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 10).frame(height: 28).background(Theme.raised, in: .capsule).contentShape(.capsule)
            .opacity(model.isLive ? 1 : 0.35)
        }
        .buttonStyle(.plain).disabled(!model.isLive)
        .help(model.isRecordingOnMac ? "Stop recording on this Mac (⌥⌘R)" : model.isLive ? "Record on this Mac (⌥⌘R): \(model.mode == .photo ? "the live view of the camera" : "the incoming picture") as a movie, while the camera keeps working. It records nothing itself." : "Record on this Mac: choose a picture first, Camera live view or a capture card.")
        .accessibilityLabel(model.isRecordingOnMac ? "Stop recording on this Mac" : "Record on this Mac")
    }
}

/// The aids of the job, then whatever else is on. On its own, so that a switch does not lay out the whole bar again.
private struct AidSwitches: View {
    @Bindable var model: AppModel
    /// Names help, and only disappear in a narrow window.
    let showsNames: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(model.shownAids) { aid in AidSwitch(model: model, aid: aid, showsName: showsNames) }
            let shown = model.shownAids, others = Aid.allCases.filter { !shown.contains($0) }
            if !others.isEmpty {
                Menu { ForEach(others) { aid in Toggle(aid.title, isOn: model.binding(aid)).disabled(!model.isAvailable(aid)) } } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13)).foregroundStyle(Theme.dim).frame(width: 28, height: 26).contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("More aids").accessibilityLabel("More aids")
            }
            separator
            IconToggle(title: "Scopes", symbol: "waveform", shortcut: "⌥⌘S", name: showsNames ? "Scopes" : nil, isOn: $model.showsScopes)
            IconToggle(title: "Filmstrip", symbol: "film.stack", shortcut: "⌥⌘B", name: showsNames ? "Photos" : nil, isOn: $model.showsFilmstrip)
            // Its place is in the filmstrip, if there is one.
            if !model.showsFilmstrip, model.workflow == .review || model.workspace != .viewer { WorkspaceSwitch(workspace: $model.workspace).padding(.leading, 6) }
        }
        .fixedSize()
    }

    private var separator: some View { Rectangle().fill(Theme.raised).frame(width: 1, height: 20).padding(.horizontal, 4) }
}

private struct AidSwitch: View {
    let model: AppModel
    let aid: Aid
    let showsName: Bool

    var body: some View {
        IconToggle(title: aid.title, symbol: aid.symbol, shortcut: aid.shortcut, name: showsName ? aid.short : nil, isOn: model.binding(aid)).disabled(!model.isAvailable(aid))
    }
}

/// Moves the focus of the lens in three sizes, nearer on the left and farther on the right.
struct FocusButtons: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(zip(["chevron.left.2", "chevron.left", "minus"], [FocusStepSize.large, .medium, .small])), id: \.0) { drive($0.0, .near, $0.1) }
            ForEach(Array(zip(["plus", "chevron.right", "chevron.right.2"], [FocusStepSize.small, .medium, .large])), id: \.0) { drive($0.0, .far, $0.1) }
        }
        .disabled(!model.isIdle)
        .opacity(model.isIdle ? 1 : 0.35)
    }

    private func drive(_ symbol: String, _ direction: FocusDirection, _ size: FocusStepSize) -> some View {
        let name = "Focus \(direction == .near ? "nearer" : "farther"), \(size == .small ? "fine" : size == .medium ? "medium" : "coarse")"
        return Button { model.driveFocus(direction, size) } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text)
                .frame(width: 24, height: 24).background(Theme.raised, in: .rect(cornerRadius: 3)).contentShape(.rect)
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name)
    }
}

/// The round button does what the workflow is about. Next to it, a small one takes a single photo as a test.
private struct MainButtons: View {
    let model: AppModel
    var showsCaption = true

    var body: some View {
        if model.isSequenceRunning { SequenceButton(model: model) } else {
            switch model.primary {
            case .clip: record(isRunning: model.isRecording, isEnabled: model.canToggleClip, name: model.isRecording ? "Stop the clip in the camera" : "Record a clip in the camera", shortcut: "⌘R") { model.toggleRecording() }
                caption
            case .macRecording: record(isRunning: model.isRecordingOnMac, isEnabled: model.isLive, name: model.isRecordingOnMac ? "Stop recording on this Mac" : "Record on this Mac", shortcut: "⌥⌘R") { model.toggleMacRecording() }
                if model.has(.stillCapture) { testPhoto }
                caption
            case .photo, .burst: ReleaseButtons(model: model)
                caption
            case .bracket, .stack, .longExposure, .interval:
                series
                testPhoto
                caption
            case .none: EmptyView()
            }
        }
    }

    @ViewBuilder private var caption: some View {
        if showsCaption, let caption = model.primaryCaption {
            VStack(alignment: .leading, spacing: 1) {
                Text(caption.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                if !caption.detail.isEmpty { Text(caption.detail).font(.system(size: 10)).foregroundStyle(Theme.dim) }
            }
            .lineLimit(1).fixedSize().accessibilityElement(children: .combine)
        }
    }

    private var symbol: String {
        switch model.primary {
        case .bracket: "plusminus"
        case .stack: "square.stack.3d.down.right.fill"
        case .longExposure: "moon.stars.fill"
        default: "timelapse"
        }
    }

    private var series: some View {
        let isPossible = model.isIdle && model.primaryProblem == nil
        return Button { model.startPrimary() } label: {
            ZStack {
                Circle().strokeBorder(Theme.text, lineWidth: 2)
                Circle().fill(Theme.accent).padding(5)
                Image(systemName: symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
            }
            .frame(width: 42, height: 42).contentShape(.circle).opacity(isPossible ? 1 : 0.35)
        }
        .buttonStyle(.plain).disabled(!isPossible)
        .help(model.primaryProblem ?? "Start: \(model.primaryCaption.map { "\($0.title), \($0.detail)" } ?? "series")")
        .accessibilityLabel("Start the series")
    }

    private var testPhoto: some View {
        Button { model.capture() } label: {
            ZStack {
                Circle().fill(Theme.raised)
                Circle().strokeBorder(Theme.text.opacity(0.85), lineWidth: 1.5).padding(6)
            }
            .frame(width: 30, height: 30).contentShape(.circle).opacity(model.isIdle ? 1 : 0.35)
        }
        .buttonStyle(.plain).disabled(!model.isIdle).help("Take a single photo (⌘↩), for example as a test").accessibilityLabel("Take a single photo")
    }

    private func record(isRunning: Bool, isEnabled: Bool, name: String, shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(Theme.text, lineWidth: 2)
                RoundedRectangle(cornerRadius: isRunning ? 3 : 16).fill(Theme.record).frame(width: isRunning ? 17 : 31, height: isRunning ? 17 : 31)
            }
            .frame(width: 42, height: 42).contentShape(.circle).opacity(isEnabled ? 1 : 0.35)
        }
        .buttonStyle(.plain).disabled(!isEnabled).help("\(name) (\(shortcut))").accessibilityLabel(name)
    }
}

/// The release, and a second button for continuous shooting. Holding the release longer does the same.
private struct ReleaseButtons: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            HoldButton(isEnabled: model.isIdle || model.isBursting, delay: model.offersBurst ? .milliseconds(450) : nil, tap: { model.capture() }, press: { model.beginBurst() }, release: { model.endBurst() }) { isPressed in
                ZStack {
                    Circle().strokeBorder(Theme.text, lineWidth: 2)
                    Circle().fill(model.isBursting ? Theme.accent : Theme.text).padding(isPressed ? 7 : 5)
                }
                .frame(width: 42, height: 42).contentShape(.circle)
            }
            .help(model.offersBurst ? "Take a photo (⌘↩). Hold for continuous shooting." : "Take a photo (⌘↩)")
            .accessibilityLabel("Take a photo").accessibilityAddTraits(.isButton).accessibilityAction { model.capture() }
            if model.offersBurst {
                HoldButton(isEnabled: model.isIdle || model.isBursting, delay: .zero, tap: {}, press: { model.beginBurst() }, release: { model.endBurst() }) { _ in
                    ZStack {
                        Circle().fill(model.isBursting ? Theme.accent : Theme.raised)
                        if model.isBursting {
                            Text("\(model.burstCount)").font(.system(size: 11, weight: .bold).monospacedDigit()).foregroundStyle(.black)
                        } else {
                            Image(systemName: "square.stack.3d.down.forward.fill").font(.system(size: 12)).foregroundStyle(Theme.text)
                        }
                    }
                    .frame(width: 30, height: 30).contentShape(.circle)
                }
                .help("Hold for continuous shooting")
                .accessibilityLabel(model.isBursting ? "Stop continuous shooting" : "Start continuous shooting").accessibilityAddTraits(.isButton)
                .accessibilityAction { if model.isBursting { model.endBurst() } else { model.beginBurst() } }
            }
        }
    }
}

/// The mouse or trackpad button itself, not the events that the app has handled so far.
enum PointerButton {
    /// Replaced in tests, which send their own events.
    @MainActor static var isDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
}

/// Knows how long it is held. Lets go in any case: gesture states are also reset when the system interrupts the gesture.
struct HoldButton<Label: View>: View {
    let isEnabled: Bool
    /// Time until a press counts as held, `nil` for never.
    let delay: Duration?
    let tap: () -> Void
    let press: () -> Void
    let release: () -> Void
    @ViewBuilder let label: (_ isPressed: Bool) -> Label
    @GestureState private var isDown = false
    @State private var isHeld = false
    @State private var isOutside = false

    var body: some View {
        label(isDown).opacity(isEnabled ? 1 : 0.35)
            .gesture(DragGesture(minimumDistance: 0).updating($isDown) { _, state, _ in state = true }
                .onChanged { isOutside = hypot($0.translation.width, $0.translation.height) > 40 })
            .task(id: isDown) {
                guard isDown, isEnabled, let delay else { return }
                guard (try? await Task.sleep(for: delay)) != nil, !Task.isCancelled else { return }
                // A busy app can get here after the button was let go, before it has seen that event. That was a click, not a hold.
                guard delay == .zero || PointerButton.isDown() else { return }
                isHeld = true
                press()
            }
            .onChange(of: isDown) { _, down in
                guard !down else { return }
                if isHeld { release() } else if isEnabled, !isOutside { tap() }
                isHeld = false
                isOutside = false
            }
            .onDisappear { if isHeld { release() } }
    }
}

private struct SequenceButton: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Button { model.cancelSequence() } label: {
                ZStack {
                    Circle().stroke(Theme.raised, lineWidth: 3)
                    Circle().trim(from: 0, to: share).stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                    RoundedRectangle(cornerRadius: 2).fill(Theme.text).frame(width: 12, height: 12)
                }
                .frame(width: 36, height: 36).contentShape(.circle)
            }
            .buttonStyle(.plain).help("Stop the series (⌘.)").accessibilityLabel("Stop the series")
            VStack(alignment: .leading, spacing: 1) {
                Text(model.progress.map { "\($0.completed) of \($0.total)" } ?? "Running").font(Theme.value).foregroundStyle(Theme.text)
                PhaseText(phase: model.phase).font(.system(size: 10))
            }
            .fixedSize()
        }
    }

    private var share: Double { model.progress.map { Double($0.completed) / Double(max(1, $0.total)) } ?? 0 }
}

extension DragGesture.Value {
    /// Far enough to be meant. Taps are recognized this way because SwiftUI drops its own after a second, however busy the app was in that time.
    var isDrag: Bool { hypot(translation.width, translation.height) >= 3 }
}

/// The focus frames of the camera in the colors of its own screen. With the focus point switched on, a click moves it.
private struct FocusOverlay: View {
    let model: AppModel
    /// The picture in the viewer, in points.
    let picture: CGRect
    @State private var pan: CGSize?

    private var isMirrored: Bool { model.isPictureMirrored }

    /// From parts of the picture to points in the viewer, and the same way back.
    private func turned(_ place: CGPoint) -> CGPoint { CGPoint(x: isMirrored ? 1 - place.x : place.x, y: model.viewer.upsideDown ? 1 - place.y : place.y) }

    var body: some View {
        ZStack {
            if model.focusesByClick {
                Color.clear.contentShape(.rect).gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    guard model.viewer.zoom != .fit, pan != nil || value.isDrag else { return }
                    let start = pan ?? model.pan
                    pan = start
                    model.pan = CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height)
                }.onEnded { value in
                    if pan == nil, !value.isDrag { click(value.location) }
                    pan = nil
                })
                    .accessibilityLabel("Focus point. Click in the picture to focus there")
            }
            Canvas { context, _ in
                if model.showsFocusFrames || model.focusesByClick { for frame in model.focusFrames { draw(frame, in: context) } }
                if let target = model.focusTarget {
                    let place = turned(target), center = CGPoint(x: picture.minX + place.x * picture.width, y: picture.minY + place.y * picture.height)
                    let ring = Path(ellipseIn: CGRect(x: center.x - 16, y: center.y - 16, width: 32, height: 32))
                    context.stroke(ring, with: .color(.black.opacity(0.6)), lineWidth: 3.5)
                    context.stroke(ring, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func draw(_ frame: FocusFrame, in context: GraphicsContext) {
        let one = turned(CGPoint(x: frame.rect.minX, y: frame.rect.minY)), two = turned(CGPoint(x: frame.rect.maxX, y: frame.rect.maxY))
        let rect = CGRect(x: picture.minX + min(one.x, two.x) * picture.width, y: picture.minY + min(one.y, two.y) * picture.height, width: abs(one.x - two.x) * picture.width, height: abs(one.y - two.y) * picture.height)
        let path = Path(roundedRect: rect, cornerRadius: 2), color: Color = switch frame.state { case .area: .white; case .focused: Theme.good; case .tracked: Theme.photo }
        // Dark below light, so that it can be seen on every picture.
        context.stroke(path, with: .color(.black.opacity(0.55)), lineWidth: 3.5)
        context.stroke(path, with: .color(color), lineWidth: 1.5)
    }

    private func click(_ place: CGPoint) {
        guard picture.contains(place), picture.width > 0, picture.height > 0 else { return }
        model.focus(at: turned(CGPoint(x: (place.x - picture.minX) / picture.width, y: (place.y - picture.minY) / picture.height)))
    }
}

/// A cross in the picture with what the spot meter reads there. A click anywhere moves it.
private struct SpotOverlay: View {
    let model: AppModel
    /// The picture in the viewer, in points.
    let picture: CGRect

    private var isMirrored: Bool { model.isPictureMirrored }
    /// Where a drag began: on the cross, which then follows, or elsewhere, which moves an enlarged picture.
    @State private var drag: (movesSpot: Bool, pan: CGSize)?

    var body: some View {
        if let spot = model.spot {
            let place = CGPoint(x: picture.minX + (isMirrored ? 1 - spot.x : spot.x) * picture.width, y: picture.minY + (model.viewer.upsideDown ? 1 - spot.y : spot.y) * picture.height)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        guard drag != nil || value.isDrag else { return }
                        let start = drag ?? (model.viewer.zoom == .fit || hypot(value.startLocation.x - place.x, value.startLocation.y - place.y) < 30, model.pan)
                        drag = start
                        if start.movesSpot { move(to: value.location) } else { model.pan = CGSize(width: start.pan.width + value.translation.width, height: start.pan.height + value.translation.height) }
                    }.onEnded { value in
                        if drag == nil { move(to: value.location) }
                        drag = nil
                    })
                Canvas { context, _ in
                    // Dark below light, so that it can be seen on every picture.
                    for (color, width) in [(Color.black.opacity(0.7), 3.5), (.white, 1.5)] {
                        var cross = Path(ellipseIn: CGRect(x: place.x - 11, y: place.y - 11, width: 22, height: 22))
                        for (x, y) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1)] {
                            cross.move(to: CGPoint(x: place.x + x * 11, y: place.y + y * 11))
                            cross.addLine(to: CGPoint(x: place.x + x * 18, y: place.y + y * 18))
                        }
                        context.stroke(cross, with: .color(color), lineWidth: width)
                    }
                }
                .allowsHitTesting(false)
                if let reading = model.spotReading {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reading.text).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                        if let skin = reading.skin { Text(skin).font(.system(size: 10)).foregroundStyle(.white.opacity(0.8)) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5).background(.black.opacity(0.68), in: .rect(cornerRadius: 5)).fixedSize()
                    // Always inside the picture, on the side with more room.
                    .alignmentGuide(.leading) { size in place.x < picture.midX ? -(place.x + 22) : -(place.x - 22 - size.width) }
                    .alignmentGuide(.top) { size in -(place.y - size.height / 2) }
                    .allowsHitTesting(false).accessibilityLabel("Spot meter: \(reading.text)")
                }
            }
        }
    }

    private func move(to place: CGPoint) {
        guard picture.contains(place), picture.width > 0, picture.height > 0 else { return }
        let x = (place.x - picture.minX) / picture.width, y = (place.y - picture.minY) / picture.height
        model.spot = CGPoint(x: isMirrored ? 1 - x : x, y: model.viewer.upsideDown ? 1 - y : y)
    }
}
