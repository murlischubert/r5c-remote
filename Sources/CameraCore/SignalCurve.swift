import Foundation

/// How light becomes signal level, as chosen in the camera's custom picture file.
/// Levels run from 0 (code 64 of 10 bits) to 1 (code 940), light is relative reflectance: 0.18 is middle grey.
public enum SignalCurve: String, CaseIterable, Codable, Identifiable, Sendable {
    case rec709 = "Rec.709", canonLog3 = "Canon Log 3"
    public var id: Self { self }

    public func level(ofLight light: Double) -> Double {
        switch self {
        case .rec709: light < 0.018 ? 4.5 * light : 1.099 * pow(light, 0.45) - 0.099
        case .canonLog3: CanonLog3.encode(light)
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
