import CameraCore
import CoreGraphics
import Foundation

public enum WaveformMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case luma = "Luma", rgb = "RGB", parade = "Parade"
    public var id: Self { self }
}

/// What the lines of the waveform stand for.
public enum ScopeScale: String, CaseIterable, Codable, Identifiable, Sendable {
    case percent = "%", code = "10 bit", nits = "nits", stops = "Stops"
    public var id: Self { self }

    /// Fixed brightness only exists in HDR signals.
    public func fits(_ curve: SignalCurve) -> Bool { self == .nits ? curve.isHDR : self != .stops || curve.isKnown }

    public struct Mark: Equatable, Sendable {
        /// From 0 (black) to 1 (white).
        public let level: Double
        public let label: String
        public let isMain: Bool
    }

    /// Lines from bottom to top.
    public func marks(for curve: SignalCurve) -> [Mark] {
        switch self {
        case .percent: [0, 25, 50, 75, 100].map { Mark(level: Double($0) / 100, label: "\($0)", isMain: $0 % 50 == 0) }
        // Code 64 is black and 940 white in ten bits.
        case .code: [64, 283, 502, 721, 940].map { Mark(level: Double($0 - 64) / 876, label: "\($0)", isMain: [64, 502, 940].contains($0)) }
        case .nits:
            (curve == .pq ? [0, 1, 10, 50, 100, 203, 500, 1000, 4000, 10000] : [0, 10, 50, 100, 203, 500, 1000]).compactMap { nits in
                curve.level(ofNits: nits).map { Mark(level: min(1, $0), label: "\(Int(nits))", isMain: [0, 100, 1000, 10000].contains(nits)) }
            }
        case .stops:
            (-6...8).compactMap { stops in
                let level = curve.level(ofLight: 0.18 * pow(2, Double(stops)))
                return level > 1.0001 ? nil : Mark(level: level, label: stops > 0 ? "+\(stops)" : stops < 0 ? "−\(-stops)" : "0", isMain: stops == 0)
            }
        }
    }
}

/// Scope data turned into pictures. Built off the main thread.
public struct ScopeImages: @unchecked Sendable {
    public let waveform: CGImage?
    public let vectorscope: CGImage?
    /// How far the colors reach in every direction, as positions on the vectorscope from -0.5 to 0.5.
    public let vectorExtent: [CGPoint]
    public let histogram: [[UInt32]]
    /// Brightness of the signal in 256 levels, without a LUT.
    public let signal: [UInt32]
    public let clippedPercent: Double
    /// The brightest part of the picture, without single pixels, from 0 to 1.
    public let peakLevel: Double

    /// Brightness 0...255 per channel of the scope, for luma, red, green and blue.
    private static let colors: [SIMD3<Float>] = [SIMD3(255, 255, 255), SIMD3(255, 77, 69), SIMD3(77, 230, 107), SIMD3(89, 140, 255)]

    /// `vectorSpace` are the primaries of what the vectorscope has measured, which is the picture with the LUT if there is one.
    public init(_ data: ScopeData, mode: WaveformMode, options: AnalysisOptions = AnalysisOptions(), vectorSpace: SignalSpace? = nil) {
        histogram = ScopeData.Channel.allCases.map { Array(data.histogram($0)) }
        signal = data.signal
        clippedPercent = data.clippedFraction * 100
        peakLevel = Self.peak(data)
        waveform = Self.waveform(data, mode: mode)
        vectorscope = Self.vectorscope(data, zoom: options.vectorZoom, space: vectorSpace ?? options.space)
        vectorExtent = Self.extent(data)
    }

    /// The level that one in five thousand samples exceeds.
    private static func peak(_ data: ScopeData) -> Double {
        let luma = data.histogram(.luma), limit = max(1, data.sampleCount / 5000)
        var sum: UInt32 = 0
        for level in stride(from: ScopeData.levels - 1, through: 0, by: -1) {
            sum += luma[luma.startIndex + level]
            if sum >= limit { return Double(level) / Double(ScopeData.levels - 1) }
        }
        return 0
    }

    /// Faint for single samples, saturated where many samples share a level.
    @inline(__always)
    private static func brightness(_ count: UInt32, gain: Float) -> Float { min(1, 0.22 + gain * Float(count)) }

    private static func waveform(_ data: ScopeData, mode: WaveformMode) -> CGImage? {
        let columns = data.waveformColumns, rows = ScopeData.waveformRows, cells = columns * rows
        let gain = 60 * Float(columns) / Float(max(1, data.sampleCount))
        let channels: [ScopeData.Channel] = mode == .luma ? [.luma] : [.red, .green, .blue]
        let width = mode == .parade ? columns * 3 : columns
        return image(width: width, height: rows) { pixels in
            data.waveform.withUnsafeBufferPointer { counts in
                for (index, channel) in channels.enumerated() {
                    let color = colors[channel.rawValue], first = channel.rawValue * cells, offset = mode == .parade ? index * columns : 0
                    for row in 0..<rows {
                        for column in 0..<columns {
                            let count = counts[first + row * columns + column]
                            if count > 0 { add(color * brightness(count, gain: gain), to: pixels, at: row * width + offset + column) }
                        }
                    }
                }
            }
        }
    }

    /// Every sample glows in its own color. Dense places do not drown the fine traces around them, because the brightness follows the logarithm.
    private static func vectorscope(_ data: ScopeData, zoom: Int, space: SignalSpace) -> CGImage? {
        let size = ScopeData.vectorscopeSize, weights = space.luma, scale = 3 / Float(max(1, zoom))
        let red = Float(2 * (1 - weights.red)), blue = Float(2 * (1 - weights.blue)), greenShare = Float(1 - weights.red - weights.blue)
        let gain = 24000 / Float(max(1, data.sampleCount))
        let samples = zoom > 1 ? spread(data.vectorscope, by: zoom) : data.vectorscope
        return image(width: size, height: size) { pixels in
            samples.withUnsafeBufferPointer { counts in
                for y in 0..<size {
                    for x in 0..<size {
                        // A little of the neighbors makes lines out of single codes.
                        var density = Float(counts[y * size + x]) * 4
                        if x > 0 { density += Float(counts[y * size + x - 1]) * 2 }
                        if x < size - 1 { density += Float(counts[y * size + x + 1]) * 2 }
                        if y > 0 { density += Float(counts[(y - 1) * size + x]) * 2 }
                        if y < size - 1 { density += Float(counts[(y + 1) * size + x]) * 2 }
                        guard density > 0 else { continue }
                        let cb = ((Float(x) + 0.5) / Float(size) - 0.5) * scale, cr = (0.5 - (Float(y) + 0.5) / Float(size)) * scale
                        let r = 0.62 + red * cr, b = 0.62 + blue * cb, g = 0.62 - (Float(weights.red) * red * cr + Float(weights.blue) * blue * cb) / greenShare
                        let glow = min(1, 0.3 + 0.3 * log2(1 + density * gain / 12))
                        add(SIMD3(r, g, b).clamped(lowerBound: SIMD3(repeating: 0.12), upperBound: .one) * 255 * glow, to: pixels, at: y * size + x)
                    }
                }
            }
        }
    }

    /// Enlarged, the codes of eight bits lie several places apart. Each one fills the room up to the next, so that no pattern of dots appears.
    private static func spread(_ samples: [UInt32], by zoom: Int) -> [UInt32] {
        let size = ScopeData.vectorscopeSize
        var result = [UInt32](repeating: 0, count: samples.count)
        result.withUnsafeMutableBufferPointer { target in
            samples.withUnsafeBufferPointer { source in
                for y in 0..<size {
                    for x in 0..<size where source[y * size + x] > 0 {
                        let count = source[y * size + x]
                        for row in max(0, y - zoom / 2)..<min(size, y - zoom / 2 + zoom) { for column in max(0, x - zoom / 2)..<min(size, x - zoom / 2 + zoom) { target[row * size + column] += count } }
                    }
                }
            }
        }
        return result
    }

    /// The outermost samples in 72 directions. Single samples count too: they are what a gamut limit is about.
    private static func extent(_ data: ScopeData) -> [CGPoint] {
        let size = ScopeData.vectorscopeSize, count = 72
        var reach = [Double](repeating: 0, count: count)
        for (index, samples) in data.vectorscope.enumerated() where samples > 0 {
            let x = (Double(index % size) + 0.5) / Double(size) - 0.5, y = 0.5 - (Double(index / size) + 0.5) / Double(size)
            let direction = Int((atan2(y, x) / (2 * .pi) + 1) * Double(count)) % count
            reach[direction] = max(reach[direction], hypot(x, y))
        }
        return reach.enumerated().map { direction, distance in
            let angle = (Double(direction) + 0.5) / Double(count) * 2 * .pi
            return CGPoint(x: cos(angle) * distance, y: sin(angle) * distance)
        }
    }

    @inline(__always)
    private static func add(_ color: SIMD3<Float>, to pixels: UnsafeMutablePointer<UInt8>, at index: Int) {
        for c in 0..<3 { pixels[index * 4 + c] = UInt8(min(255, Float(pixels[index * 4 + c]) + color[c])) }
    }

    /// Opaque black RGBA picture that `draw` adds to.
    private static func image(width: Int, height: Int, draw: (UnsafeMutablePointer<UInt8>) -> Void) -> CGImage? {
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { draw($0.bindMemory(to: UInt8.self).baseAddress!) }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Position of a colour on the vectorscope, each axis from -0.5 to 0.5 (Cb to the right, Cr upwards).
    public static func vector(r: Double, g: Double, b: Double, space: SignalSpace = .bt709) -> CGPoint {
        let weights = space.luma, y = weights.red * r + (1 - weights.red - weights.blue) * g + weights.blue * b
        return CGPoint(x: (b - y) / (2 * (1 - weights.blue)), y: (r - y) / (2 * (1 - weights.red)))
    }

    /// Direction in which skin lies, whatever the complexion, in degrees against the clock from the right.
    public static let skinAngle = 123.0

    /// How far the color of a place is away from the skin line: positive towards yellow and green, negative towards red. `nil` for almost grey places, which have no hue.
    public static func skinDeviation(_ vector: CGPoint) -> Double? {
        guard hypot(vector.x, vector.y) > 0.015 else { return nil }
        let difference = atan2(vector.y, vector.x) * 180 / .pi - skinAngle
        return (difference + 540).truncatingRemainder(dividingBy: 360) - 180
    }
}
