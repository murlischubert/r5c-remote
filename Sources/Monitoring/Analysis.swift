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

    public init(zebra: Bool = false, zebraThreshold: Double = 95, peaking: Bool = false,
                peakingThreshold: Int = 120, falseColor: Bool = false, lutStrength: Double = 1, expandsRange: Bool = false) {
        self.zebra = zebra
        self.zebraThreshold = zebraThreshold
        self.peaking = peaking
        self.peakingThreshold = peakingThreshold
        self.falseColor = falseColor
        self.lutStrength = lutStrength
        self.expandsRange = expandsRange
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

/// False colour scale, shared by the legend in the app and the documentation. The shader uses the same limits.
public struct FalseColorBand: Identifiable, Sendable {
    public let label: String
    public let range: Range<Double>
    public let rgb: (r: UInt8, g: UInt8, b: UInt8)
    public var id: String { label }

    public static let all: [FalseColorBand] = [
        FalseColorBand(label: "Crushed", range: 0..<3, rgb: (110, 0, 160)),
        FalseColorBand(label: "Near black", range: 3..<10, rgb: (0, 70, 220)),
        FalseColorBand(label: "Middle grey", range: 38..<43, rgb: (0, 180, 60)),
        FalseColorBand(label: "Skin", range: 52..<57, rgb: (255, 140, 170)),
        FalseColorBand(label: "Near clip", range: 90..<97, rgb: (255, 220, 0)),
        FalseColorBand(label: "Clipped", range: 97..<101, rgb: (230, 0, 0)),
    ]
}
