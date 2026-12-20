import CameraCore
import Foundation

public struct AnalysisOptions: Codable, Equatable, Sendable {
    public var zebra: Bool
    /// Threshold in percent of signal level.
    public var zebraThreshold: Double
    public var peaking: Bool
    /// Smallest brightness step (0...510) that counts as an edge.
    public var peakingThreshold: Int
    public var falseColor: Bool
    /// 0 shows the original, 1 the full LUT.
    public var lutStrength: Double
    /// The source delivers black at 16 and white at 235, so levels are stretched before everything else.
    public var expandsRange: Bool
    /// What the incoming picture uses, so false colour marks the right levels.
    public var curve: SignalCurve

    public init(zebra: Bool = false, zebraThreshold: Double = 95, peaking: Bool = false,
                peakingThreshold: Int = 120, falseColor: Bool = false, lutStrength: Double = 1, expandsRange: Bool = false, curve: SignalCurve = .rec709) {
        self.zebra = zebra
        self.zebraThreshold = zebraThreshold
        self.peaking = peaking
        self.peakingThreshold = peakingThreshold
        self.falseColor = falseColor
        self.lutStrength = lutStrength
        self.expandsRange = expandsRange
        self.curve = curve
    }

    /// Settings saved by earlier versions lack the newer values.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self), standard = AnalysisOptions()
        self.init(zebra: try values.decodeIfPresent(Bool.self, forKey: .zebra) ?? standard.zebra,
                  zebraThreshold: try values.decodeIfPresent(Double.self, forKey: .zebraThreshold) ?? standard.zebraThreshold,
                  peaking: try values.decodeIfPresent(Bool.self, forKey: .peaking) ?? standard.peaking,
                  peakingThreshold: try values.decodeIfPresent(Int.self, forKey: .peakingThreshold) ?? standard.peakingThreshold,
                  falseColor: try values.decodeIfPresent(Bool.self, forKey: .falseColor) ?? standard.falseColor,
                  lutStrength: try values.decodeIfPresent(Double.self, forKey: .lutStrength) ?? standard.lutStrength,
                  expandsRange: try values.decodeIfPresent(Bool.self, forKey: .expandsRange) ?? standard.expandsRange,
                  curve: try values.decodeIfPresent(SignalCurve.self, forKey: .curve) ?? standard.curve)
    }
}

/// Pixel counts behind the scopes. Always measured on the incoming signal, before LUT and overlays.
public struct ScopeData: Equatable, Sendable {
    public enum Channel: Int, CaseIterable, Sendable { case luma, red, green, blue }

    public static let levels = 256
    public static let waveformRows = 128
    public static let vectorscopeSize = 128

    /// Four histograms of 256 levels, in `Channel` order.
    public let histogram: [UInt32]
    /// Four waveforms of `waveformRows` × `waveformColumns`, in `Channel` order. Row 0 is 100%.
    public let waveform: [UInt32]
    public let waveformColumns: Int
    /// Square plot, Cb to the right and Cr upwards, neutral in the centre.
    public let vectorscope: [UInt32]

    public init(histogram: [UInt32], waveform: [UInt32], waveformColumns: Int, vectorscope: [UInt32]) {
        self.histogram = histogram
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
        let luma = histogram(.luma)
        return Double(luma.suffix(2).reduce(0, +)) / Double(max(1, sampleCount))
    }
}

/// False colour scale. The shader gets these limits, and the app shows them as a legend.
public struct FalseColorBand: Identifiable, Sendable {
    public let label: String
    /// Percent of the incoming signal.
    public let range: Range<Double>
    public let rgb: (r: UInt8, g: UInt8, b: UInt8)
    public var id: String { label }

    /// With a log curve, middle grey and the tones one stop above it are calculated, a fifth of a stop to either side.
    public static func bands(for curve: SignalCurve) -> [FalseColorBand] {
        func around(_ stops: Double) -> Range<Double> {
            let percent = [-0.2, 0.2].map { (curve.level(ofLight: 0.18 * pow(2, stops + $0)) * 1000).rounded() / 10 }
            return percent[0]..<percent[1]
        }
        let (crushed, dark, grey, skin) = switch curve {
        case .rec709: (3.0, 10.0, 38.0..<43.0, 52.0..<57.0)
        // Black already sits at 7.3%. “Near black” ends four stops below middle grey.
        case .canonLog3: (8.0, 10.2, around(0), around(1))
        }
        return [
            FalseColorBand(label: "Crushed", range: 0..<crushed, rgb: (110, 0, 160)),
            FalseColorBand(label: "Near black", range: crushed..<dark, rgb: (0, 70, 220)),
            FalseColorBand(label: "Middle grey", range: grey, rgb: (0, 180, 60)),
            FalseColorBand(label: curve == .rec709 ? "Skin" : "One stop over", range: skin, rgb: (255, 140, 170)),
            FalseColorBand(label: "Near clip", range: 90..<97, rgb: (255, 220, 0)),
            FalseColorBand(label: "Clipped", range: 97..<101, rgb: (230, 0, 0)),
        ]
    }
}
