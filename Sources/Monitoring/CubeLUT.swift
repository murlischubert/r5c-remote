import CameraCore
import Foundation

/// 3D LUT in .cube format. Red varies fastest in `rgba`, as in the file.
public struct CubeLUT: Equatable, Sendable {
    public let size: Int
    public let rgba: [Float]

    public enum ParseError: Error, Equatable, LocalizedError {
        case missingSize, unsupportedSize(Int), unsupported(String), malformedLine(Int), wrongEntryCount(expected: Int, found: Int)

        public var errorDescription: String? {
            switch self {
            case .missingSize: "The LUT has no LUT_3D_SIZE."
            case .unsupportedSize(let n): "LUT size \(n) is not supported (use 2 to 128)."
            case .unsupported(let what): "Not supported: \(what)."
            case .malformedLine(let n): "Line \(n) of the LUT is not readable."
            case .wrongEntryCount(let expected, let found): "The LUT has \(found) entries instead of \(expected)."
            }
        }
    }

    /// A neutral view of Canon Log 3 with Cinema Gamut on a normal display. Highlights roll off instead of clipping.
    /// Calculated from the published curve and primaries, so it looks similar to Canon's own LUTs, but not the same.
    public static let canonLog3ToRec709: CubeLUT = {
        let size = 33, steps = (0..<size).map { CanonLog3.decode(Double($0) / Double(size - 1)) }
        // Cinema Gamut to Rec. 709, both with D65 white.
        let matrix = [[1.9239, -0.7988, -0.1251], [-0.2043, 1.4959, -0.2916], [-0.0237, -0.4201, 1.4438]]
        func display(_ light: Double) -> Float {
            let light = max(0, light), knee = 0.5
            let soft = light <= knee ? light : knee + (1 - knee) * (1 - exp(-(light - knee) / (1 - knee)))
            return Float(min(1, max(0, SignalCurve.rec709.level(ofLight: soft))))
        }
        var values: [Float] = []
        values.reserveCapacity(size * size * size * 4)
        for b in steps { for g in steps { for r in steps { values += matrix.map { display($0[0] * r + $0[1] * g + $0[2] * b) } + [1] } } }
        return CubeLUT(size: size, rgba: values)
    }()

    private init(size: Int, rgba: [Float]) {
        self.size = size
        self.rgba = rgba
    }

    public init(parsing text: String) throws { try self.init(parsing: Data(text.utf8)) }

    /// Numbers are read directly from the bytes, because large LUTs have more than two million lines.
    public init(parsing data: Data) throws {
        var size: Int?
        var values: [Float] = []
        let bytes = [UInt8](data) + [10, 0]
        try bytes.withUnsafeBufferPointer { buffer in
            let text = UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: CChar.self)
            // Some editors put a byte order mark in front.
            var start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0, number = 0
            while start < buffer.count - 1 {
                number += 1
                var end = start
                while buffer[end] != 10 && buffer[end] != 13 { end += 1 }
                defer { start = buffer[end] == 13 && buffer[end + 1] == 10 ? end + 2 : end + 1 }
                var first = start
                while first < end && (buffer[first] == 32 || buffer[first] == 9) { first += 1 }
                guard first < end else { continue }
                // Digits, sign or decimal point: a line with three values.
                if (48...57).contains(buffer[first]) || [43, 45, 46].contains(buffer[first]) {
                    var position = text + first
                    for _ in 0..<3 {
                        var next: UnsafeMutablePointer<CChar>?
                        values.append(strtof(position, &next))
                        guard let next, next > UnsafeMutablePointer(mutating: position), UnsafePointer(next) <= text + end else { throw ParseError.malformedLine(number) }
                        position = UnsafePointer(next)
                    }
                    guard (position - text..<end).allSatisfy({ buffer[$0] == 32 || buffer[$0] == 9 }) else { throw ParseError.malformedLine(number) }
                    values.append(1)
                } else if let announced = try Self.keyword(String(decoding: buffer[first..<end], as: UTF8.self), line: number) {
                    size = announced
                    values.reserveCapacity(announced * announced * announced * 4)
                }
            }
        }
        guard let size else { throw ParseError.missingSize }
        let expected = size * size * size
        guard values.count == expected * 4 else { throw ParseError.wrongEntryCount(expected: expected, found: values.count / 4) }
        self.size = size
        rgba = values
    }

    /// Returns the size if this line announces it.
    private static func keyword(_ line: String, line number: Int) throws -> Int? {
        let parts = line.split(whereSeparator: \.isWhitespace), values = parts.dropFirst().map { Float($0) }
        guard let word = parts.first else { return nil }
        switch word {
        case "LUT_3D_SIZE":
            guard parts.count == 2, let size = Int(parts[1]) else { throw ParseError.malformedLine(number) }
            guard (2...128).contains(size) else { throw ParseError.unsupportedSize(size) }
            return size
        case "LUT_1D_SIZE": throw ParseError.unsupported("1D LUT")
        case "DOMAIN_MIN": if values != [0, 0, 0] { throw ParseError.unsupported("domain other than 0 to 1") }
        case "DOMAIN_MAX": if values != [1, 1, 1] { throw ParseError.unsupported("domain other than 0 to 1") }
        case "LUT_3D_INPUT_RANGE": if values != [0, 1] { throw ParseError.unsupported("domain other than 0 to 1") }
        default: if !line.hasPrefix("#") && !line.hasPrefix("TITLE") { throw ParseError.malformedLine(number) }
        }
        return nil
    }
}
