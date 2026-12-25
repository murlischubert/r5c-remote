import CameraCore
import Monitoring
import SwiftUI

/// The picture with guides, tally and status badges.
struct ViewerPane: View {
    @Bindable var model: AppModel
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openWindow) private var openWindow
    @State private var panStart: CGSize?

    private var look: ViewLook {
        var settings = model.viewer
        // Film with its dull side to the camera is seen from the back. Photos are turned around when they are developed.
        if model.film.settings.isOn, model.film.settings.roll.isMirrored, model.viewing == .live || model.viewing == .frozen { settings.mirrored.toggle() }
        return ViewLook(output: .monitor, settings: settings, pan: model.pan, wipe: model.isComparing && model.referenceName != nil ? model.wipe : nil)
    }

    var body: some View {
        MonitorView(renderer: model.renderer, look: look)
            .overlay { if let image = model.imageSize { guides(image: image) } else { StartPanel(model: model) } }
            .overlay { if case .movie = model.viewing, let player = model.player { MoviePlayerView(player: player).background(.black) } }
            .gesture(DragGesture().onChanged { drag in
                guard model.viewer.zoom != .fit else { return }
                let start = panStart ?? model.pan
                panStart = start
                model.pan = CGSize(width: start.width + drag.translation.width, height: start.height + drag.translation.height)
            }.onEnded { _ in panStart = nil })
            .onTapGesture(count: 2) { if model.hasPicture { model.viewer.zoom = model.viewer.zoom == .fit ? .full : .fit } }
            .overlay { if look.wipe != nil, let image = model.imageSize { wipeHandle(image: image) } }
            .overlay {
                if model.film.pick != nil || model.film.isFraming, let image = model.imageSize {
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

/// Shown without a picture: both sides of the camera with the ways to connect to each, and the simulators.
private struct StartPanel: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 5) {
                    Text("No Signal").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("Which side of the camera do you work with? The power switch on its body decides what is possible.").font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                HStack(alignment: .top, spacing: 14) {
                    side(.photo, control: "Settings, release, RAW copies and stacking over USB. Record the live view on this Mac.") {
                        Button("Connect over USB…") { model.select(connection: .usbPhoto) }.buttonStyle(FlatButtonStyle()).disabled(model.connection == .usbPhoto)
                        Button("Simulator") { model.select(connection: .simulatedPhoto) }.buttonStyle(FlatButtonStyle(prominent: true))
                    }
                    side(.video, control: "Clips, angle, base ISO, Kelvin and timecode over the WFT-R10") {
                        Button("Connect over Network…") { model.select(connection: .networkVideo) }.buttonStyle(FlatButtonStyle()).disabled(model.connection == .networkVideo)
                        Button("Simulator") { model.select(connection: .simulatedVideo) }.buttonStyle(FlatButtonStyle(prominent: true))
                    }
                }
                HStack(spacing: 12) {
                    Image(systemName: "display").font(.system(size: 18, weight: .light)).foregroundStyle(Theme.text)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Picture from an HDMI capture card").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                        Text(model.devices.isEmpty ? "None found. Connect one and it appears here. Works on both sides, with or without control." : "The best picture for measuring, on both sides, with or without control.")
                            .font(Theme.label).foregroundStyle(Theme.dim)
                    }
                    Spacer()
                    if !model.devices.isEmpty {
                        Menu("Choose…") { ForEach(model.devices) { device in Button(device.name) { model.select(video: .device(device)) } } }
                            .menuStyle(.button).buttonStyle(FlatButtonStyle()).fixedSize()
                    }
                }
                .padding(14).frame(width: 614).background(Theme.panel, in: .rect(cornerRadius: 6))
            }
            .padding(.vertical, 16).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.line)
    }

    private func side(_ mode: CameraMode, control: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.title).font(.system(size: 19, weight: .bold)).foregroundStyle(mode.color)
                    Text(mode.summary).font(.system(size: 12)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                PowerSwitch(target: mode).frame(width: 124, height: 84)
            }
            Text(control).font(Theme.label).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).frame(height: 28, alignment: .topLeading)
            HStack(spacing: 8) { actions() }
            Button("How to turn the switch") { model.modeGuide = mode }.buttonStyle(.plain).font(Theme.label).foregroundStyle(mode.color)
        }
        .padding(14).frame(width: 300, alignment: .topLeading)
        .background(Theme.panel, in: .rect(cornerRadius: 6))
        .overlay(alignment: .top) { UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6).fill(mode.color).frame(height: 3) }
    }
}

/// Overlay switches on the left, the main button in the middle, focus and zoom on the right.
struct TransportBar: View {
    @Bindable var model: AppModel

    var body: some View {
        ZStack {
            HStack(spacing: 4) {
                IconToggle(title: "Zebra", symbol: "line.3.horizontal.decrease.circle", shortcut: "⌥⌘Z", isOn: $model.options.zebra)
                IconToggle(title: "Focus Peaking", symbol: "scope", shortcut: "⌥⌘P", isOn: $model.options.peaking)
                IconToggle(title: "False Color", symbol: "thermometer.medium", shortcut: "⌥⌘F", isOn: $model.options.falseColor)
                IconToggle(title: "LUT", symbol: "camera.filters", shortcut: "⌥⌘L", isOn: Binding(get: { model.activeLUT != nil }, set: { _ in model.toggleLUT() }))
                separator
                IconToggle(title: "Freeze Picture", symbol: "snowflake", shortcut: "⌘L", isOn: Binding(get: { model.viewing == .frozen }, set: { _ in model.toggleFreeze() }))
                    .disabled(!model.isLive)
                iconButton("Grab Still (⌘G)", "photo.badge.plus") { model.grabStill() }.disabled(!model.hasPicture)
                IconToggle(title: "Compare with Reference", symbol: "square.split.2x1", shortcut: "⌥⌘C", isOn: $model.isComparing).disabled(model.referenceName == nil)
                separator
                IconToggle(title: "Scopes", symbol: "waveform", shortcut: "⌥⌘S", isOn: $model.showsScopes)
                IconToggle(title: "Filmstrip", symbol: "film.stack", shortcut: "⌥⌘B", isOn: $model.showsFilmstrip)
                Spacer()
                if model.has(.focusDrive) { focus }
                Picker("Zoom", selection: $model.viewer.zoom) { ForEach(ViewerZoom.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                    .help("Zoom: drag the picture to move it")
            }
            HStack(spacing: 14) {
                mainButton
                macButton
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
        .background(Theme.panel)
    }

    private var separator: some View { Rectangle().fill(Theme.raised).frame(width: 1, height: 20).padding(.horizontal, 4) }

    private func iconButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.dim).frame(width: 30, height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    /// Records the incoming picture on the Mac, whatever the camera does.
    private var macButton: some View {
        Button { model.toggleMacRecording() } label: {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: model.isRecordingOnMac ? 2 : 5).fill(Theme.record).frame(width: 10, height: 10)
                Text(model.isRecordingOnMac ? "Stop" : "Mac").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 10).frame(height: 28).background(Theme.raised, in: .capsule).contentShape(.capsule)
            .opacity(model.isLive ? 1 : 0.35)
        }
        .buttonStyle(.plain).disabled(!model.isLive)
        .help(model.isRecordingOnMac ? "Stop recording on this Mac (⌥⌘R)" : model.isLive ? "Record on this Mac (⌥⌘R): \(model.mode == .photo ? "the live view of the camera" : "the incoming picture") as a movie, while the camera keeps working. It records nothing itself." : "Record on this Mac: choose a picture first, Camera live view or a capture card.")
        .accessibilityLabel(model.isRecordingOnMac ? "Stop recording on this Mac" : "Record on this Mac")
    }

    @ViewBuilder private var mainButton: some View {
        if model.has(.movieRecording) {
            Button { model.toggleRecording() } label: {
                ZStack {
                    Circle().strokeBorder(Theme.text, lineWidth: 2)
                    RoundedRectangle(cornerRadius: model.isRecording ? 3 : 14).fill(Theme.record)
                        .frame(width: model.isRecording ? 16 : 28, height: model.isRecording ? 16 : 28)
                }
                .frame(width: 38, height: 38).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .disabled(model.isSwitchingRecording)
            .help(model.isRecording ? "Stop the clip in the camera (⌘R)" : "Record a clip in the camera (⌘R)")
            .accessibilityLabel(model.isRecording ? "Stop the clip in the camera" : "Record a clip in the camera")
        } else if model.has(.stillCapture) {
            if model.isSequenceRunning { SequenceButton(model: model) } else { ReleaseButtons(model: model) }
        }
    }

    private var focus: some View {
        HStack(spacing: 1) {
            Text("FOCUS").font(Theme.caption).foregroundStyle(Theme.dim).padding(.trailing, 5)
            ForEach(Array(zip(["chevron.left.2", "chevron.left", "minus"], [FocusStepSize.large, .medium, .small])), id: \.0) { drive($0.0, .near, $0.1) }
            ForEach(Array(zip(["plus", "chevron.right", "chevron.right.2"], [FocusStepSize.small, .medium, .large])), id: \.0) { drive($0.0, .far, $0.1) }
        }
        .padding(.trailing, 12)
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

/// The release, and a second button for continuous shooting. Holding the release longer does the same.
private struct ReleaseButtons: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            HoldButton(isEnabled: model.isIdle || model.isBursting, delay: model.has(.burst) ? .milliseconds(450) : nil, tap: { model.capture() }, press: { model.beginBurst() }, release: { model.endBurst() }) { isPressed in
                ZStack {
                    Circle().strokeBorder(Theme.text, lineWidth: 2)
                    Circle().fill(model.isBursting ? Theme.accent : Theme.text).padding(isPressed ? 7 : 5)
                }
                .frame(width: 38, height: 38).contentShape(.circle)
            }
            .help(model.has(.burst) ? "Take a photo (⌘↩). Hold for continuous shooting." : "Take a photo (⌘↩)")
            .accessibilityLabel("Take a photo").accessibilityAddTraits(.isButton).accessibilityAction { model.capture() }
            if model.has(.burst) {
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
private struct HoldButton<Label: View>: View {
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

/// Replaces the release while a series is running.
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

struct ScopesPanel: View {
    let scopes: ScopeImages?
    let mode: WaveformMode
    var curve = SignalCurve.rec709

    var body: some View {
        HStack(spacing: 1) {
            pane(mode == .parade ? "RGB PARADE" : "WAVEFORM · \(mode.rawValue.uppercased())") { WaveformScope(image: scopes?.waveform, isParade: mode == .parade, curve: curve) }
            pane("VECTORSCOPE") { Vectorscope(image: scopes?.vectorscope) }.frame(width: 190)
            pane("HISTOGRAM") { HistogramScope(channels: scopes?.histogram ?? []) }.frame(minWidth: 180, idealWidth: 260, maxWidth: 300)
        }
        .background(Theme.line)
    }

    private func pane(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.caption).foregroundStyle(Theme.dim)
            content()
        }
        .padding(8)
        .background(Theme.window)
    }
}

/// Peak meters for the sound of the source, with the usual colour limits at -20 and -6 dBFS.
struct AudioMeter: View {
    let levels: AudioLevels

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AUDIO").font(Theme.caption).foregroundStyle(Theme.dim)
            Canvas { context, size in
                let floor = Double(AudioLevels.floor), top = 4.0, height = size.height - 8
                func y(_ level: Double) -> Double { top + height * min(1, max(0, level / floor)) }
                for level in [0, -6, -12, -20, -40, -60] {
                    context.draw(Text("\(level)").font(.system(size: 8).monospacedDigit()).foregroundStyle(Theme.dim), at: CGPoint(x: 18, y: y(Double(level))), anchor: .trailing)
                }
                for (index, level) in [levels.left, levels.right].enumerated() {
                    let x = 24 + Double(index) * 12
                    context.fill(Path(CGRect(x: x, y: top, width: 9, height: height)), with: .color(Theme.panel))
                    for (low, high, color) in [(-60.0, -20.0, Theme.good), (-20, -6, Theme.accent), (-6, 0, Theme.record)] where Double(level) > low {
                        let upper = y(min(high, Double(level)))
                        context.fill(Path(CGRect(x: x, y: upper, width: 9, height: y(low) - upper)), with: .color(color))
                    }
                }
            }
        }
        .padding(8).frame(width: 66).background(Theme.window)
        .accessibilityElement().accessibilityLabel("Audio level").accessibilityValue("\(Int(levels.left)) and \(Int(levels.right)) decibels")
    }
}

private struct WaveformScope: View {
    let image: CGImage?
    let isParade: Bool
    let curve: SignalCurve

    var body: some View {
        Canvas { context, size in
            let area = CGRect(x: 26, y: 4, width: max(1, size.width - 26), height: max(1, size.height - 8))
            if let image { context.draw(Image(decorative: image, scale: 1), in: area) }
            for level in [0, 25, 50, 75, 100] {
                let y = area.maxY - area.height * Double(level) / 100
                context.stroke(Path { $0.move(to: CGPoint(x: area.minX, y: y)); $0.addLine(to: CGPoint(x: area.maxX, y: y)) },
                               with: .color(.white.opacity(level % 50 == 0 ? 0.22 : 0.1)), lineWidth: 1)
                context.draw(Text("\(level)").font(.system(size: 8).monospacedDigit()).foregroundStyle(Theme.dim), at: CGPoint(x: 20, y: y), anchor: .trailing)
            }
            // Log pushes everything together, so the two levels that matter for exposure get their own lines.
            if curve == .canonLog3 {
                for (name, light) in [("18% grey", 0.18), ("90% white", 0.9)] {
                    let y = area.maxY - area.height * curve.level(ofLight: light)
                    context.stroke(Path { $0.move(to: CGPoint(x: area.minX, y: y)); $0.addLine(to: CGPoint(x: area.maxX, y: y)) }, with: .color(Theme.accent.opacity(0.75)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    context.draw(Text(name).font(.system(size: 8, weight: .medium)).foregroundStyle(Theme.accent), at: CGPoint(x: area.maxX - 3, y: y - 6), anchor: .trailing)
                }
            }
            if isParade {
                for part in [1.0 / 3, 2.0 / 3] {
                    let x = area.minX + area.width * part
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: area.minY)); $0.addLine(to: CGPoint(x: x, y: area.maxY)) }, with: .color(Theme.line), lineWidth: 2)
                }
            }
        }
    }
}

private struct Vectorscope: View {
    let image: CGImage?

    private static let targets: [(name: String, r: Double, g: Double, b: Double)] = [
        ("R", 0.75, 0, 0), ("Mg", 0.75, 0, 0.75), ("B", 0, 0, 0.75), ("Cy", 0, 0.75, 0.75), ("G", 0, 0.75, 0), ("Yl", 0.75, 0.75, 0),
    ]

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let area = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
            let grid = GraphicsContext.Shading.color(.white.opacity(0.2))
            if let image {
                context.drawLayer { layer in
                    layer.clip(to: Path(ellipseIn: area))
                    layer.draw(Image(decorative: image, scale: 1), in: area)
                }
            }
            context.stroke(Path(ellipseIn: area.insetBy(dx: 0.5, dy: 0.5)), with: grid, lineWidth: 1)
            context.stroke(Path { path in
                path.move(to: CGPoint(x: area.minX, y: area.midY)); path.addLine(to: CGPoint(x: area.maxX, y: area.midY))
                path.move(to: CGPoint(x: area.midX, y: area.minY)); path.addLine(to: CGPoint(x: area.midX, y: area.maxY))
            }, with: .color(.white.opacity(0.1)), lineWidth: 1)
            // Skin tones lie along this line, whatever the complexion.
            let angle = 123.0 * .pi / 180
            context.stroke(Path { path in
                path.move(to: CGPoint(x: area.midX, y: area.midY))
                path.addLine(to: CGPoint(x: area.midX + cos(angle) * side / 2, y: area.midY - sin(angle) * side / 2))
            }, with: .color(Theme.accent.opacity(0.7)), lineWidth: 1)
            for target in Self.targets {
                let vector = ScopeImages.vector(r: target.r, g: target.g, b: target.b)
                let point = CGPoint(x: area.midX + vector.x * side, y: area.midY - vector.y * side)
                context.stroke(Path(CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: grid, lineWidth: 1)
                context.draw(Text(target.name).font(.system(size: 8)).foregroundStyle(Theme.dim), at: CGPoint(x: point.x, y: point.y - 9))
            }
        }
    }
}

private struct HistogramScope: View {
    let channels: [[UInt32]]

    var body: some View {
        Canvas { context, size in
            let peak = Double(channels.joined().max() ?? 0)
            guard peak > 0 else { return }
            func curve(_ channel: [UInt32]) -> Path {
                Path { path in
                    for (level, count) in channel.enumerated() {
                        let point = CGPoint(x: size.width * Double(level) / 255, y: size.height * (1 - (Double(count) / peak).squareRoot()))
                        if level == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
            }
            for part in [0.25, 0.5, 0.75] {
                context.stroke(Path { $0.move(to: CGPoint(x: size.width * part, y: 0)); $0.addLine(to: CGPoint(x: size.width * part, y: size.height)) },
                               with: .color(.white.opacity(0.08)), lineWidth: 1)
            }
            context.drawLayer { layer in
                layer.blendMode = .plusLighter
                for (channel, color) in zip(channels.dropFirst(), [Color(red: 0.62, green: 0.13, blue: 0.11), Color(red: 0.12, green: 0.5, blue: 0.2), Color(red: 0.14, green: 0.26, blue: 0.7)]) {
                    var area = curve(channel)
                    area.addLine(to: CGPoint(x: size.width, y: size.height))
                    area.addLine(to: CGPoint(x: 0, y: size.height))
                    layer.fill(area, with: .color(color))
                }
            }
            context.stroke(curve(channels[0]), with: .color(.white.opacity(0.75)), lineWidth: 1)
        }
    }
}
