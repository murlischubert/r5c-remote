import Foundation

/// The exposure mode of a camera in PHOTO mode, from the names of libgphoto2 and of the simulator.
public enum ExposureMode: Equatable, Sendable {
    case manual, aperturePriority, shutterPriority, program, flexible, bulb, automatic, custom, other

    public init(_ value: String?) {
        switch value?.lowercased() {
        case "manual", "m": self = .manual
        case "av": self = .aperturePriority
        case "tv": self = .shutterPriority
        case "p": self = .program
        case "fv": self = .flexible
        case "bulb", "b": self = .bulb
        case "custom": self = .custom
        // A+ in the names of libgphoto2. Other names, such as scene modes or unknown values, lock nothing, because nobody knows what they allow.
        case "auto", "green", "a+": self = .automatic
        default: self = .other
        }
    }

    /// Canon's names for the words of libgphoto2.
    public static let names = ["Manual": "M", "AV": "Av", "TV": "Tv", "Bulb": "BULB", "Auto": "A+", "Green": "A+", "Custom": "C1–C3"]

    /// The modes of the EOS R5 C in PHOTO mode, after its manual: A+, Fv, P, Tv, Av, M, BULB and the custom modes.
    public static let eosR5C: Set = ["P", "TV", "AV", "Manual", "Bulb", "Fv", "Auto", "Green", "Custom"]
}

/// What the camera decides itself in its current mode. Such settings are shown, but cannot be changed, and say why.
public enum SettingRules {
    public static func apply(_ settings: [CameraSetting]) -> [CameraSetting] {
        func value(_ key: SettingKey) -> String? { settings.first { $0.key == key }?.value }
        let mode = ExposureMode(value(.exposureMode) ?? value(.modeDial)), isAutoISO = value(.iso)?.lowercased() == "auto"
        return settings.map { setting in
            guard !setting.isReadOnly else { return setting }
            if let reason = reason(setting.key, mode: mode, isAutoISO: isAutoISO) { return setting.locked(reason) }
            // A list with a single value: the camera allows nothing else at the moment.
            if setting.choices.count == 1, !setting.isStepped { return setting.locked("The camera offers no other value at the moment, for example because of the exposure mode or another setting.") }
            return setting
        }
    }

    private static func reason(_ key: SettingKey, mode: ExposureMode, isAutoISO: Bool) -> String? {
        switch (mode, key) {
        case (.aperturePriority, .shutterSpeed): "In Av, the camera chooses the shutter speed. Choose M or Tv to set it."
        case (.shutterPriority, .aperture): "In Tv, the camera chooses the aperture. Choose M or Av to set it."
        case (.program, .shutterSpeed), (.program, .aperture): "In P, the camera chooses shutter speed and aperture. Choose M, Av or Tv to set them."
        case (.bulb, .shutterSpeed): "In BULB, the shutter stays open as long as the release is pressed. Set the time under Long Exposure in Bracketing & Series."
        case (.bulb, .exposureCompensation): "BULB has no automatic exposure to correct."
        case (.manual, .exposureCompensation) where !isAutoISO: "In M with a fixed ISO, you set the exposure yourself. Exposure compensation works in M only with ISO on Auto."
        case (.automatic, .iso), (.automatic, .shutterSpeed), (.automatic, .aperture), (.automatic, .exposureCompensation), (.automatic, .whiteBalance):
            "In A+, the camera chooses this itself. Choose Fv, P, Tv, Av or M to set it."
        default: nil
        }
    }
}
