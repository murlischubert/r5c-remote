import Foundation

/// Turns the light that comes through film into the finished picture. Used for the live view, the viewer and the saved file alike.
///
/// Everything that works on one channel is calculated once into tables, so a pixel only needs three logarithms and a few lookups.
public struct FilmModel: Sendable {
    public enum Space: String, Codable, CaseIterable, Identifiable, Sendable {
        case sRGB = "sRGB", displayP3 = "Display P3", adobeRGB = "Adobe RGB"
        public var id: Self { self }

        /// From linear sRGB.
        fileprivate var matrix: [SIMD3<Float>] {
            switch self {
            case .sRGB: [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
            case .displayP3: [SIMD3(0.8225, 0.1774, 0), SIMD3(0.0332, 0.9669, 0), SIMD3(0.0171, 0.0724, 0.9108)]
            case .adobeRGB: [SIMD3(0.7152, 0.2848, 0), SIMD3(0, 1, 0), SIMD3(0, 0.0412, 0.9588)]
            }
        }
    }

    static let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)
    /// The tables cover densities from -0.5 to 4.5 above the base.
    private static let size = 4096, lowest: Float = -0.5, highest: Float = 4.5
    /// Levels before the tone curve, where 0 is black and 1 is white.
    private static let toneSize = 2048, toneLowest: Float = -1, toneHighest: Float = 2

    private let kind: FilmKind
    private let gain: SIMD3<Float>
    /// One divided by the density from which on a layer is reliable.
    private let trust: SIMD3<Float>
    private let exposures: [[Float]]
    private let tones: [[Float]]
    private let scale: Float, black: Float
    private let separation: Float, saturation: Float
    private let space: Space
    private let matrix: [SIMD3<Float>]

    /// `base` replaces the one of the recipe, for pictures from another source such as the live view.
    public init(_ recipe: FilmRecipe, base: [Double]? = nil, analysis: FilmAnalysis? = nil, space: Space = .sRGB) {
        let film = recipe.film, base = base ?? recipe.base ?? [1, 1, 1], analysis = analysis ?? recipe.analysis ?? Self.standard(film)
        kind = recipe.kind
        gain = SIMD3(base.map { 1 / Float(max(1e-6, $0)) })
        trust = film.kind == .colorNegative ? SIMD3(film.layers.map { 1 / Float($0.reliable) }) : .zero
        exposures = (0..<3).map { c in (0..<Self.size).map { Float(Self.exposure(ofDensity: Double(Self.lowest + Float($0) / Float(Self.size - 1) * (Self.highest - Self.lowest)), film, c)) } }
        // Whites and blacks move the ends of the range by up to a quarter of it.
        let range = analysis.white - analysis.black
        let low = analysis.black - recipe.blacks / 400 * range, high = max(low + 0.05, analysis.white - recipe.whites / 400 * range)
        black = Float(low)
        scale = Float(1 / (high - low))
        separation = recipe.kind == .blackAndWhite ? 0 : Float(recipe.separation / 100)
        saturation = Float(1 + recipe.saturation / 100)
        self.space = space
        matrix = space.matrix
        let share = switch recipe.balance { case .film: 0.0; case .mixed: 0.5; case .auto: 1.0 }
        let colors = Self.offsets(recipe.temperature, recipe.tint), exposure = recipe.exposure * log10(2)
        tones = (0..<3).map { c in
            // Filters in front of the paper: the same amount of density everywhere.
            let shift = recipe.kind == .blackAndWhite ? exposure : exposure + analysis.neutral[c] * share + colors[c]
            return (0..<Self.toneSize).map { index in
                let level = Double(Self.toneLowest + Float(index) / Float(Self.toneSize - 1) * (Self.toneHighest - Self.toneLowest)) + shift / (high - low)
                return Float(Self.tone(level, recipe, channel: c))
            }
        }
    }

    /// Without a picture to measure: five stops around the middle of a normal exposure.
    static func standard(_ film: FilmStock) -> FilmAnalysis {
        guard film.kind.isNegative else { return FilmAnalysis(black: -2.6, white: 0) }
        let start = film.layers[1].start
        return FilmAnalysis(black: start, white: start + 1.8)
    }

    /// Logarithm of the exposure in the scene. For slides, of the light that the slide lets through.
    static func exposure(ofDensity density: Double, _ film: FilmStock, _ channel: Int) -> Double {
        film.kind.isNegative ? film.layers[channel].exposure(above: density) : -density / film.excess[channel]
    }

    /// Yellow against blue, and magenta against green. One hundred is a strong filter of 0.3.
    private static func offsets(_ warmth: Double, _ magenta: Double) -> [Double] {
        let w = warmth / 100 * 0.3, m = magenta / 100 * 0.2
        return [w * 0.5 + m * 0.5, -m, -w + m * 0.5]
    }

    /// Always rises, whatever the sliders say. Black and white stay where they are, except with brightness of the color parts.
    static func tone(_ level: Double, _ recipe: FilmRecipe, channel: Int) -> Double {
        var v = level
        if recipe.kind == .slide {
            // A slide is already a finished picture, so its light is only encoded for the display.
            let span = (recipe.analysis?.white ?? 0) - (recipe.analysis?.black ?? -2.6)
            v = encode(pow(10, (min(level, 1.5) - 1) * span))
        }
        let rolloff = min(1, recipe.profile.rolloff + recipe.softHighlights / 100), toe = min(1, recipe.softShadows / 100 + recipe.profile.rolloff * 0.4)
        v = shoulder(v, rolloff)
        v = 1 - shoulder(1 - v, toe)
        v = min(1, max(0, v))
        v = pow(v, exp2(-recipe.brightness / 100))
        v = contrast(v, max(-1, min(1, recipe.profile.contrast + recipe.contrast / 100)))
        v += recipe.lights / 100 * 0.12 * 6.75 * v * v * (1 - v) + recipe.darks / 100 * 0.12 * 6.75 * v * (1 - v) * (1 - v)
        // Each part fades into the next one.
        let parts = [(recipe.shadowColor, (1 - v) * (1 - v)), (recipe.midColor, 2 * v * (1 - v)), (recipe.highlightColor, v * v)]
        for (color, weight) in parts where color != .none { v += offsets(color.warmth, color.magenta)[channel] * 0.5 * weight * 4 * min(v, 1 - v).clamped(to: 0...0.25) }
        return min(1, max(0, v))
    }

    /// Bends levels above the knee so that they reach white later. One is reached at 1.25 with the full amount.
    private static func shoulder(_ v: Double, _ amount: Double) -> Double {
        guard amount > 0 else { return v }
        let knee = 1 - 0.45 * amount, room = 1 - knee, end = 1 + 0.25 * amount
        guard v > knee else { return v }
        return knee + room * (1 - exp(-(v - knee) / room)) / (1 - exp(-(end - knee) / room))
    }

    /// An S around the middle, or the opposite below zero.
    private static func contrast(_ v: Double, _ amount: Double) -> Double {
        guard abs(amount) > 0.001 else { return v }
        let k = abs(amount) * 6, edge = 1 / (1 + exp(k / 2)), span = 1 - 2 * edge
        if amount > 0 { return (1 / (1 + exp(-k * (v - 0.5))) - edge) / span }
        let y = min(1 - 1e-9, max(1e-9, v * span + edge))
        return 0.5 + log(y / (1 - y)) / k
    }

    static func encode(_ light: Double) -> Double { light <= 0.0031308 ? 12.92 * max(0, light) : 1.055 * pow(light, 1 / 2.4) - 0.055 }
    static func decode(_ level: Double) -> Double { level <= 0.04045 ? level / 12.92 : pow((level + 0.055) / 1.055, 2.4) }

    /// `light` is linear. The result has the encoding of the output space.
    @inline(__always)
    public func display(_ light: SIMD3<Float>) -> SIMD3<Float> {
        let x = exposure(light)
        var v = SIMD3<Float>(look(tones[0], x[0]), look(tones[1], x[1]), look(tones[2], x[2]))
        if kind != .blackAndWhite, saturation != 1 { v = Self.mix((v * Self.luma).sum(), v, saturation) }
        guard space != .sRGB else { return v.clamped(lowerBound: .zero, upperBound: .one) }
        return convert(v)
    }

    /// What one channel becomes without the others: the nearest thing to it for programs that only know curves.
    func curve(_ channel: Int, light: Double) -> Double {
        let table = kind == .blackAndWhite ? exposures[1] : exposures[channel]
        return Double(look(tones[channel], look(table, density: -log10(max(Float(light) * gain[channel], 1e-5)))))
    }

    /// Logarithm of the exposure in the scene for each layer.
    @inline(__always)
    func exposure(_ light: SIMD3<Float>) -> SIMD3<Float> {
        let through = light * gain
        var x = SIMD3<Float>.zero
        if kind == .blackAndWhite {
            // One layer of silver: all channels say the same, and together they have less noise.
            x = SIMD3(repeating: look(exposures[1], density: -log10(max(through.sum() / 3, 1e-5))))
        } else {
            var best: Float = 0
            for c in 0..<3 {
                let d = -log10(max(through[c], 1e-5))
                x[c] = look(exposures[c], density: d)
                best = max(best, d * trust[c])
            }
            // Where no layer has seen enough light, the differences between them are noise and not color.
            if kind == .colorNegative, best < 2 { x = Self.mix((x * Self.luma).sum(), x, max(0, best - 1)) }
            if separation > 0 { x = Self.mix((x * Self.luma).sum(), x, 1 + separation) }
        }
        return x
    }

    @inline(__always)
    private static func mix(_ gray: Float, _ color: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> { SIMD3(repeating: gray) + (color - SIMD3(repeating: gray)) * amount }

    @inline(__always)
    private func look(_ table: [Float], density: Float) -> Float {
        Self.interpolate(table, (density - Self.lowest) / (Self.highest - Self.lowest) * Float(Self.size - 1))
    }

    @inline(__always)
    private func look(_ table: [Float], _ exposure: Float) -> Float {
        Self.interpolate(table, ((exposure - black) * scale - Self.toneLowest) / (Self.toneHighest - Self.toneLowest) * Float(Self.toneSize - 1))
    }

    @inline(__always)
    private static func interpolate(_ table: [Float], _ position: Float) -> Float {
        let position = min(Float(table.count - 1), max(0, position)), index = min(table.count - 2, Int(position))
        return table[index] + (table[index + 1] - table[index]) * (position - Float(index))
    }

    private func convert(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let light = SIMD3<Float>(Float(Self.decode(Double(max(0, v[0])))), Float(Self.decode(Double(max(0, v[1])))), Float(Self.decode(Double(max(0, v[2])))))
        var result = SIMD3<Float>.zero
        for c in 0..<3 {
            let value = Double(min(1, max(0, (matrix[c] * light).sum())))
            result[c] = Float(space == .adobeRGB ? pow(value, 1 / 2.19921875) : Self.encode(value))
        }
        return result
    }
}

extension Double {
    fileprivate func clamped(to range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, self)) }
}

extension FilmModel {
    private static let toWide: [SIMD3<Float>] = [SIMD3(0.6274, 0.3293, 0.0433), SIMD3(0.0691, 0.9195, 0.0114), SIMD3(0.0164, 0.0880, 0.8956)]
    private static let toSRGB: [SIMD3<Float>] = [SIMD3(1.6605, -0.5876, -0.0728), SIMD3(-0.1246, 1.1329, -0.0083), SIMD3(-0.0182, -0.1006, 1.1187)]

    /// Film is always measured in the primaries of Rec. 2020, because strong dyes lie outside of sRGB. This way, a recipe looks the same in the live view and in photos.
    static func wide(_ light: SIMD3<Float>) -> SIMD3<Float> { SIMD3((toWide[0] * light).sum(), (toWide[1] * light).sum(), (toWide[2] * light).sum()) }
    static func narrow(_ light: SIMD3<Float>) -> SIMD3<Float> { SIMD3((toSRGB[0] * light).sum(), (toSRGB[1] * light).sum(), (toSRGB[2] * light).sum()) }

    /// The same for sRGB pictures, as a table with red varying fastest: for the live view, and for other apps as a .cube file.
    public func table(size: Int) -> [Float] {
        let light = (0..<size).map { Float(Self.decode(Double($0) / Double(size - 1))) }
        var result = [Float](repeating: 1, count: size * size * size * 4)
        result.withUnsafeMutableBufferPointer { buffer in
            let target = Shared(pointer: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: size) { b in
                for g in 0..<size { for r in 0..<size {
                    let color = display(Self.wide(SIMD3(light[r], light[g], light[b]))), i = ((b * size + g) * size + r) * 4
                    for c in 0..<3 { target.pointer[i + c] = color[c] }
                } }
            }
        }
        return result
    }

    private struct Shared: @unchecked Sendable { let pointer: UnsafeMutablePointer<Float> }
}
