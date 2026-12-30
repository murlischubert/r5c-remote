import Foundation

public enum CameraMode: String, Identifiable, Sendable {
    case photo, video
    public var id: Self { self }
}

/// Open key space: real backends also report settings that have no name here.
public struct SettingKey: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let iso = SettingKey(rawValue: "iso")
    public static let aperture = SettingKey(rawValue: "aperture")
    public static let shutterSpeed = SettingKey(rawValue: "shutterspeed")
    public static let whiteBalance = SettingKey(rawValue: "whitebalance")
    public static let focusMode = SettingKey(rawValue: "focusmode")
    public static let battery = SettingKey(rawValue: "batterylevel")
    public static let exposureMode = SettingKey(rawValue: "autoexposuremode")
    public static let modeDial = SettingKey(rawValue: "autoexposuremodedial")
    public static let exposureCompensation = SettingKey(rawValue: "exposurecompensation")
    public static let driveMode = SettingKey(rawValue: "drivemode")
    // VIDEO mode. `shutterSpeed` holds the shutter value there too, as angle, speed or frequency.
    public static let shutterMode = SettingKey(rawValue: "shuttermode")
    public static let isoMode = SettingKey(rawValue: "isomode")
    public static let baseISO = SettingKey(rawValue: "baseiso")
    public static let irisMode = SettingKey(rawValue: "irismode")
    public static let colorTemperature = SettingKey(rawValue: "colortemperature")
    /// The camera takes a focus series by itself with one press of the release.
    public static let focusBracketing = SettingKey(rawValue: "focusbracketing")
    public static let focusBracketingShots = SettingKey(rawValue: "focusbracketingshots")
    public static let focusBracketingIncrement = SettingKey(rawValue: "focusbracketingincrement")
    public static let colorCompensation = SettingKey(rawValue: "colorcompensation")
    public static let fullAuto = SettingKey(rawValue: "fullauto")
}

/// How the raw values of a setting are written for people. The camera always gets the raw value.
public enum ValueFormat: Equatable, Sendable {
    case plain, aperture, angle, kelvin, hertz, gain
    /// Exposure compensation in stops, written in thirds as on the camera, for example “+⅓ EV”.
    case stops
    /// Shutter speeds of one second and more get their unit, for example “30 s”.
    case shutter
    /// A time given in seconds, written in minutes where that is easier, for example “10 min”.
    case duration
    /// Readable names for code words such as “awb”.
    case named([String: String])

    private static func stops(_ value: String) -> String {
        guard let number = Double(value), abs(number) < 1000 else { return value }
        let size = abs(number), whole = Int(size.rounded(.down)), rest = size - Double(whole), sign = number < 0 ? "−" : "+"
        // Cameras set to half stops list 0.5, 1.5 and so on; in thirds they write 0.3 and 0.6.
        if abs(rest - 0.5) < 0.05 { return sign + (whole == 0 ? "½" : "\(whole)½") + " EV" }
        let thirds = Int((size * 3).rounded()), full = thirds / 3, part = ["", "⅓", "⅔"][thirds % 3]
        return thirds == 0 ? "0 EV" : sign + (full == 0 ? part : "\(full)\(part)") + " EV"
    }

    private static func duration(_ value: String) -> String {
        guard let seconds = Int(value), seconds > 0, seconds < 86_400 else { return value }
        return seconds < 60 || seconds % 60 != 0 ? "\(seconds) s" : seconds % 3600 == 0 ? "\(seconds / 3600) h" : "\(seconds / 60) min"
    }

    public func text(_ value: String) -> String {
        switch self {
        case .plain: value
        // Cinema lenses report transmission, for example “T5.0”.
        case .aperture: Double(value) != nil ? "f/\(value)" : value.first == "F" && Double(value.dropFirst()) != nil ? "f/\(value.dropFirst())" : value
        case .angle: Double(value).map { "\(Self.trimmed($0))°" } ?? value
        case .kelvin: Int(value) != nil ? "\(value) K" : value
        case .hertz: Double(value) != nil ? "\(value) Hz" : value
        case .gain: Double(value) != nil ? "\(value) dB" : value
        case .named(let names): names[value] ?? value
        case .stops: Self.stops(value)
        case .shutter: Double(value) != nil ? "\(value) s" : value
        case .duration: Self.duration(value)
        }
    }

    private static func trimmed(_ number: Double) -> String { number == number.rounded() && abs(number) < 1e9 ? String(Int(number)) : String(number) }
}

public struct CameraSetting: Identifiable, Equatable, Sendable {
    public let key: SettingKey
    public let label: String
    public let group: String
    public let value: String
    /// Empty together with `isReadOnly == false` means free text.
    public let choices: [String]
    public let isReadOnly: Bool
    /// The camera only offers “one step up” and “one step down”, without a list of values.
    public let isStepped: Bool
    public let format: ValueFormat
    /// Why the setting cannot be changed at the moment, if the camera decides it itself.
    public let reason: String?
    public var id: SettingKey { key }
    public var displayValue: String { format.text(value) }

    public init(key: SettingKey, label: String, group: String, value: String, choices: [String], isReadOnly: Bool = false, isStepped: Bool = false,
                format: ValueFormat? = nil, reason: String? = nil) {
        self.key = key
        self.label = label
        self.group = group
        self.value = value
        self.choices = choices
        self.isReadOnly = isReadOnly
        self.isStepped = isStepped
        self.format = format ?? (key == .aperture ? .aperture : key == .exposureMode || key == .modeDial ? .named(ExposureMode.names) : .plain)
        self.reason = reason
    }

    public func with(value: String, isReadOnly: Bool? = nil) -> CameraSetting {
        CameraSetting(key: key, label: label, group: group, value: value, choices: choices, isReadOnly: isReadOnly ?? self.isReadOnly, isStepped: isStepped, format: format, reason: reason)
    }

    /// The same setting, which the camera decides itself for now.
    public func locked(_ reason: String) -> CameraSetting {
        CameraSetting(key: key, label: label, group: group, value: value, choices: choices, isReadOnly: true, isStepped: isStepped, format: format, reason: reason)
    }

    public func with(choices: [String]) -> CameraSetting {
        CameraSetting(key: key, label: label, group: group, value: value, choices: choices, isReadOnly: isReadOnly, isStepped: isStepped, format: format, reason: reason)
    }
}

/// What a camera in VIDEO mode reports by itself, whoever pressed the button.
public struct CameraStatus: Equatable, Sendable {
    public enum Recording: Equatable, Sendable { case standby, recording, unknown }

    public struct Slot: Equatable, Identifiable, Sendable {
        public enum State: Equatable, Sendable { case ready, empty, protected, unknown }
        public let name: String
        public let state: State
        /// Remaining recording time.
        public let minutes: Int?
        public let isSelected: Bool
        public var id: String { name }

        public init(name: String, state: State, minutes: Int?, isSelected: Bool) {
            self.name = name
            self.state = state
            self.minutes = minutes
            self.isSelected = isSelected
        }
    }

    public var recording: Recording
    /// The recording command in the camera's words, for example “S&F STBY”.
    public var recordingText: String
    public var timecode: String?
    public var format: String?
    public var slots: [Slot]

    public init(recording: Recording, recordingText: String, timecode: String? = nil, format: String? = nil, slots: [Slot] = []) {
        self.recording = recording
        self.recordingText = recordingText
        self.timecode = timecode
        self.format = format
        self.slots = slots
    }
}

public struct CameraCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let settings = CameraCapabilities(rawValue: 1 << 0)
    public static let stillCapture = CameraCapabilities(rawValue: 1 << 1)
    public static let movieRecording = CameraCapabilities(rawValue: 1 << 2)
    public static let liveView = CameraCapabilities(rawValue: 1 << 3)
    public static let focusDrive = CameraCapabilities(rawValue: 1 << 4)
    public static let fileTransfer = CameraCapabilities(rawValue: 1 << 5)
    /// The release can be held down, for continuous shooting.
    public static let burst = CameraCapabilities(rawValue: 1 << 6)
    /// The shutter can be opened and closed at will, if the camera is in BULB mode.
    public static let bulb = CameraCapabilities(rawValue: 1 << 7)
    /// The camera tells where it focuses.
    public static let focusFrames = CameraCapabilities(rawValue: 1 << 8)
    /// A click in the live view moves the focus point there and focuses.
    public static let touchFocus = CameraCapabilities(rawValue: 1 << 9)
}

public struct CameraInfo: Equatable, Sendable {
    public let model: String
    public let mode: CameraMode
    public let capabilities: CameraCapabilities
    /// Tells two cameras of the same model apart, until the app quits. Nobody can read the serial number from it.
    public let identity: Int?

    public init(model: String, mode: CameraMode, capabilities: CameraCapabilities, identity: Int? = nil) {
        self.identity = identity
        self.model = model
        self.mode = mode
        self.capabilities = capabilities
    }
}

/// A file on the camera's card.
public struct CapturedFile: Codable, Hashable, Sendable {
    public let folder: String
    public let name: String
    /// Where the file already waits on this Mac, for cameras that only hand it over and do not keep it for a second question.
    public let localPath: String?
    /// The camera has handed this photo over, and nobody knows whether it is on its card too. Never true for a Canon.
    public let isHandedOver: Bool

    public init(folder: String, name: String, localPath: String? = nil, isHandedOver: Bool = false) {
        self.folder = folder
        self.name = name
        self.localPath = localPath
        self.isHandedOver = isHandedOver || localPath != nil
    }

    /// The same for all files of one photo: RAW and JPEG, or copies on both cards.
    public var stem: String { (name as NSString).deletingPathExtension }
}

/// How a photo is taken.
public enum Exposure: Hashable, Sendable {
    /// With the settings of the camera, which focuses first if autofocus is on.
    case standard
    /// With the settings of the camera, if possible without focusing again, so that a series stays consistent.
    case keepingFocus
    /// With the settings of the camera, and never with focusing: the app has put the focus where it is.
    case lockedFocus
    /// The shutter stays open this long. The camera has to be in BULB mode.
    case bulb(Duration)
}

/// One release. RAW+JPEG or recording to both cards produces several files.
public struct CaptureResult: Equatable, Sendable {
    public let files: [CapturedFile]
    public let date: Date
    public var fileName: String { files.map(\.name).joined(separator: " + ") }

    public init(files: [CapturedFile], date: Date) {
        self.files = files
        self.date = date
    }
}

extension [CameraSetting] {
    /// The shutter opens and closes with the release. On the R5 C, BULB is a mode of its own.
    public var isBulb: Bool { contains { [.exposureMode, .modeDial, .shutterSpeed].contains($0.key) && $0.value.lowercased() == "bulb" } }
}

public enum DriveMode {
    /// Canon's names for the words of libgphoto2.
    public static let names = [
        "Super high speed continuous shooting": "High speed +", "Continuous high speed": "High speed", "Continuous low speed": "Low speed",
        "Timer 10 sec": "Self-timer 10 s", "Timer 2 sec": "Self-timer 2 s", "Continuous timer": "Self-timer, series",
    ]

    /// Modes that keep shooting while the release is held, fastest first.
    public static func burstModes(_ choices: [String]) -> [String] {
        func rank(_ name: String) -> Int { name.contains("super") ? 0 : name.contains("high") || name.contains(" hs ") ? 1 : name.contains("low") || name.contains(" ls ") ? 3 : 2 }
        return choices.filter { $0.lowercased().contains("continuous") && !$0.lowercased().contains("timer") }
            .enumerated().sorted { (rank($0.element.lowercased()), $0.offset) < (rank($1.element.lowercased()), $1.offset) }.map(\.element)
    }
}

public enum ShutterSpeed {
    /// The value closest to `seconds`, if there is one within a fifth of a stop.
    public static func closest(to seconds: Double, in choices: [String]) -> String? {
        guard seconds > 0 else { return nil }
        let distances = choices.compactMap { choice in self.seconds(choice).map { (choice, abs(log2($0 / seconds))) } }
        return distances.min { $0.1 < $1.1 }.flatMap { $0.1 <= 0.2 ? $0.0 : nil }
    }

    /// Seconds for values such as “1/125” or “0.5”, `nil` for “Auto” or “Bulb”.
    public static func seconds(_ value: String) -> Double? {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).map { Double($0) }
        switch parts.count {
        case 1: return parts[0].flatMap { $0 > 0 ? $0 : nil }
        case 2:
            guard let top = parts[0], let bottom = parts[1], top > 0, bottom > 0 else { return nil }
            return top / bottom
        default: return nil
        }
    }
}

public enum FocusDirection: String, CaseIterable, Sendable {
    case near, far
    public var reversed: FocusDirection { self == .near ? .far : .near }
}

public enum FocusStepSize: String, CaseIterable, Sendable { case small, medium, large }

public enum CameraError: Error, Equatable, LocalizedError {
    case notConnected
    case notFound
    /// Another program holds the camera.
    case inUse
    /// Another device is connected to the camera's Browser Remote.
    case sessionTaken
    case loginFailed
    case unreachable(String)
    case unsupported(String)
    case readOnly(SettingKey)
    case invalidValue(SettingKey, String)
    case invalidPlan(String)
    case deviceFailure(String)
    /// The camera is still working, for example writing photos to its card. Asking again later helps.
    case busy
    /// The connection is gone and has to be set up again.
    case connectionLost(String)

    public var isConnectionLost: Bool { if case .connectionLost = self { true } else { false } }
    public var isDeviceFailure: Bool { if case .deviceFailure = self { true } else { false } }

    public var errorDescription: String? {
        switch self {
        case .notConnected: "No camera connected."
        case .notFound: "No Canon EOS camera found. Check that it is switched on, that its PIN has been entered, and that the cable carries data."
        case .inUse: "macOS or another app is using the camera."
        case .sessionTaken: "Browser Remote is in use on another device. The camera accepts only one at a time, and it can take 30 seconds until it is free again. If nothing else is connected, check user name and password."
        case .loginFailed: "The camera did not accept the user name or password."
        case .unreachable(let address): "No camera answers at \(address). Check that the switch is on VIDEO (Cinema), that the network is connected on the camera, and that the Mac is on the same network. If macOS has asked about devices on the local network, allow it and connect again."
        case .unsupported(let what): "Not supported by this connection: \(what)."
        case .readOnly(let key): "“\(key.rawValue)” is read-only."
        case .invalidValue(let key, let value): "“\(value)” is not a valid value for “\(key.rawValue)”."
        case .invalidPlan(let reason): reason
        case .busy: "The camera is busy, for example still writing photos to its card. Try again in a moment."
        case .deviceFailure(let reason), .connectionLost(let reason): reason
        }
    }
}
