import CameraCore
import Foundation

/// Messages between the app and `r5c-usb-helper`. Strictly one reply per request, in order.
public enum HelperRequest: Codable, Equatable, Sendable {
    /// Lists cameras by their USB identifiers. Sends nothing to the camera.
    case detect
    case open(HelperCamera)
    case settings
    case set(name: String, value: String)
    case capture
    case download(CapturedFile, path: String)
    /// Focus move as libgphoto2 names it: “Near 1” to “Far 3”.
    case focus(String)
    case preview
}

public enum HelperReply: Codable, Equatable, Sendable {
    case done
    case cameras([HelperCamera])
    case settings([HelperSetting], canDriveFocus: Bool)
    case setting(HelperSetting)
    case files([CapturedFile])
    /// The JPEG follows as payload.
    case picture
    case failure(String)
    /// macOS or another app holds the USB connection.
    case inUse
    /// The cable was pulled or the camera switched off.
    case lost
}

public struct HelperCamera: Codable, Equatable, Sendable {
    public let model: String
    public let port: String
    public init(model: String, port: String) {
        self.model = model
        self.port = port
    }
}

public struct HelperSetting: Codable, Equatable, Sendable {
    public let name: String
    public let label: String
    public let value: String
    /// Empty for free text.
    public let choices: [String]
    public let isReadOnly: Bool
    public init(name: String, label: String, value: String, choices: [String], isReadOnly: Bool) {
        self.name = name
        self.label = label
        self.value = value
        self.choices = choices
        self.isReadOnly = isReadOnly
    }
}

/// Frame layout: header length and payload length as little-endian UInt32, JSON header, binary payload.
public enum HelperFraming {
    public enum FramingError: Error { case closed, tooLarge }
    private static let limit = 64 << 20

    public static func write(_ message: some Encodable, payload: Data = Data(), to handle: FileHandle) throws {
        let header = try JSONEncoder().encode(message)
        var frame = Data()
        for length in [header.count, payload.count] { withUnsafeBytes(of: UInt32(length).littleEndian) { frame.append(contentsOf: $0) } }
        frame.append(header)
        frame.append(payload)
        try handle.write(contentsOf: frame)
    }

    public static func read<Message: Decodable>(_ type: Message.Type, from handle: FileHandle) throws -> (message: Message, payload: Data) {
        let lengths = try readExactly(8, from: handle).withUnsafeBytes { raw in
            (0..<2).map { Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        guard lengths.allSatisfy({ $0 <= limit }) else { throw FramingError.tooLarge }
        let header = try readExactly(lengths[0], from: handle)
        return (try JSONDecoder().decode(type, from: header), try readExactly(lengths[1], from: handle))
    }

    private static func readExactly(_ count: Int, from handle: FileHandle) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let part = try handle.read(upToCount: count - data.count), !part.isEmpty else { throw FramingError.closed }
            data.append(part)
        }
        return data
    }
}
