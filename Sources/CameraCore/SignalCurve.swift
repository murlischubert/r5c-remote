import Foundation

/// How light becomes signal level, as chosen in the camera's custom picture file.
/// Levels run from 0 (code 64 of 10 bits) to 1 (code 940), light is relative reflectance: 0.18 is middle grey, 1 is a white sheet of paper.
public enum SignalCurve: String, CaseIterable, Codable, Identifiable, Sendable {
    case rec709 = "Rec.709", canonLog3 = "Canon Log 3", pq = "PQ", hlg = "HLG"
    /// BT.709 Wide DR of the R5 C: for normal screens, but with more range in the highlights. Canon has not published its formula.
    case wideDR = "BT.709 Wide DR"
    public var id: Self { self }

    /// Whether a level can be translated into light. Otherwise, only percent of the signal are certain, and light and stops are an estimate with the curve of Rec.709.
    public var isKnown: Bool { self != .wideDR }

    public func level(ofLight light: Double) -> Double {
        switch self {
        case .rec709, .wideDR: light < 0.018 ? 4.5 * light : 1.099 * pow(light, 0.45) - 0.099
        case .canonLog3: CanonLog3.encode(light)
        case .pq: PQ.encode(HLG.nits(ofLight: light))
        case .hlg: HLG.encode(light * HLG.whiteLight)
        }
    }

    public func light(ofLevel level: Double) -> Double {
        switch self {
        case .rec709, .wideDR: level < 0.081 ? level / 4.5 : pow((level + 0.099) / 1.099, 1 / 0.45)
        case .canonLog3: CanonLog3.decode(level)
        case .pq: HLG.light(ofNits: PQ.decode(level))
        case .hlg: HLG.decode(level) / HLG.whiteLight
        }
    }

    /// Stops above (positive) or below middle grey, `nil` for black.
    public func stops(ofLevel level: Double) -> Double? {
        guard isKnown else { return nil }
        let light = light(ofLevel: level)
        return light > 0.18 / 4096 ? log2(light / 0.18) : nil
    }

    /// Brightness on the display in cd/m². Absolute for PQ, on a display with 1000 cd/m² for HLG, and `nil` for signals without a fixed brightness.
    public func nits(ofLevel level: Double) -> Double? {
        switch self {
        case .rec709, .wideDR, .canonLog3: nil
        case .pq: PQ.decode(level)
        case .hlg: HLG.nits(ofLight: light(ofLevel: level))
        }
    }

    public func level(ofNits nits: Double) -> Double? {
        switch self {
        case .rec709, .wideDR, .canonLog3: nil
        case .pq: PQ.encode(nits)
        case .hlg: level(ofLight: HLG.light(ofNits: nits))
        }
    }

    public var isHDR: Bool { self == .pq || self == .hlg }
    /// Pictures for normal screens can be shown as they are. Everything else needs a LUT to look right there.
    public var needsViewingLUT: Bool { self == .canonLog3 || isHDR }
}

/// The primaries of the signal. They decide how colors are written as Y, Cb and Cr.
public enum SignalSpace: String, CaseIterable, Codable, Identifiable, Sendable {
    case bt709 = "BT.709", bt2020 = "BT.2020", cinemaGamut = "C.Gamut"
    public var id: Self { self }

    /// Share of red and blue in the brightness. The R5 C does not say which matrix it uses with C.Gamut. The picture arrives as red, green and blue,
    /// so this only decides about the shape of the vectorscope, and its marks move along.
    public var luma: (red: Double, blue: Double) { self == .bt2020 ? (0.2627, 0.0593) : (0.2126, 0.0722) }

    /// Red, green and blue light in the primaries of Rec. 709, row by row. All have the same white, D65.
    public var toRec709: [[Double]] {
        switch self {
        case .bt709: [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        case .bt2020: [[1.6605, -0.5876, -0.0729], [-0.1246, 1.1329, -0.0083], [-0.0182, -0.1006, 1.1188]]
        case .cinemaGamut: [[1.9239, -0.7988, -0.1251], [-0.2043, 1.4959, -0.2916], [-0.0237, -0.4201, 1.4438]]
        }
    }
}

/// Canon Log 3 in Canon's formula of 2016, which is written for levels from code 64 to 940.
/// The version of 2020 describes the same curve for codes divided by 1023, so its 34.3% for middle grey is the same level as 32.8% here.
public enum CanonLog3 {
    public static func encode(_ light: Double) -> Double {
        let x = light / 0.9
        if x < linear(0.04076162) { return -0.42889912 * log10(1 - x * 14.98325) + 0.07623209 }
        if x <= linear(0.105357102) { return 2.3069815 * x + 0.073059361 }
        return 0.42889912 * log10(x * 14.98325 + 1) + 0.069886632
    }

    public static func decode(_ level: Double) -> Double {
        let x = if level < 0.04076162 { -(pow(10, (0.07623209 - level) / 0.42889912) - 1) / 14.98325 }
            else if level <= 0.105357102 { linear(level) }
            else { (pow(10, (level - 0.069886632) / 0.42889912) - 1) / 14.98325 }
        return x * 0.9
    }

    private static func linear(_ level: Double) -> Double { (level - 0.073059361) / 2.3069815 }
}

/// Perceptual Quantizer of SMPTE ST 2084 and ITU-R BT.2100: each level is a fixed brightness of the display, up to 10,000 cd/m².
public enum PQ {
    private static let m1 = 2610.0 / 16384, m2 = 2523.0 / 4096 * 128, c1 = 3424.0 / 4096, c2 = 2413.0 / 4096 * 32, c3 = 2392.0 / 4096 * 32

    public static func encode(_ nits: Double) -> Double {
        let y = pow(max(0, nits) / 10000, m1)
        return pow((c1 + c2 * y) / (1 + c3 * y), m2)
    }

    public static func decode(_ level: Double) -> Double {
        let e = pow(max(0, level), 1 / m2)
        return 10000 * pow(max(0, e - c1) / (c2 - c3 * e), 1 / m1)
    }
}

/// Hybrid Log-Gamma of ITU-R BT.2100. Light runs from 0 to 1, the brightest the signal can hold.
/// ITU-R BT.2408 puts a white sheet of paper at 75%, which is 203 cd/m² on a display with 1000 cd/m², and middle grey at 38%, which is 26 cd/m².
public enum HLG {
    private static let a = 0.17883277, b = 1 - 4 * 0.17883277, c = 0.5 - 0.17883277 * log(4 * 0.17883277)
    /// Light of a white sheet of paper.
    public static let whiteLight = decode(0.75)

    public static func encode(_ light: Double) -> Double {
        let light = max(0, light)
        return light <= 1.0 / 12 ? (3 * light).squareRoot() : a * log(12 * light - b) + c
    }

    public static func decode(_ level: Double) -> Double {
        let level = max(0, level)
        return level <= 0.5 ? level * level / 3 : (exp((level - c) / a) + b) / 12
    }

    /// The gamma of 1.2 belongs to a display with 1000 cd/m². PQ gets the same brightness, so both signals agree on where middle grey is.
    static func nits(ofLight light: Double) -> Double { 1000 * pow(max(0, light) * whiteLight, 1.2) }
    static func light(ofNits nits: Double) -> Double { pow(max(0, nits) / 1000, 1 / 1.2) / whiteLight }
}
