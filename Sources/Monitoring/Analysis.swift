import CameraCore
import Foundation

public struct AnalysisOptions: Codable, Equatable, Sendable {
    /// Which part of the picture the vectorscope shows.
    public enum VectorRange: String, Codable, CaseIterable, Sendable {
        case all = "All", shadows = "Shadows", middle = "Middle", highlights = "Highlights"
        /// First and last level of the brightness, of 255.
        public var levels: ClosedRange<Int> {
            switch self {
            case .all: 0...255
            case .shadows: 0...84
            case .middle: 85...169
            case .highlights: 170...255
            }
        }
    }

    public var zebra = false
    /// Threshold in percent of signal level.
    public var zebraThreshold = 95.0
    /// A second zebra, over everything within five percent of a level, for example skin.
    public var zebraBand = false
    public var zebraBandLevel = 65.0
    public var peaking = false
    /// Smallest brightness step (0...510) that counts as an edge.
    public var peakingThreshold = 120
    public var falseColor = false
    /// The colors stand for whole stops from middle grey, instead of a few important levels.
    public var falseColorInStops = false
    /// 0 shows the original, 1 the full LUT.
    public var lutStrength = 1.0
    /// The source delivers black at 16 and white at 235, so levels are stretched before everything else.
    public var expandsRange = false
    /// What the incoming picture uses, so false colour marks the right levels.
    public var curve = SignalCurve.rec709
    /// The primaries of the incoming picture, which give the vectorscope its shape.
    public var space = SignalSpace.bt709
    /// The vectorscope judges colors as they are seen, with the LUT. The line for skin only makes sense there: log is pale, and its primaries turn the hues.
    public var vectorAfterLUT = true
    /// The waveform and the histogram judge the exposure, so they normally measure the signal.
    public var waveformAfterLUT = false
    /// 1, 2 or 4 times.
    public var vectorZoom = 1
    public var vectorRange = VectorRange.all

    public init(zebra: Bool = false, zebraThreshold: Double = 95, peaking: Bool = false, peakingThreshold: Int = 120, falseColor: Bool = false, falseColorInStops: Bool = false, lutStrength: Double = 1,
                expandsRange: Bool = false, curve: SignalCurve = .rec709, space: SignalSpace = .bt709, zebraBand: Bool = false, zebraBandLevel: Double = 65, vectorZoom: Int = 1, vectorRange: VectorRange = .all, vectorAfterLUT: Bool = true, waveformAfterLUT: Bool = false) {
        (self.zebra, self.zebraThreshold, self.zebraBand, self.zebraBandLevel) = (zebra, zebraThreshold, zebraBand, zebraBandLevel)
        (self.peaking, self.peakingThreshold, self.falseColor, self.falseColorInStops) = (peaking, peakingThreshold, falseColor, falseColorInStops)
        (self.lutStrength, self.expandsRange, self.curve, self.space) = (lutStrength, expandsRange, curve, space)
        (self.vectorZoom, self.vectorRange, self.vectorAfterLUT, self.waveformAfterLUT) = (vectorZoom, vectorRange, vectorAfterLUT, waveformAfterLUT)
    }

    /// Settings saved by earlier versions lack the newer values, and unknown ones become the standard.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ standard: Value) -> Value { (try? values.decodeIfPresent(Value.self, forKey: key)) ?? standard }
        (zebra, zebraThreshold) = (read(.zebra, zebra), read(.zebraThreshold, zebraThreshold))
        (zebraBand, zebraBandLevel) = (read(.zebraBand, zebraBand), read(.zebraBandLevel, zebraBandLevel))
        (peaking, peakingThreshold) = (read(.peaking, peaking), read(.peakingThreshold, peakingThreshold))
        (falseColor, falseColorInStops) = (read(.falseColor, falseColor), read(.falseColorInStops, falseColorInStops))
        (lutStrength, expandsRange) = (read(.lutStrength, lutStrength), read(.expandsRange, expandsRange))
        curve = read(.curve, curve)
        // Version 0.7 knew no color space. These are the ones that belong to the gamma on the R5 C.
        space = read(.space, curve == .canonLog3 ? .cinemaGamut : curve.isHDR ? .bt2020 : .bt709)
        (vectorAfterLUT, waveformAfterLUT) = (read(.vectorAfterLUT, vectorAfterLUT), read(.waveformAfterLUT, waveformAfterLUT))
        (vectorZoom, vectorRange) = ([1, 2, 4].contains(read(.vectorZoom, 1)) ? read(.vectorZoom, 1) : 1, read(.vectorRange, vectorRange))
    }

    public var bands: [FalseColorBand] { falseColorInStops && curve.isKnown ? FalseColorBand.stops(for: curve) : FalseColorBand.bands(for: curve) }
}

/// Y, Cb and Cr from the codes of a pixel, in whole numbers, so that the graphics chip and the tests agree to the last bit.
/// The parts of a color belong to 256, those of Cb and Cr add up to nothing.
public struct ColorMatrix: Equatable, Sendable {
    public let luma, cb, cr: SIMD3<Int32>

    public init(_ space: SignalSpace) {
        switch space {
        case .bt709, .cinemaGamut: (luma, cb, cr) = (SIMD3(54, 183, 19), SIMD3(-29, -99, 128), SIMD3(128, -116, -12))
        case .bt2020: (luma, cb, cr) = (SIMD3(67, 174, 15), SIMD3(-36, -92, 128), SIMD3(128, -118, -10))
        }
    }
}

/// Pixel counts behind the scopes. Measured on the incoming signal, or with the LUT where the options say so.
public struct ScopeData: Equatable, Sendable {
    public enum Channel: Int, CaseIterable, Sendable { case luma, red, green, blue }

    public static let levels = 256
    public static let waveformRows = 256
    public static let vectorscopeSize = 256

    /// Four histograms of 256 levels, in `Channel` order.
    public let histogram: [UInt32]
    /// Brightness of the signal in 256 levels, never with a LUT. Whether something is clipped is decided here.
    public let signal: [UInt32]
    /// Four waveforms of `waveformRows` × `waveformColumns`, in `Channel` order. Row 0 is 100%.
    public let waveform: [UInt32]
    public let waveformColumns: Int
    /// Square plot, Cb to the right and Cr upwards, neutral in the centre.
    public let vectorscope: [UInt32]

    public init(histogram: [UInt32], signal: [UInt32], waveform: [UInt32], waveformColumns: Int, vectorscope: [UInt32]) {
        self.histogram = histogram
        self.signal = signal
        self.waveform = waveform
        self.waveformColumns = waveformColumns
        self.vectorscope = vectorscope
    }

    public func histogram(_ channel: Channel) -> ArraySlice<UInt32> {
        histogram[channel.rawValue * Self.levels ..< (channel.rawValue + 1) * Self.levels]
    }

    public func waveform(_ channel: Channel) -> ArraySlice<UInt32> {
        let size = waveformColumns * Self.waveformRows
        return waveform[channel.rawValue * size ..< (channel.rawValue + 1) * size]
    }

    public var sampleCount: UInt32 { histogram(.luma).reduce(0, +) }

    /// Share of samples at the upper limit of the signal.
    public var clippedFraction: Double {
        Double(signal.suffix(2).reduce(0, +)) / Double(max(1, sampleCount))
    }
}

/// False colour scale. The shader gets these limits, and the app shows them as a legend.
public struct FalseColorBand: Identifiable, Sendable {
    public let label: String
    /// Percent of the incoming signal.
    public let range: Range<Double>
    public let rgb: (r: UInt8, g: UInt8, b: UInt8)
    public var id: String { label }

    /// Middle grey and the tones one stop above it, a fifth of a stop to either side.
    public static func bands(for curve: SignalCurve) -> [FalseColorBand] {
        func percent(_ stops: Double) -> Double { (curve.level(ofLight: 0.18 * pow(2, stops)) * 1000).rounded() / 10 }
        func around(_ stops: Double) -> Range<Double> { percent(stops - 0.2)..<percent(stops + 0.2) }
        let (crushed, dark, grey, skin) = switch curve {
        case .rec709, .wideDR: (3.0, 10.0, 38.0..<43.0, around(1))
        // Black already sits at 7.3%. “Near black” ends four stops below middle grey.
        case .canonLog3: (8.0, 10.2, around(0), around(1))
        case .pq, .hlg: (3.0, percent(-4), around(0), around(1))
        }
        // PQ goes up to 10,000 cd/m², but pictures are usually graded for displays with 1000.
        let (near, clipped, name) = curve == .pq ? (PQ.encode(600) * 100, PQ.encode(1000) * 100, "Over 1000 nits") : (90, 97, "Clipped")
        return [
            FalseColorBand(label: "Crushed", range: 0..<crushed, rgb: (110, 0, 160)),
            FalseColorBand(label: "Near black", range: crushed..<dark, rgb: (0, 70, 220)),
            FalseColorBand(label: "Middle grey", range: grey, rgb: (0, 180, 60)),
            FalseColorBand(label: "One stop over", range: skin, rgb: (255, 140, 170)),
            FalseColorBand(label: curve == .pq ? "600 to 1000 nits" : "Near clip", range: near..<clipped, rgb: (255, 220, 0)),
            FalseColorBand(label: name, range: clipped..<101, rgb: (230, 0, 0)),
        ]
    }

    /// One color for each stop. Below middle grey they are cold, above it warm, and middle grey stays grey.
    public static func stops(for curve: SignalCurve) -> [FalseColorBand] {
        let colors: [(stops: Int, rgb: (r: UInt8, g: UInt8, b: UInt8))] = [
            (-6, (46, 20, 88)), (-5, (72, 34, 150)), (-4, (44, 66, 200)), (-3, (22, 122, 214)), (-2, (20, 164, 178)), (-1, (44, 150, 92)), (0, (128, 128, 128)),
            (1, (176, 200, 60)), (2, (244, 214, 40)), (3, (248, 160, 30)), (4, (238, 98, 34)), (5, (214, 40, 50)), (6, (232, 60, 160)),
        ]
        func percent(_ stops: Double) -> Double { curve.level(ofLight: 0.18 * pow(2, stops)) * 100 }
        var bands = [FalseColorBand(label: "Less", range: -100..<percent(-6.5), rgb: (12, 8, 20))]
        for (stops, rgb) in colors {
            let range = percent(Double(stops) - 0.5)..<percent(Double(stops) + 0.5)
            // A band that nobody can see would only fill the legend.
            guard range.lowerBound < 98 else { break }
            bands.append(FalseColorBand(label: stops == 0 ? "Middle grey" : stops > 0 ? "+\(stops)" : "−\(-stops)", range: range, rgb: rgb))
        }
        // What is at the upper end of the signal has no detail left.
        let last = bands.removeLast(), hasMore = last.range.upperBound < 98
        bands.append(FalseColorBand(label: last.label, range: last.range.lowerBound..<(hasMore ? last.range.upperBound : 99), rgb: last.rgb))
        if hasMore { bands.append(FalseColorBand(label: "More", range: last.range.upperBound..<99, rgb: (255, 190, 226))) }
        bands.append(FalseColorBand(label: "Clipped", range: 99..<101, rgb: (255, 255, 255)))
        return bands
    }
}
