import CameraCore
@testable import Monitoring

/// Plain CPU version of the monitor shader. Slow and simple on purpose: the tests compare the GPU against it.
enum ReferenceAnalyzer {
    static func analyze(_ input: PixelFrame, options: AnalysisOptions) -> (scopes: ScopeData, image: [UInt8]) {
        let frame = options.expandsRange ? expand(input) : input, matrix = ColorMatrix(options.space)
        let w = frame.width, h = frame.height, rows = ScopeData.waveformRows, size = ScopeData.vectorscopeSize
        var histogram = [UInt32](repeating: 0, count: 4 * ScopeData.levels)
        var waveform = [UInt32](repeating: 0, count: 4 * w * rows)
        var vectorscope = [UInt32](repeating: 0, count: size * size)
        var lumas = [Int](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let b = Int(frame.bgra[i * 4]), g = Int(frame.bgra[i * 4 + 1]), r = Int(frame.bgra[i * 4 + 2])
            func part(_ v: SIMD3<Int32>) -> Int { Int(v.x) * r + Int(v.y) * g + Int(v.z) * b }
            lumas[i] = part(matrix.luma) >> 8
            for (channel, level) in [lumas[i], r, g, b].enumerated() {
                histogram[channel * ScopeData.levels + level] += 1
                waveform[(channel * rows + rows - 1 - level * rows / 256) * w + i % w] += 1
            }
            let cb = (part(matrix.cb) * options.vectorZoom + 32768) >> 8, cr = (part(matrix.cr) * options.vectorZoom + 32768) >> 8
            if options.vectorRange.levels.contains(lumas[i]), (0..<256).contains(cb), (0..<256).contains(cr) { vectorscope[(size - 1 - cr * size / 256) * size + cb * size / 256] += 1 }
        }
        var image = frame.bgra
        func put(_ i: Int, _ c: (r: UInt8, g: UInt8, b: UInt8)) {
            image[i * 4] = c.b
            image[i * 4 + 1] = c.g
            image[i * 4 + 2] = c.r
        }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x, l = lumas[i]
                if options.falseColor { put(i, falseColor(l, options.bands)) }
                if options.zebraBand && abs(Float(l) - Float(options.zebraBandLevel / 100 * 255)) <= 12.75 && (x - y + h * 8) % 8 < 3 { put(i, (255, 255, 255)) }
                if options.zebra && Double(l) >= options.zebraThreshold / 100 * 255 && (x + y) % 8 < 4 { put(i, (0, 0, 0)) }
                if options.peaking && x > 0 && y > 0 && x < w - 1 && y < h - 1 {
                    let gradient = abs(lumas[i + 1] - lumas[i - 1]) + abs(lumas[i + w] - lumas[i - w])
                    if gradient >= options.peakingThreshold { put(i, (255, 0, 0)) }
                }
            }
        }
        return (ScopeData(histogram: histogram, signal: Array(histogram.prefix(ScopeData.levels)), waveform: waveform, waveformColumns: w, vectorscope: vectorscope), image)
    }

    private static func expand(_ frame: PixelFrame) -> PixelFrame {
        PixelFrame(width: frame.width, height: frame.height, bgra: frame.bgra.enumerated().map { index, value in
            index % 4 == 3 ? value : UInt8(min(255, max(0, ((Double(value) - 16) * 255 / 219).rounded())))
        })
    }

    static func falseColor(_ luma: Int, _ bands: [FalseColorBand] = FalseColorBand.bands(for: .rec709)) -> (r: UInt8, g: UInt8, b: UInt8) {
        let percent = Double(luma) / 255 * 100
        return bands.first { $0.range.contains(percent) }?.rgb ?? (UInt8(luma), UInt8(luma), UInt8(luma))
    }
}
