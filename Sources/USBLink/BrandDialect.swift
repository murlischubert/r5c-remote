import CameraCore
import Foundation

/// Every brand has its own names for aperture, shutter speed and program. This turns them into those of Canon EOS, which the rest of the app speaks, and back.
struct BrandDialect {
    let brand: CameraBrand
    /// Name of the driver for each setting of the app, as found last.
    private var names: [String: String] = [:]
    /// Value of the driver for each value the app shows.
    private var values: [String: [String: String]] = [:]

    init(brand: CameraBrand) { self.brand = brand }

    /// Names of the driver for each setting of the app. The first one the camera has counts.
    private static let sources: [(key: String, names: [String])] = [
        ("autoexposuremode", ["expprogram"]), ("iso", ["iso"]),
        // Nikon has the generic time in rounded decimals too, and its own one as a fraction.
        ("shutterspeed", ["shutterspeed2", "shutterspeed"]), ("aperture", ["aperture", "f-number"]),
        ("exposurecompensation", ["exposurecompensation"]), ("meteringmode", ["exposuremetermode"]), ("focusmode", ["focusmode", "focusmode2"]),
        ("whitebalance", ["whitebalance"]), ("colortemperature", ["colortemperature"]), ("imageformat", ["imageformat", "imagequality"]),
        ("batterylevel", ["batterylevel"]), ("lensname", ["lensname"]), ("deviceversion", ["deviceversion"]), ("serialnumber", ["serialnumber"]),
    ]
    private static let programs = ["M": "Manual", "P": "P", "A": "AV", "S": "TV"]

    /// Only settings the app understands. The drivers of other brands list hundreds of raw numbers next to them.
    mutating func settings(_ raw: [HelperSetting]) -> [HelperSetting] {
        guard brand != .canon else { return raw }
        let byName = Dictionary(raw.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return Self.sources.compactMap { key, names in
            guard let item = names.lazy.compactMap({ byName[$0] }).first(where: { !$0.value.isEmpty || !$0.choices.isEmpty }) else { return nil }
            self.names[key] = item.name
            return translated(item, as: key)
        }
    }

    /// The answer of the driver after a change.
    mutating func setting(_ item: HelperSetting) -> HelperSetting {
        guard brand != .canon, let key = names.first(where: { $0.value == item.name })?.key else { return item }
        return translated(item, as: key)
    }

    /// How the driver calls what the app wants to set.
    func native(_ key: String, _ value: String) -> (name: String, value: String) {
        guard brand != .canon else { return (key, value) }
        return (names[key] ?? key, values[key]?[value] ?? value)
    }

    private mutating func translated(_ item: HelperSetting, as key: String) -> HelperSetting {
        var known: [String: String] = [:], choices: [String] = []
        for choice in item.choices {
            // BULB and T need a hand on the release, which the basic functions do not have.
            guard let shown = Self.shown(choice, as: key), key != "shutterspeed" || ShutterSpeed.seconds(shown) != nil, known[shown] == nil else { continue }
            known[shown] = choice
            choices.append(shown)
        }
        // The app counts from short to long and from open to closed in any case, but people expect the order of a Canon: longest first.
        if key == "shutterspeed" { choices.sort { (ShutterSpeed.seconds($0) ?? 0) > (ShutterSpeed.seconds($1) ?? 0) } }
        values[key] = known
        // The program belongs to the dial on the body, and other values than the camera lists are refused by it.
        return HelperSetting(name: key, label: item.label, value: Self.shown(item.value, as: key) ?? item.value, choices: choices, isReadOnly: item.isReadOnly || key == "autoexposuremode" || key == "meteringmode")
    }

    /// `nil` for a value that means nothing to the app.
    static func shown(_ value: String, as key: String) -> String? {
        switch key {
        case "aperture":
            let text = value.lowercased().hasPrefix("f/") ? String(value.dropFirst(2)) : value
            return Double(text).map { $0 > 0 && $0 < 200 } == true ? text : nil
        case "shutterspeed": return speed(value)
        case "autoexposuremode": return programs[value] ?? value
        case "iso": return value.hasPrefix("Auto") ? "Auto" : value
        case "whitebalance": return value == "Automatic" ? "Auto" : value
        default: return value
        }
    }

    /// “10/16” becomes “0.6”, “60s” becomes “60” and “15m” becomes “900”. Fractions with 1 on top stay, as photographers read them.
    private static func speed(_ value: String) -> String? {
        let text = value.lowercased()
        if text == "bulb" { return "Bulb" }
        if text.hasSuffix("m"), let minutes = Double(text.dropLast()) { return number(minutes * 60) }
        if text.hasSuffix("s"), let seconds = Double(text.dropLast()) { return number(seconds) }
        let parts = text.split(separator: "/").compactMap { Double($0) }
        if parts.count == 2, parts[0] > 0, parts[1] > 0 {
            if parts[0] == 1 { return value }
            let seconds = parts[0] / parts[1]
            // For example 10/1600, which is 1/160.
            return seconds < 0.3 ? "1/\(number((1 / seconds).rounded()))" : number((seconds * 10).rounded() / 10)
        }
        return Double(text).map(number)
    }

    private static func number(_ value: Double) -> String { value == value.rounded() && abs(value) < 1e9 ? String(Int(value)) : String(value) }
}
