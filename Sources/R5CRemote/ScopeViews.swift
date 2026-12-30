import CameraCore
import Monitoring
import SwiftUI

/// How the scopes are drawn. What they measure is in `AnalysisOptions`.
struct ScopeSettings: Codable, Equatable {
    var scale = ScopeScale.percent
    var showsExtent = false
    var showsSkinLine = true

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        scale = (try? values.decodeIfPresent(ScopeScale.self, forKey: .scale)) ?? .percent
        showsExtent = (try? values.decodeIfPresent(Bool.self, forKey: .showsExtent)) ?? false
        showsSkinLine = (try? values.decodeIfPresent(Bool.self, forKey: .showsSkinLine)) ?? true
    }
}

/// What vectorscope, waveform and histogram measure.
struct ScopeMeasuring: Codable, Equatable {
    /// 1, 2 or 4 times.
    var vectorZoom = 1
    var vectorRange = AnalysisOptions.VectorRange.all
    var vectorAfterLUT = true
    var waveformAfterLUT = false

    init() {}

    init(_ options: AnalysisOptions) { (vectorZoom, vectorRange, vectorAfterLUT, waveformAfterLUT) = (options.vectorZoom, options.vectorRange, options.vectorAfterLUT, options.waveformAfterLUT) }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self), zoom = (try? values.decodeIfPresent(Int.self, forKey: .vectorZoom)) ?? 1
        vectorZoom = [1, 2, 4].contains(zoom) ? zoom : 1
        vectorRange = (try? values.decodeIfPresent(AnalysisOptions.VectorRange.self, forKey: .vectorRange)) ?? .all
        vectorAfterLUT = (try? values.decodeIfPresent(Bool.self, forKey: .vectorAfterLUT)) ?? true
        waveformAfterLUT = (try? values.decodeIfPresent(Bool.self, forKey: .waveformAfterLUT)) ?? false
    }

    mutating func enlarge() { vectorZoom = vectorZoom == 1 ? 2 : vectorZoom == 2 ? 4 : 1 }

    func applied(to options: AnalysisOptions) -> AnalysisOptions {
        var result = options
        (result.vectorZoom, result.vectorRange, result.vectorAfterLUT, result.waveformAfterLUT) = (vectorZoom, vectorRange, vectorAfterLUT, waveformAfterLUT)
        return result
    }
}

/// What the spot meter reads at one place of the picture.
struct SpotReading: Equatable {
    /// Red, green and blue level of the signal from 0 to 1.
    let level: SIMD3<Double>
    let curve: SignalCurve
    let space: SignalSpace
    /// The same place as it is seen, with the LUT. `nil` without one.
    let seen: SIMD3<Double>?

    init(level: SIMD3<Double>, curve: SignalCurve, space: SignalSpace, lut: CubeLUT? = nil, strength: Double = 1) {
        (self.level, self.curve, self.space) = (level, curve, space)
        seen = lut.map { lut in
            let color = lut.color(Float(level.x), Float(level.y), Float(level.z)), result = SIMD3(Double(color.x), Double(color.y), Double(color.z))
            return level + (result - level) * strength
        }
    }

    var luma: Double { space.luma.red * level.x + (1 - space.luma.red - space.luma.blue) * level.y + space.luma.blue * level.z }

    /// Place on the vectorscope, which shows either the signal or the picture with the LUT.
    func vector(afterLUT: Bool) -> CGPoint {
        if afterLUT, let seen { return ScopeImages.vector(r: seen.x, g: seen.y, b: seen.z) }
        return ScopeImages.vector(r: level.x, g: level.y, b: level.z, space: space)
    }

    /// The color on a normal screen. Without a LUT, log and HDR signals are converted for this, because skin only lies on its line in Rec. 709.
    private var finished: SIMD3<Double> {
        if let seen { return seen }
        guard curve.needsViewingLUT || space != .bt709 else { return level }
        let light = [level.x, level.y, level.z].map(curve.light)
        let result = space.toRec709.map { row in SignalCurve.rec709.level(ofLight: max(0, zip(row, light).reduce(0) { $0 + $1.0 * $1.1 })) }
        return SIMD3(result[0], result[1], result[2])
    }

    /// For example “42% · +0.1 stops”, with the brightness for HDR signals.
    var text: String {
        [String(format: "%.0f%%", luma * 100), curve.nits(ofLevel: luma).map { "\(Int($0.rounded())) nits" }, stops].compactMap(\.self).joined(separator: " · ")
    }

    private var stops: String? {
        // What has reached the end of the signal could be any brighter.
        if luma > 0.985, !curve.isHDR { return "clipped" }
        return curve.stops(ofLevel: luma).map { value in
            let tenths = (value * 10).rounded() / 10
            return (tenths > 0 ? "+" : tenths < 0 ? "−" : "") + String(format: "%.1f stops", abs(tenths))
        }
    }

    /// Degrees from the skin line, positive towards yellow. `nil` for grey places.
    var skinDeviation: Double? {
        let color = finished
        return ScopeImages.skinDeviation(ScopeImages.vector(r: color.x, g: color.y, b: color.z))
    }

    /// Only for places that could be skin: not grey, and close to the line. A lamp or wood would only confuse.
    var skin: String? {
        guard let deviation = skinDeviation, abs(deviation) < 14 else { return nil }
        let degrees = Int(deviation.rounded())
        return abs(degrees) <= 3 ? "On the skin line" : "\(abs(degrees))° from the skin line, towards \(degrees > 0 ? "yellow" : "red")"
    }
}

/// Scopes below the picture. Drag the upper edge to resize.
struct ScopesArea: View {
    @Bindable var model: AppModel
    /// What the window leaves. The height that somebody has chosen is kept for a larger one.
    var limit = 460.0
    @State private var startHeight: Double?

    private static let heights = 150.0...460.0
    private var height: Double { max(Self.heights.lowerBound, min(model.bottomHeight, limit)) }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
                .overlay {
                    Color.clear.frame(height: 9).contentShape(.rect).pointerStyle(.rowResize)
                        .gesture(DragGesture(coordinateSpace: .global).onChanged { drag in
                            let start = startHeight ?? height
                            startHeight = start
                            model.bottomHeight = min(Self.heights.upperBound, max(Self.heights.lowerBound, start - drag.translation.height))
                        }.onEnded { _ in startHeight = nil })
                }
                .zIndex(1)
            ScopesHeader(model: model)
            LiveScopes(model: model, scale: scale, height: height)
        }
        .frame(height: height)
    }

    private var scale: ScopeScale { model.scopeSettings.scale.fits(model.waveformCurve) ? model.scopeSettings.scale : .percent }
}

/// On its own, so that a click on the vectorscope does not lay out its buttons and menus again.
private struct ScopesHeader: View {
    @Bindable var model: AppModel

    private var scale: ScopeScale { model.scopeSettings.scale.fits(model.waveformCurve) ? model.scopeSettings.scale : .percent }

    var body: some View {
        HStack(spacing: 14) {
            Text("Scopes").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim)
            Menu {
                Picker("Signal", selection: Binding(get: { ShootProject.Picture(curve: model.shownOptions.curve, space: model.shownOptions.space) }, set: { model.choose(signal: $0) })) {
                    ForEach(ShootProject.pictures) { Text($0.signalName).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Text(ShootProject.Picture(curve: model.shownOptions.curve, space: model.shownOptions.space).signalName).font(Theme.value)
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
                .foregroundStyle(Theme.dim)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("What the incoming picture is: gamma and color space. Scopes, false color and the spot meter use it.")
            PeakText(model: model)
            Spacer()
            if model.activeLUT != nil, model.isMeasuringLUTPossible {
                Picker("Measures", selection: $model.measuring.waveformAfterLUT) {
                    Text("Signal").tag(false)
                    Text("With LUT").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
                .help("What waveform and histogram measure: the signal of the camera, which counts for the exposure, or the picture with the LUT")
            }
            Picker("Scale", selection: Binding(get: { scale }, set: { model.scopeSettings.scale = $0 })) { ForEach(ScopeScale.allCases.filter { $0.fits(model.waveformCurve) }) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
                .help("Scale of the waveform: percent of the signal, code values of 10 bits, cd/m² for HDR signals, or stops from middle grey")
            Picker("Waveform", selection: $model.waveformMode) { ForEach(WaveformMode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
        }
        .padding(.horizontal, 12).frame(height: 28).background(Theme.panel)
    }
}

/// On its own, because it changes many times per second.
private struct PeakText: View {
    let model: AppModel

    var body: some View {
        if let peak = model.scopes?.peakLevel {
            let curve = model.waveformCurve
            let text = curve.nits(ofLevel: peak).map { "Peak \(Int($0.rounded())) nits" } ?? (peak > 0.985 ? "Peak clipped" : curve.stops(ofLevel: peak).map { String(format: "Peak %+.1f stops", $0) })
            if let text { Text(text).font(Theme.value).foregroundStyle(peak > 0.985 ? Theme.accent : Theme.dim).help("The brightest part of the picture, without single pixels, measured from middle grey") }
        }
    }
}

/// Reads the scopes in its own body, so twelve updates per second do not redraw the whole window.
private struct LiveScopes: View {
    @Bindable var model: AppModel
    let scale: ScopeScale
    let height: Double

    var body: some View {
        HStack(spacing: 1) {
            ScopePane(title: model.waveformMode == .parade ? "RGB PARADE" : "WAVEFORM · \(model.waveformMode.rawValue.uppercased())") {
                WaveformScope(image: model.scopes?.waveform, isParade: model.waveformMode == .parade, curve: model.waveformCurve, scale: scale)
            }
            ScopePane(title: model.isMeasuringLUTPossible && model.measuring.vectorAfterLUT ? "VECTORSCOPE · WITH LUT" : "VECTORSCOPE") {
                Vectorscope(image: model.scopes?.vectorscope, extent: model.scopeSettings.showsExtent ? model.scopes?.vectorExtent ?? [] : [], zoom: model.measuring.vectorZoom, space: model.vectorSpace,
                            showsSkinLine: model.scopeSettings.showsSkinLine, spot: model.spotReading?.vector(afterLUT: model.measuring.vectorAfterLUT))
            } trailing: { VectorMenu(model: model) }
                .frame(width: max(190, height - 6))
            ScopePane(title: "HISTOGRAM") { HistogramScope(channels: model.scopes?.histogram ?? [], curve: model.waveformCurve) }.frame(minWidth: 170, idealWidth: 250, maxWidth: 300)
            if let levels = model.audioLevels { AudioMeter(levels: levels) }
        }
        .background(Theme.line)
    }
}

private struct ScopePane<Content: View, Trailing: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    init(title: String, @ViewBuilder content: () -> Content, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.content = content()
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(Theme.caption).foregroundStyle(Theme.dim).lineLimit(1)
                Spacer(minLength: 0)
                trailing
            }
            .frame(height: 14)
            content
        }
        .padding(8)
        .background(Theme.window)
    }
}

/// Zoom, brightness range and marks of the vectorscope.
private struct VectorMenu: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Button("\(model.measuring.vectorZoom)×") { model.measuring.enlarge() }
                .buttonStyle(.plain).font(Theme.caption).foregroundStyle(model.measuring.vectorZoom == 1 ? Theme.dim : Theme.accent)
                .help("Enlarge the middle, where skin and weak colors are: 1, 2 or 4 times").accessibilityLabel("Zoom \(model.measuring.vectorZoom) times")
            Menu {
                Picker("Brightness", selection: $model.measuring.vectorRange) { ForEach(AnalysisOptions.VectorRange.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                Divider()
                Toggle("Measure with the LUT", isOn: $model.measuring.vectorAfterLUT)
                Toggle("Skin Line", isOn: $model.scopeSettings.showsSkinLine)
                Toggle("Outline", isOn: $model.scopeSettings.showsExtent)
            } label: {
                HStack(spacing: 3) {
                    if model.measuring.vectorRange != .all { Text(model.measuring.vectorRange.rawValue).font(Theme.caption) }
                    Image(systemName: "slider.horizontal.3").font(.system(size: 9.5))
                }
                .foregroundStyle(model.measuring.vectorRange == .all ? Theme.dim : Theme.accent)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options of the vectorscope")
        }
    }
}

/// Peak meters for the sound of the source, with the usual colour limits at -20 and -6 dBFS.
struct AudioMeter: View {
    let levels: AudioLevels

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AUDIO").font(Theme.caption).foregroundStyle(Theme.dim).frame(height: 14)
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
    let scale: ScopeScale

    var body: some View {
        Canvas { context, size in
            let area = CGRect(x: 32, y: 5, width: max(1, size.width - 32), height: max(1, size.height - 10))
            func y(_ level: Double) -> Double { area.maxY - area.height * level }
            func line(_ y: Double) -> Path { Path { $0.move(to: CGPoint(x: area.minX, y: y)); $0.addLine(to: CGPoint(x: area.maxX, y: y)) } }
            if let image { context.draw(Image(decorative: image, scale: 1), in: area) }
            var last = Double.infinity
            for mark in scale.marks(for: curve) {
                context.stroke(line(y(mark.level)), with: .color(.white.opacity(mark.isMain ? 0.24 : 0.1)), lineWidth: 1)
                // Close to black, the lines of log and HDR signals are too narrow for every number.
                guard last - y(mark.level) >= 9 else { continue }
                last = y(mark.level)
                context.draw(Text(mark.label).font(.system(size: 8).monospacedDigit()).foregroundStyle(mark.isMain ? Theme.text : Theme.dim), at: CGPoint(x: 27, y: last), anchor: .trailing)
            }
            // The levels that matter for the exposure get their own lines, because log and HDR put them where nobody expects them.
            if curve.needsViewingLUT {
                for (name, light) in [("18% grey", 0.18), (curve.isHDR ? "White 203 nits" : "90% white", curve.isHDR ? 1 : 0.9)] {
                    let y = y(curve.level(ofLight: light))
                    context.stroke(line(y), with: .color(Theme.accent.opacity(0.75)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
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
        .accessibilityElement().accessibilityLabel("Waveform")
    }
}

/// Hue as direction and saturation as distance, with the marks of color bars at 75% and 100%.
struct Vectorscope: View {
    let image: CGImage?
    let extent: [CGPoint]
    let zoom: Int
    let space: SignalSpace
    let showsSkinLine: Bool
    /// Where the spot meter is, unscaled.
    let spot: CGPoint?

    private static let targets: [(name: String, r: Double, g: Double, b: Double)] = [
        ("R", 1, 0, 0), ("Mg", 1, 0, 1), ("B", 0, 0, 1), ("Cy", 0, 1, 1), ("G", 0, 1, 0), ("Yl", 1, 1, 0),
    ]

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height), area = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side), middle = CGPoint(x: area.midX, y: area.midY)
            func place(_ vector: CGPoint, _ share: Double = 1) -> CGPoint { CGPoint(x: middle.x + vector.x * share * side * Double(zoom), y: middle.y - vector.y * share * side * Double(zoom)) }
            func isInside(_ point: CGPoint) -> Bool { hypot(point.x - middle.x, point.y - middle.y) < side / 2 - 3 }
            if let image {
                context.drawLayer { layer in
                    layer.clip(to: Path(ellipseIn: area))
                    layer.draw(Image(decorative: image, scale: 1), in: area)
                }
            }
            context.stroke(Path(ellipseIn: area.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white.opacity(0.28)), lineWidth: 1)
            // Every tenth of a circle, as on the edge of a real instrument.
            var ticks = Path()
            for step in 0..<72 {
                let angle = Double(step) * 5 * .pi / 180, length = step % 6 == 0 ? 6.0 : 3
                ticks.move(to: CGPoint(x: middle.x + cos(angle) * (side / 2 - 1), y: middle.y - sin(angle) * (side / 2 - 1)))
                ticks.addLine(to: CGPoint(x: middle.x + cos(angle) * (side / 2 - 1 - length), y: middle.y - sin(angle) * (side / 2 - 1 - length)))
            }
            context.stroke(ticks, with: .color(.white.opacity(0.2)), lineWidth: 0.75)
            context.stroke(Path { path in
                path.move(to: CGPoint(x: area.minX, y: middle.y)); path.addLine(to: CGPoint(x: area.maxX, y: middle.y))
                path.move(to: CGPoint(x: middle.x, y: area.minY)); path.addLine(to: CGPoint(x: middle.x, y: area.maxY))
            }, with: .color(.white.opacity(0.1)), lineWidth: 0.75)
            if showsSkinLine {
                // Skin tones lie along this line, whatever the complexion. The faint lines are five degrees away.
                func ray(_ degrees: Double) -> Path {
                    let angle = degrees * .pi / 180
                    return Path { $0.move(to: middle); $0.addLine(to: CGPoint(x: middle.x + cos(angle) * side / 2, y: middle.y - sin(angle) * side / 2)) }
                }
                context.stroke(ray(ScopeImages.skinAngle), with: .color(Theme.accent.opacity(0.85)), lineWidth: 1)
                for offset in [-5.0, 5] { context.stroke(ray(ScopeImages.skinAngle + offset), with: .color(Theme.accent.opacity(0.22)), lineWidth: 0.75) }
            }
            for target in Self.targets {
                let vector = ScopeImages.vector(r: target.r, g: target.g, b: target.b, space: space), near = place(vector, 0.75), far = place(vector)
                if isInside(near) {
                    context.stroke(Path(CGRect(x: near.x - 4.5, y: near.y - 4.5, width: 9, height: 9)), with: .color(.white.opacity(0.42)), lineWidth: 1)
                    let away = CGPoint(x: near.x - middle.x, y: near.y - middle.y), length = max(1, hypot(away.x, away.y))
                    context.draw(Text(target.name).font(.system(size: 8.5, weight: .medium)).foregroundStyle(Theme.dim), at: CGPoint(x: near.x - away.x / length * 13, y: near.y - away.y / length * 13))
                }
                if isInside(far) { context.stroke(Path(CGRect(x: far.x - 2.5, y: far.y - 2.5, width: 5, height: 5)), with: .color(.white.opacity(0.3)), lineWidth: 1) }
            }
            if extent.count > 2 {
                // The outline of a scope that has been enlarged already.
                var path = Path()
                path.addLines(extent.map { CGPoint(x: middle.x + $0.x * side, y: middle.y - $0.y * side) })
                path.closeSubpath()
                context.stroke(path, with: .color(.white.opacity(0.55)), lineWidth: 1)
            }
            if let spot, case let point = place(spot), isInside(point) {
                context.stroke(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)), with: .color(.black), lineWidth: 3)
                context.stroke(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)), with: .color(.white), lineWidth: 1.5)
            }
        }
        .accessibilityElement().accessibilityLabel("Vectorscope")
    }
}

private struct HistogramScope: View {
    let channels: [[UInt32]]
    let curve: SignalCurve

    var body: some View {
        Canvas { context, size in
            let peak = Double(channels.joined().max() ?? 0), height = size.height - 11
            // Whole stops, so that log and HDR signals can be read too. Without a published curve, only percent are certain.
            var last = -Double.infinity
            if !curve.isKnown {
                for percent in [0, 25, 50, 75, 100] {
                    let x = size.width * Double(percent) / 100
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: height)) }, with: .color(.white.opacity(0.09)), lineWidth: 1)
                    context.draw(Text("\(percent)").font(.system(size: 8).monospacedDigit()).foregroundStyle(Theme.dim), at: CGPoint(x: min(size.width - 9, max(6, x)), y: size.height - 4))
                }
            }
            for stops in curve.isKnown ? Array(-6...8) : [] {
                let level = curve.level(ofLight: 0.18 * pow(2, Double(stops)))
                guard level <= 1 else { break }
                let x = size.width * level
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: height)) }, with: .color(stops == 0 ? Theme.accent.opacity(0.6) : .white.opacity(0.09)), lineWidth: 1)
                if stops.isMultiple(of: 2), x - last >= 16 {
                    last = x
                    context.draw(Text(stops > 0 ? "+\(stops)" : stops < 0 ? "−\(-stops)" : "0").font(.system(size: 8).monospacedDigit()).foregroundStyle(stops == 0 ? Theme.accent : Theme.dim),
                                 at: CGPoint(x: min(size.width - 6, max(6, x)), y: size.height - 4))
                }
            }
            guard peak > 0 else { return }
            func outline(_ channel: [UInt32]) -> Path {
                Path { path in
                    for (level, count) in channel.enumerated() {
                        let point = CGPoint(x: size.width * Double(level) / 255, y: height * (1 - (Double(count) / peak).squareRoot()))
                        if level == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
            }
            context.drawLayer { layer in
                layer.blendMode = .plusLighter
                for (channel, color) in zip(channels.dropFirst(), [Color(red: 0.62, green: 0.13, blue: 0.11), Color(red: 0.12, green: 0.5, blue: 0.2), Color(red: 0.14, green: 0.26, blue: 0.7)]) {
                    var area = outline(channel)
                    area.addLine(to: CGPoint(x: size.width, y: height))
                    area.addLine(to: CGPoint(x: 0, y: height))
                    layer.fill(area, with: .color(color))
                }
            }
            context.stroke(outline(channels[0]), with: .color(.white.opacity(0.75)), lineWidth: 1)
        }
        .accessibilityElement().accessibilityLabel("Histogram, in stops from middle grey")
    }
}
