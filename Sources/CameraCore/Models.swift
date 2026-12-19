import Foundation

public enum CameraMode: String, Sendable { case photo, video }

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
}

public struct CameraSetting: Identifiable, Equatable, Sendable {
    public let key: SettingKey
    public let label: String
    public let group: String
    public let value: String
    /// Empty together with `isReadOnly == false` means free text.
    public let choices: [String]
    public let isReadOnly: Bool
    public var id: SettingKey { key }

    public init(key: SettingKey, label: String, group: String, value: String, choices: [String], isReadOnly: Bool = false) {
        self.key = key
        self.label = label
        self.group = group
        self.value = value
        self.choices = choices
        self.isReadOnly = isReadOnly
    }

    public func with(value: String) -> CameraSetting {
        CameraSetting(key: key, label: label, group: group, value: value, choices: choices, isReadOnly: isReadOnly)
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
}

public struct CameraInfo: Equatable, Sendable {
    public let model: String
    public let mode: CameraMode
    public let capabilities: CameraCapabilities

    public init(model: String, mode: CameraMode, capabilities: CameraCapabilities) {
        self.model = model
        self.mode = mode
        self.capabilities = capabilities
    }
}

/// A file on the camera's card.
public struct CapturedFile: Codable, Hashable, Sendable {
    public let folder: String
    public let name: String

    public init(folder: String, name: String) {
        self.folder = folder
        self.name = name
    }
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

public enum ShutterSpeed {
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
    case unsupported(String)
    case readOnly(SettingKey)
    case invalidValue(SettingKey, String)
    case invalidPlan(String)
    case deviceFailure(String)
    /// The connection is gone and has to be set up again.
    case connectionLost(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: "No camera connected."
        case .notFound: "No Canon EOS camera found. Check that it is switched on, that its PIN has been entered, and that the cable carries data."
        case .inUse: "macOS or another app is using the camera."
        case .unsupported(let what): "Not supported by this connection: \(what)."
        case .readOnly(let key): "“\(key.rawValue)” is read-only."
        case .invalidValue(let key, let value): "“\(value)” is not a valid value for “\(key.rawValue)”."
        case .invalidPlan(let reason): reason
        case .deviceFailure(let reason), .connectionLost(let reason): reason
        }
    }
}
