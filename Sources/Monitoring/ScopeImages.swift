import CoreGraphics
import Foundation

public enum WaveformMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case luma = "Luma", rgb = "RGB", parade = "Parade"
    public var id: Self { self }
}

/// Scope data turned into pictures. Built off the main thread.
public struct ScopeImages: @unchecked Sendable {
    public let waveform: CGImage?
    public let vectorscope: CGImage?
    public let histogram: [[UInt32]]
    public let clippedPercent: Double

    /// Brightness 0...255 per channel of the scope, for luma, red, green and blue.
    private static let colors: [SIMD3<Float>] = [SIMD3(255, 255, 255), SIMD3(255, 77, 69), SIMD3(77, 230, 107), SIMD3(89, 140, 255)]

    public init(_ data: ScopeData, mode: WaveformMode) {
        histogram = ScopeData.Channel.allCases.map { Array(data.histogram($0)) }
        clippedPercent = data.clippedFraction * 100
        waveform = Self.waveform(data, mode: mode)
        vectorscope = Self.vectorscope(data)
    }

    /// Faint for single samples, saturated where many samples share a level.
    @inline(__always)
    private static func brightness(_ count: UInt32, gain: Float) -> Float { min(1, 0.25 + gain * Float(count)) }

    private static func waveform(_ data: ScopeData, mode: WaveformMode) -> CGImage? {
        let columns = data.waveformColumns, rows = ScopeData.waveformRows, cells = columns * rows
        let gain = 40 * Float(columns) / Float(max(1, data.sampleCount))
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

    private static func vectorscope(_ data: ScopeData) -> CGImage? {
        let size = ScopeData.vectorscopeSize, gain = 600 / Float(max(1, data.sampleCount))
        return image(width: size, height: size) { pixels in
            for (i, count) in data.vectorscope.enumerated() where count > 0 {
                let cb = (Float(i % size) + 0.5) / Float(size) - 0.5, cr = 0.5 - (Float(i / size) + 0.5) / Float(size)
                let color = SIMD3(0.65 + 1.5748 * cr, 0.65 - 0.1873 * cb - 0.4681 * cr, 0.65 + 1.8556 * cb)
                add(color.clamped(lowerBound: .zero, upperBound: .one) * 255 * brightness(count, gain: gain), to: pixels, at: i)
            }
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
    public static func vector(r: Double, g: Double, b: Double) -> CGPoint {
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return CGPoint(x: (b - y) / 1.8556, y: (r - y) / 1.5748)
    }
}
