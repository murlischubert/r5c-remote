import Foundation

/// Film on a light table in front of the simulated camera: the set, as it would look on this film. Red, green and blue each have the values of `FilmStock.Layer`.
public struct SimulatedFilm: Equatable, Sendable {
    public struct Layer: Equatable, Sendable {
        let base, slope, toe, start: Double
        public init(base: Double, slope: Double, toe: Double, start: Double) { (self.base, self.slope, self.toe, self.start) = (base, slope, toe, start) }
    }
    let layers: [Layer]

    public init(red: Layer, green: Layer, blue: Layer) { layers = [red, green, blue] }

    static let tableSize = 4096, brightest: Float = 16

    /// Light that comes through the film, for scene light from 0 to 16 in even steps of its square root. Blue, green, red.
    var tables: [[Float]] {
        // A light meter would put middle grey here.
        let grey = layers[1].start + 1.05
        return layers.reversed().map { layer in
            (0..<Self.tableSize).map { index in
                let root = Double(index) / Double(Self.tableSize - 1), light = max(1e-6, root * root * Double(Self.brightest))
                let t = (log10(light / 0.18) + grey - layer.start) / layer.toe
                return Float(0.92 * pow(10, -(layer.base + layer.slope * layer.toe * (t > 30 ? t : log1p(exp(t))))))
            }
        }
    }
}

/// The simulator's subject: a small studio set with spheres at different distances, a colour chart and a lamp.
/// Geometry and light are calculated once; every frame then only applies exposure, focus and noise.
struct StudioScene: Sendable {
    /// What the camera settings do to the picture.
    struct Look: Sendable {
        /// Linear gain per channel (blue, green, red), 1 is a correct exposure.
        var gain = SIMD3<Float>(repeating: 1)
        /// Distance in focus, in steps of the focus drive.
        var focus: Float = 0
        var aperture: Float = 4
        var iso: Float = 400
        var seed = 0
        var curve = SignalCurve.rec709
        var space = SignalSpace.bt709
        /// The set is not in front of the camera, but on film.
        var film: SimulatedFilm?
    }

    /// Linear light, 0.18 is middle grey. Channels are blue, green, red.
    private let sharp: [SIMD3<Float>]
    private let soft: [SIMD3<Float>]
    private let softer: [SIMD3<Float>]
    /// Focus position at which each pixel is sharp.
    private let distance: [Float]
    let width: Int
    let height: Int

    private static let softRadius: Float = 4, softerRadius: Float = 14

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        var light = [SIMD3<Float>](repeating: .zero, count: width * height), distance = [Float](repeating: 0, count: width * height)
        light.withUnsafeMutableBufferPointer { light in
            distance.withUnsafeMutableBufferPointer { distance in
                let target = Rows(light: light.baseAddress!, distance: distance.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: height) { y in
                    for x in 0..<width {
                        // Four rays per pixel keep edges smooth.
                        var sum = SIMD3<Float>.zero, nearest = Float.infinity
                        for sample in 0..<4 {
                            let px = Float(x) + (sample & 1 == 0 ? 0.25 : 0.75), py = Float(y) + (sample & 2 == 0 ? 0.25 : 0.75)
                            let ray = simdNormalize(SIMD3((px / Float(width) - 0.5) * 2 * Float(width) / Float(height), (0.5 - py / Float(height)) * 2 - 0.12, 2.6))
                            let hit = Self.trace(origin: SIMD3(0, 1.05, -4.4), ray: ray)
                            sum += hit.light
                            nearest = min(nearest, hit.z)
                        }
                        target.light[y * width + x] = SIMD3(sum.z, sum.y, sum.x) / 4
                        target.distance[y * width + x] = (nearest + 1.7) * 6
                    }
                }
            }
        }
        sharp = light
        self.distance = distance
        let scale = Float(width) / 640
        soft = Self.blur(light, width: width, height: height, radius: max(1, Int(Self.softRadius * scale / 1.6)))
        softer = Self.blur(light, width: width, height: height, radius: max(2, Int(Self.softerRadius * scale / 1.6)))
    }

    private struct Rows: @unchecked Sendable {
        let light: UnsafeMutablePointer<SIMD3<Float>>
        let distance: UnsafeMutablePointer<Float>
    }

    // MARK: - Frames

    /// Levels for linear values from 0 to 16. They continue above 255, so noise does not darken clipped areas.
    private static let curves = Dictionary(uniqueKeysWithValues: SignalCurve.allCases.map { curve in
        (curve, (0..<curveSize).map { Float(curve.level(ofLight: Double($0) / Double(stepsPerUnit)) * 255) })
    })
    private static let curveSize = 16384, stepsPerUnit: Float = 1024

    /// What cameras write into JPEG files, for film, where every density counts.
    private static let photoCurve = (0..<curveSize).map { index in
        let light = Double(index) / Double(stepsPerUnit)
        return Float(light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055) * 255
    }

    private static let noise: [Float] = {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(state >> 40) / Float(1 << 24)
        }
        return (0..<65536).map { _ in next() + next() + next() - 1.5 }
    }()

    /// The film in its holder: black around it, then its clear edge. The picture is what remains.
    private func filmed(_ look: Look, _ film: SimulatedFilm) -> PixelFrame {
        let tables = film.tables, width = width, height = height, grain = 0.35 * (look.iso / 100).squareRoot()
        let holder = height / 50, edge = height / 16
        let bytes = [UInt8](unsafeUninitializedCapacity: width * height * 4) { out, count in
            let target = Output(bytes: out.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: height) { y in
                for x in 0..<width {
                    let i = y * width + x, border = min(min(x, width - 1 - x), min(y, height - 1 - y)), grainIndex = i &* 7 &+ look.seed
                    let light = border < edge ? SIMD3<Float>.zero : sharp[i]
                    // Blue, green and red light behind the film, first with the primaries of Rec. 2020.
                    var wide = SIMD3<Float>(repeating: 0.0004)
                    if border >= holder { for c in 0..<3 {
                        let position = (min(SimulatedFilm.brightest, max(0, light[c])) / SimulatedFilm.brightest).squareRoot() * Float(SimulatedFilm.tableSize - 1)
                        wide[c] = tables[c][Int(position + 0.5)]
                    } }
                    let seen = SIMD3<Float>(1.1187 * wide[0] - 0.1006 * wide[1] - 0.0182 * wide[2], -0.0083 * wide[0] + 1.1329 * wide[1] - 0.1246 * wide[2],
                                            -0.0728 * wide[0] - 0.5876 * wide[1] + 1.6605 * wide[2])
                    for c in 0..<3 {
                        let level = Self.photoCurve[min(Self.curveSize - 1, Int(max(0, seen[c] * look.gain[c]) * Self.stepsPerUnit))] + Self.noise[(grainIndex &+ c &* 21001) & 65535] * grain
                        target.bytes[i * 4 + c] = UInt8(min(255, max(0, level + 0.5)))
                    }
                    target.bytes[i * 4 + 3] = 255
                }
            }
            count = width * height * 4
        }
        return PixelFrame(width: width, height: height, bgra: bytes)
    }

    /// The focus position at which a place of the picture is sharp, given from 0 to 1 from the top left.
    func distance(x: Double, y: Double) -> Float {
        distance[min(height - 1, max(0, Int(y * Double(height)))) * width + min(width - 1, max(0, Int(x * Double(width))))]
    }

    func frame(_ look: Look) -> PixelFrame {
        if let film = look.film { return filmed(look, film) }
        // A wider aperture means less depth of field.
        // Log compresses noise together with everything else.
        let spread = 0.42 * 4 / look.aperture, grain = (look.curve.needsViewingLUT ? 0.2 : 0.55) * (look.iso / 100).squareRoot()
        let curve = Self.curves[look.curve]!, space = look.space
        let width = width, height = height
        let bytes = [UInt8](unsafeUninitializedCapacity: width * height * 4) { out, count in
            let target = Output(bytes: out.baseAddress!)
            sharp.withUnsafeBufferPointer { sharp in soft.withUnsafeBufferPointer { soft in softer.withUnsafeBufferPointer { softer in
                distance.withUnsafeBufferPointer { distance in curve.withUnsafeBufferPointer { curve in Self.noise.withUnsafeBufferPointer { noise in
                    let input = Input(sharp: sharp, soft: soft, softer: softer, distance: distance, curve: curve, noise: noise)
                    let bands = 8
                    DispatchQueue.concurrentPerform(iterations: bands) { band in
                        for i in (height * band / bands * width)..<(height * (band + 1) / bands * width) {
                            let blur = abs(input.distance[i] - look.focus) * spread
                            let light = blur < Self.softRadius
                                ? Self.mix(input.sharp[i], input.soft[i], blur / Self.softRadius)
                                : Self.mix(input.soft[i], input.softer[i], min(1, (blur - Self.softRadius) / (Self.softerRadius - Self.softRadius)))
                            let exposed = light * look.gain
                            let value = (Self.colors(exposed, in: space) * Self.stepsPerUnit).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: Float(Self.curveSize - 1)))
                            let grainIndex = i &* 7 &+ look.seed
                            for c in 0..<3 {
                                let level = input.curve[Int(value[c])] + input.noise[(grainIndex &+ c &* 21001) & 65535] * grain
                                target.bytes[i * 4 + c] = UInt8(min(255, max(0, level + 0.5)))
                            }
                            target.bytes[i * 4 + 3] = 255
                        }
                    }
                } } }
            } } }
            count = width * height * 4
        }
        return PixelFrame(width: width, height: height, bgra: bytes)
    }

    /// Wide color spaces look pale on a normal display. Channels are blue, green, red.
    @inline(__always)
    private static func colors(_ light: SIMD3<Float>, in space: SignalSpace) -> SIMD3<Float> {
        switch space {
        case .bt709: light
        case .bt2020: SIMD3(light.x * 0.8956 + light.y * 0.0880 + light.z * 0.0164, light.x * 0.0114 + light.y * 0.9195 + light.z * 0.0691, light.x * 0.0433 + light.y * 0.3293 + light.z * 0.6274)
        case .cinemaGamut: SIMD3(light.x * 0.7411 + light.y * 0.2258 + light.z * 0.0331, light.x * 0.1601 + light.y * 0.7575 + light.z * 0.0824, light.x * 0.1147 + light.y * 0.3292 + light.z * 0.5561)
        }
    }

    private struct Output: @unchecked Sendable { let bytes: UnsafeMutablePointer<UInt8> }
    private struct Input: @unchecked Sendable {
        let sharp, soft, softer: UnsafeBufferPointer<SIMD3<Float>>
        let distance, curve, noise: UnsafeBufferPointer<Float>
    }

    @inline(__always)
    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

    /// Two box blurs in a row, close to a soft round blur.
    private static func blur(_ input: [SIMD3<Float>], width: Int, height: Int, radius: Int) -> [SIMD3<Float>] {
        func pass(_ source: [SIMD3<Float>], count: Int, length: Int, step: Int, next: Int) -> [SIMD3<Float>] {
            var result = source
            let weight = 1 / Float(radius * 2 + 1)
            for line in 0..<count {
                let start = line * next
                var sum = source[start] * Float(radius + 1)
                for i in 1...radius { sum += source[start + min(length - 1, i) * step] }
                for i in 0..<length {
                    result[start + i * step] = sum * weight
                    sum += source[start + min(length - 1, i + radius + 1) * step] - source[start + max(0, i - radius) * step]
                }
            }
            return result
        }
        var image = input
        for _ in 0..<2 {
            image = pass(image, count: height, length: width, step: 1, next: width)
            image = pass(image, count: width, length: height, step: width, next: 1)
        }
        return image
    }

    // MARK: - Geometry

    private struct Ball {
        let center: SIMD3<Float>, radius: Float, color: SIMD3<Float>, gloss: Float
    }

    private static let balls = [
        Ball(center: SIMD3(-1.05, 0.8, 0.6), radius: 0.8, color: SIMD3(0.50, 0.29, 0.205), gloss: 0.10),
        Ball(center: SIMD3(1.3, 0.5, -0.7), radius: 0.5, color: SIMD3(0.03, 0.10, 0.42), gloss: 0.9),
        Ball(center: SIMD3(0.28, 0.27, -1.45), radius: 0.27, color: SIMD3(0.62, 0.07, 0.04), gloss: 0.6),
    ]
    private static let lamp = (center: SIMD3<Float>(-2.75, 2.05, 3.2), radius: Float(0.24))
    private static let keyLight = SIMD3<Float>(-3.2, 4.6, -3.4)

    /// Linear reflectances in the order of a classic 24 patch chart.
    private static let chart: [SIMD3<Float>] = [
        SIMD3(0.17, 0.08, 0.05), SIMD3(0.55, 0.30, 0.22), SIMD3(0.12, 0.20, 0.34), SIMD3(0.10, 0.15, 0.05), SIMD3(0.23, 0.22, 0.43), SIMD3(0.14, 0.51, 0.40),
        SIMD3(0.68, 0.21, 0.02), SIMD3(0.08, 0.11, 0.38), SIMD3(0.54, 0.09, 0.12), SIMD3(0.11, 0.05, 0.14), SIMD3(0.34, 0.50, 0.05), SIMD3(0.75, 0.37, 0.03),
        SIMD3(0.04, 0.05, 0.30), SIMD3(0.06, 0.30, 0.07), SIMD3(0.43, 0.03, 0.04), SIMD3(0.80, 0.57, 0.01), SIMD3(0.50, 0.09, 0.30), SIMD3(0.01, 0.24, 0.38),
        SIMD3(0.88, 0.88, 0.85), SIMD3(0.59, 0.59, 0.58), SIMD3(0.36, 0.36, 0.36), SIMD3(0.19, 0.19, 0.19), SIMD3(0.09, 0.09, 0.09), SIMD3(0.031, 0.031, 0.032),
    ]

    private static func trace(origin: SIMD3<Float>, ray: SIMD3<Float>) -> (light: SIMD3<Float>, z: Float) {
        var best = Float.infinity, light = SIMD3<Float>.zero
        if let t = hit(lamp.center, lamp.radius, origin, ray) { (best, light) = (t, SIMD3(5.5, 4.1, 2.6)) }
        for ball in balls {
            guard let t = hit(ball.center, ball.radius, origin, ray), t < best else { continue }
            let point = origin + ray * t, normal = (point - ball.center) / ball.radius
            best = t
            light = ball.color * shade(point, normal) + shine(point, normal, ray) * ball.gloss
        }
        // Chart standing on the floor, slightly behind the spheres.
        let chartT = (1.9 - origin.z) / ray.z, onChart = origin + ray * chartT
        let u = (onChart.x - 0.25) / 2.1, v = (onChart.y - 0.12) / 1.4
        if chartT > 0, chartT < best, (0...1).contains(u), (0...1).contains(v) {
            best = chartT
            let column = u * 6, row = (1 - v) * 4
            let inPatch = abs(column - column.rounded(.down) - 0.5) < 0.43 && abs(row - row.rounded(.down) - 0.5) < 0.42
            let color = inPatch ? chart[min(3, Int(row)) * 6 + min(5, Int(column))] : SIMD3<Float>(repeating: 0.022)
            light = color * shade(onChart, SIMD3(0, 0, -1)) * 1.12
        }
        if ray.y < 0 {
            let t = -origin.y / ray.y, point = origin + ray * t
            if t < best, point.z < 5 {
                best = t
                let line = abs(point.x * 1.6 - (point.x * 1.6).rounded()) < 0.018 || abs(point.z * 1.6 - (point.z * 1.6).rounded()) < 0.018
                light = SIMD3<Float>(0.17, 0.155, 0.14) * (line ? 0.35 : 1) * shade(point, SIMD3(0, 1, 0))
            }
        }
        if best == .infinity {
            best = (5 - origin.z) / ray.z
            let point = origin + ray * best
            let glow = 0.05 * exp(-simdLengthSquared(SIMD2(point.x + 3.4, point.y - 2.4)) * 0.5)
            light = SIMD3<Float>(0.030, 0.052, 0.062) * (1.25 - 0.18 * point.y) + SIMD3(1, 0.72, 0.42) * glow * 4
        }
        return (light, origin.z + ray.z * best)
    }

    /// Key light with soft shadow, plus weak light from all around.
    private static func shade(_ point: SIMD3<Float>, _ normal: SIMD3<Float>) -> Float {
        var visible: Float = 0
        for (dx, dz) in [(-0.35, 0), (0.35, 0.2), (0, -0.35), (0.1, 0.4)] as [(Float, Float)] {
            let toLight = simdNormalize(keyLight + SIMD3(dx, 0, dz) - point), start = point + normal * 0.002
            if !balls.contains(where: { hit($0.center, $0.radius, start, toLight) != nil }) { visible += 0.25 }
        }
        let key = max(0, simdDot(normal, simdNormalize(keyLight - point)))
        return 0.16 + 0.10 * max(0, normal.y) + 1.02 * key * visible
    }

    private static func shine(_ point: SIMD3<Float>, _ normal: SIMD3<Float>, _ ray: SIMD3<Float>) -> SIMD3<Float> {
        let mirrored = ray - normal * 2 * simdDot(ray, normal)
        let spot = pow(max(0, simdDot(mirrored, simdNormalize(keyLight - point))), 180) * 3.2
        let sky = 0.07 * max(0, mirrored.y) + 0.05 * pow(1 - abs(simdDot(ray, normal)), 3)
        return SIMD3(repeating: spot) + SIMD3(0.8, 0.95, 1) * sky
    }

    private static func hit(_ center: SIMD3<Float>, _ radius: Float, _ origin: SIMD3<Float>, _ ray: SIMD3<Float>) -> Float? {
        let offset = origin - center, b = simdDot(offset, ray), c = simdDot(offset, offset) - radius * radius
        let root = b * b - c
        guard root > 0 else { return nil }
        let t = -b - root.squareRoot()
        return t > 0.001 ? t : nil
    }
}

@inline(__always) private func simdDot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { (a * b).sum() }
@inline(__always) private func simdLengthSquared(_ a: SIMD2<Float>) -> Float { (a * a).sum() }
@inline(__always) private func simdNormalize(_ a: SIMD3<Float>) -> SIMD3<Float> { a / simdDot(a, a).squareRoot() }
