import Foundation

/// Any answer of the camera. Firmware versions differ in their fields, so nothing is decoded into fixed types.
public enum JSONValue: Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init?(_ data: Data) {
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed, .json5Allowed]) else { return nil }
        self.init(value)
    }

    private init(_ value: Any) {
        switch value {
        case let number as NSNumber: self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let text as String: self = .string(text)
        case let list as [Any]: self = .array(list.map(JSONValue.init))
        case let table as [String: Any]: self = .object(table.mapValues(JSONValue.init))
        default: self = .null
        }
    }

    /// Follows a path such as “Oirisinfo.Ovalue”.
    subscript(path: String) -> JSONValue? {
        path.split(separator: ".").reduce(Optional(self)) { node, key in
            if case .object(let table)? = node { table[String(key)] } else { nil }
        }
    }

    /// Strings and whole numbers, without the padding some cameras add.
    var text: String? {
        switch self {
        case .string(let text): text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .number(let number): number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .bool(let flag): flag ? "1" : "0"
        default: nil
        }
    }

    var integer: Int? { text.flatMap { Int($0) } }

    /// Later answers only contain what has changed, also inside of objects.
    mutating func merge(_ change: JSONValue) {
        guard case .object(var table) = self, case .object(let changes) = change else {
            self = change
            return
        }
        for (key, value) in changes { table[key, default: .null].merge(value) }
        self = .object(table)
    }
}
