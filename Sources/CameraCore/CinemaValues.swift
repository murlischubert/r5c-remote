import Foundation

/// Values of the R5 C in VIDEO mode, as far as Canon's manual lists them. A real camera reports its own lists.
public enum CinemaValues {
    /// Base ISO depends on the curve. At these two values the sensor has its full dynamic range.
    public static func baseISO(_ curve: SignalCurve) -> (low: Int, high: Int) {
        switch curve {
        case .canonLog3: (800, 3200)
        case .wideDR, .pq, .hlg: (400, 1600)
        case .rec709: (160, 640)
        }
    }

    /// Fixed angles, plus those that equal 1/120 to 1/25 s at this frame rate and therefore do not flicker.
    public static func angles(frameRate: Double) -> [String] {
        let times: [Double] = [1.0 / 120, 1.0 / 100, 1.0 / 60, 1.0 / 50, 1.0 / 40, 3.0 / 100, 1.0 / 30, 1.0 / 25]
        let steady: [Double] = times.map { $0 * frameRate * 360 }.filter { $0 <= 360 }
        let fixed: [Double] = [360, 240, 180, 120, 90, 60, 45, 30, 22.5, 15, 11.25]
        let names = Set((fixed + steady).map { String(format: "%.2f", $0) })
        return names.sorted { (Double($0) ?? 0) > (Double($1) ?? 0) }
    }
    static let speeds = ["1/24", "1/25", "1/30", "1/40", "1/48", "1/50", "1/60", "1/80", "1/100", "1/120", "1/160", "1/200", "1/250", "1/320", "1/400", "1/500", "1/640", "1/800", "1/1000", "1/1250", "1/1600", "1/2000"]
    static let scans = ["23.98", "24.00", "25.00", "29.97", "48.00", "50.00", "59.94", "60.00", "75.00", "100.00", "120.00"]
    static let irises = ["2.8", "3.2", "3.5", "4.0", "4.5", "5.0", "5.6", "6.3", "7.1", "8.0", "9.0", "10", "11", "13", "14", "16", "18", "20", "22"]
    static let isos = ["160", "200", "250", "320", "400", "500", "640", "800", "1000", "1250", "1600", "2000", "2500", "3200", "4000", "5000", "6400", "8000", "10000", "12800", "16000", "20000", "25600"]
    /// Kelvin of the fixed presets.
    static let presets = ["daylight": "5600", "tungsten": "3200"]

    static func shutter(mode: String, frameRate: Double) -> CameraSetting {
        let (value, choices, format): (String, [String], ValueFormat) = switch mode {
        case "speed": ("1/50", speeds, .plain)
        case "cls": ("50.00", scans, .hertz)
        case "off": ("Off", [], .plain)
        default: ("180.00", angles(frameRate: frameRate), .angle)
        }
        return CameraSetting(key: .shutterSpeed, label: "Shutter", group: "Exposure", value: value, choices: choices, isReadOnly: choices.isEmpty, format: format)
    }

    static func settings(curve: SignalCurve, frameRate: Double) -> [CameraSetting] {
        let base = baseISO(curve)
        return [
            CameraSetting(key: .iso, label: "ISO / Gain", group: "Exposure", value: "\(base.low)", choices: isos),
            CameraSetting(key: .baseISO, label: "Base ISO", group: "Exposure", value: "\(base.low)", choices: ["Auto", "\(base.low)", "\(base.high)"]),
            shutter(mode: "angle", frameRate: frameRate),
            CameraSetting(key: .shutterMode, label: "Shutter mode", group: "Exposure", value: "angle", choices: ["angle", "speed", "cls", "off"],
                          format: .named(["angle": "Angle", "speed": "Speed", "cls": "Clear Scan", "off": "Off"])),
            CameraSetting(key: .aperture, label: "Iris", group: "Exposure", value: "4.0", choices: irises),
            CameraSetting(key: .irisMode, label: "Iris mode", group: "Exposure", value: "maniris", choices: ["maniris", "autoiris"], format: .named(["maniris": "Manual", "autoiris": "Auto"])),
            CameraSetting(key: SettingKey(rawValue: "aeshift"), label: "AE shift", group: "Exposure", value: "±0.0", choices: [], isReadOnly: true),
            CameraSetting(key: .whiteBalance, label: "White balance", group: "Color", value: "kelvin", choices: ["awb", "daylight", "tungsten", "kelvin"],
                          format: .named(["awb": "Auto", "daylight": "Daylight", "tungsten": "Tungsten", "kelvin": "Kelvin"])),
            CameraSetting(key: .colorTemperature, label: "Temperature", group: "Color", value: "5600", choices: stride(from: 2000, through: 15000, by: 100).map(String.init), format: .kelvin),
            CameraSetting(key: .colorCompensation, label: "CC", group: "Color", value: "0", choices: (-20...20).map(String.init)),
            CameraSetting(key: .focusMode, label: "AF operation", group: "Focus", value: "off", choices: ["off", "continuous"], format: .named(["off": "Manual", "continuous": "Continuous"])),
            CameraSetting(key: .battery, label: "Battery", group: "Status", value: "80% · 95 min", choices: [], isReadOnly: true),
        ]
    }

    /// Exposure time of a shutter setting. Switched off, the shutter stays open for the whole frame.
    public static func seconds(_ value: String, mode: String, frameRate: Double) -> Double {
        switch mode {
        case "angle": (Double(value) ?? 180) / 360 / frameRate
        case "speed", "slow": ShutterSpeed.seconds(value) ?? 1 / frameRate
        case let mode where mode.hasPrefix("cl"): Double(value).map { 1 / $0 } ?? 1 / frameRate
        default: 1 / frameRate
        }
    }
}
