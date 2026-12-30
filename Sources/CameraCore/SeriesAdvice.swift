import Foundation

/// Whether a series works with the current settings of the camera, and what helps. Only what really cannot work is blocked;
/// everything else is a tip, because photographers have their reasons.
public struct SeriesAdvice: Equatable, Sendable {
    public enum Kind: Sendable { case burst, exposureBracket, focusBracket, longExposure, interval }

    /// Why the series cannot start, `nil` if it can.
    public let blocker: String?
    /// What to keep in mind with these settings.
    public let tips: [String]

    public var isPossible: Bool { blocker == nil }

    public init(blocker: String?, tips: [String]) {
        self.blocker = blocker
        self.tips = tips
    }

    /// `capabilities` are those the camera reported. `bracket` and `longExposure` say what the app would do, as computed elsewhere.
    public static func check(_ kind: Kind, settings: [CameraSetting], capabilities: CameraCapabilities, bracket: Result<[BracketPlan.Frame], any Error>? = nil,
                             longExposure: Bool = true, usesLongExposure: Bool = false) -> SeriesAdvice {
        func value(_ key: SettingKey) -> String? { settings.first { $0.key == key }?.value }
        let mode = ExposureMode(value(.exposureMode) ?? value(.modeDial)), isAutoISO = value(.iso)?.lowercased() == "auto", isBulb = settings.isBulb
        var tips: [String] = []
        switch kind {
        case .exposureBracket:
            if case .failure(let error)? = bracket { return SeriesAdvice(blocker: error.localizedDescription, tips: []) }
            if mode == .shutterPriority { tips.append("In Tv the camera changes the aperture between the photos, so the depth of field changes too. Av or M keep it.") }
            if mode == .program { tips.append("In P the camera may change the aperture between the photos. Av or M keep the depth of field.") }
        case .focusBracket:
            guard capabilities.contains(.focusDrive) else { return SeriesAdvice(blocker: "The camera does not offer focus moves over USB. If Focus moved by is shown above, choose Camera, and it takes the series by itself.", tips: []) }
            if isBulb { tips.append("In BULB each photo would only be exposed for a moment. Choose M for a focus bracket.") } else if mode != .manual || isAutoISO {
                tips.append("The camera measures every photo again, so the brightness can change slightly from photo to photo. M with a fixed ISO keeps it the same.")
            }
        case .burst:
            guard capabilities.contains(.burst) else { return SeriesAdvice(blocker: "The camera does not offer holding the release over USB.", tips: []) }
            if isBulb { tips.append("In BULB, holding the release makes one long exposure instead of a burst.") }
        case .longExposure:
            // These modes let the app choose the speed, so the time is the reason.
            if !longExposure, [.manual, .shutterPriority, .flexible].contains(mode) {
                return SeriesAdvice(blocker: "The shutter speeds of the camera end at 30 seconds. Set the camera to BULB for longer, or enter a shorter time.", tips: [])
            }
            guard longExposure else {
                return SeriesAdvice(blocker: isBulb ? "The camera is in BULB, but does not offer opening the shutter over USB." : "In \(mode.name) the camera chooses the shutter speed. Choose M, Tv or Fv for up to 30 seconds, or BULB for longer.", tips: [])
            }
        case .interval:
            if usesLongExposure, !longExposure {
                return SeriesAdvice(blocker: isBulb ? "The camera is in BULB, but does not offer opening the shutter over USB." : "For long exposures, choose M, Tv or Fv for up to 30 seconds, or BULB for longer.", tips: [])
            }
            if mode != .manual && mode != .bulb || isAutoISO || value(.whiteBalance)?.lowercased().contains("auto") == true {
                tips.append("For a time-lapse, M with a fixed ISO and a fixed white balance keeps every photo the same, so the movie does not flicker.")
            }
        }
        return SeriesAdvice(blocker: nil, tips: tips)
    }
}

extension ExposureMode {
    var name: String {
        switch self {
        case .manual: "M"
        case .aperturePriority: "Av"
        case .shutterPriority: "Tv"
        case .program: "P"
        case .flexible: "Fv"
        case .bulb: "BULB"
        case .automatic: "A+"
        case .custom: "the custom mode"
        case .other: "this mode"
        }
    }
}
